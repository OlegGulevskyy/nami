import Foundation

/// Recent voice levels with their capture times, read back interpolated at display rate.
public struct LevelHistory: Sendable, Equatable {
    public let capacity: Int
    public private(set) var times: [Double] = []
    public private(set) var levels: [Float] = []

    public init(capacity: Int = 160) {
        self.capacity = max(2, capacity)
        times.reserveCapacity(self.capacity)
        levels.reserveCapacity(self.capacity)
    }

    public var isEmpty: Bool { times.isEmpty }

    public mutating func append(_ level: Float, at time: Double) {
        if let last = times.last, time <= last { return }
        if times.count == capacity {
            times.removeFirst()
            levels.removeFirst()
        }
        times.append(time)
        levels.append(min(1, max(0, level.isFinite ? level : 0)))
    }

    public mutating func removeAll() {
        times.removeAll(keepingCapacity: true)
        levels.removeAll(keepingCapacity: true)
    }

    /// After the last sample the level fades out over `hold` seconds, so a stalled microphone goes flat.
    public func level(at time: Double, hold: Double = 0.25) -> Float {
        guard let first = times.first, let last = times.last else { return 0 }
        if time <= first { return time < first - 0.05 ? 0 : levels[0] }
        if time >= last {
            let fade = 1 - (time - last) / hold
            return fade <= 0 ? 0 : levels[levels.count - 1] * Float(fade)
        }
        var low = 0, high = times.count - 1
        while low < high {
            let middle = (low + high) / 2
            if times[middle] <= time { low = middle + 1 } else { high = middle }
        }
        let t0 = times[low - 1], t1 = times[low]
        let fraction = Float((time - t0) / max(t1 - t0, 1e-6))
        return levels[low - 1] + (levels[low] - levels[low - 1]) * fraction
    }
}

public enum AudioLevels {
    /// About 20 ms at 16 kHz.
    public static let window = 320

    /// The RMS of each ~`window`-sample slice, oldest first, split evenly so no slice is a tiny tail.
    public static func rms(_ samples: [Float], window: Int = window) -> [Float] {
        guard !samples.isEmpty else { return [] }
        let count = max(1, samples.count / max(1, window))
        return (0..<count).map { index in
            let slice = samples[index * samples.count / count ..< (index + 1) * samples.count / count]
            let sum = slice.reduce(Float(0)) { $0 + $1 * $1 }
            return min(1, (sum / Float(slice.count)).squareRoot())
        }
    }
}

/// Tells voice from room noise. The first 0.3 s calibrate the noise floor, measuring against a typical
/// quiet room meanwhile; then the floor follows the quietest slice of the last 2 s, down at once and up
/// slowly. Voice opens 8 dB above the floor and is full 30 dB above that.
public struct VoiceGate: Sendable, Equatable {
    public static let calibration = 0.3
    public static let window = 2.0
    public static let opening: Float = 8
    public static let span: Float = 30
    public static let quietest: Float = -62
    /// dB per second.
    public static let rise: Float = 6
    public static let prior: Float = -45

    public private(set) var floor: Float?
    public private(set) var elapsed: Double = 0
    private var recent: [Slice] = []
    private var calibrated = false

    private struct Slice: Sendable, Equatable {
        var time: Double
        var level: Float
    }

    public init() {}

    public static func decibels(_ rms: Float) -> Float {
        20 * log10(max(rms.isFinite ? rms : 0, 1e-6))
    }

    public mutating func voice(rms: Float, seconds: Double) -> Float {
        let level = Self.decibels(rms)
        elapsed += max(0, seconds)
        recent.append(Slice(time: elapsed, level: level))
        recent.removeAll { $0.time < elapsed - Self.window }
        let quietest = recent.map(\.level).min() ?? level
        guard var current = floor, elapsed > Self.calibration else {
            floor = quietest
            return Self.voice(level, floor: min(quietest, Self.prior))
        }
        if !calibrated {
            calibrated = true
            current = min(current, Self.prior)
        }
        let next = quietest < current ? quietest : min(quietest, current + Self.rise * Float(seconds))
        floor = next
        return Self.voice(level, floor: next)
    }

    private static func voice(_ level: Float, floor: Float) -> Float {
        let opening = max(floor + Self.opening, Self.quietest)
        return min(1, max(0, (level - opening) / Self.span))
    }
}

/// Rises within a few frames and settles about 0.3 s after the voice stops.
public struct LevelEnvelope: Sendable, Equatable {
    public var attack: Double
    public var release: Double
    public private(set) var value: Float = 0
    private var lastTime: Double?

    public init(attack: Double = 0.03, release: Double = 0.1) {
        self.attack = attack
        self.release = release
    }

    public mutating func update(_ target: Float, at time: Double) -> Float {
        let elapsed = lastTime.map { min(0.25, max(0, time - $0)) } ?? 0
        lastTime = time
        let goal = min(1, max(0, target.isFinite ? target : 0))
        let constant = goal > value ? attack : release
        value += (goal - value) * Float(1 - exp(-elapsed / constant))
        return value
    }
}

/// Runs at full speed with the voice and nearly stops in silence.
public struct WaveClock: Sendable, Equatable {
    public static let idleSpeed = 0.04
    public private(set) var time: Double = 0
    private var last: Double?

    public init() {}

    public mutating func advance(to now: Double, level: Float) -> Double {
        let elapsed = last.map { min(0.25, max(0, now - $0)) } ?? 0
        last = now
        let voice = Double(min(1, max(0, level.isFinite ? level : 0)))
        time += elapsed * (Self.idleSpeed + (1 - Self.idleSpeed) * voice)
        return time
    }
}

/// Sine strands weaving around the centre line. Heights are in half-heights: 0 is the centre, ±1 the outer rows.
public enum WaveStrands {
    public struct Strand: Sendable, Equatable {
        public var frequency: Double
        public var speed: Double
        public var amplitude: Double
        public var phase: Double
        public var weight: Double
        public var breath: Double
    }

    public static let standard: [Strand] = [
        Strand(frequency: 1.15, speed: 2.6, amplitude: 1.0, phase: 0.0, weight: 1.0, breath: 1.3),
        Strand(frequency: 1.6, speed: 3.4, amplitude: 0.8, phase: 2.1, weight: 0.7, breath: 1.9),
        Strand(frequency: 0.85, speed: 1.8, amplitude: 0.9, phase: 4.0, weight: 0.6, breath: 0.9),
        Strand(frequency: 2.1, speed: -1.5, amplitude: 0.55, phase: 1.2, weight: 0.45, breath: 2.4),
    ]

    public static let idleAmplitude: Float = 0.02
    public static let fullAmplitude: Float = 1.3

    public static func amplitude(level: Float) -> Float {
        let level = min(1, max(0, level.isFinite ? level : 0))
        return idleAmplitude + (fullAmplitude - idleAmplitude) * level
    }

    public static func gain(level: Float) -> Double {
        Double(min(1, max(0, level.isFinite ? level * 2.5 : 0)))
    }

    public static func idleGlow(x: Double, time: Double) -> Double {
        let offset = (x - 0.5) / 0.07
        return 0.2 * (0.5 + 0.5 * sin(2 * .pi * time / 3.5)) * exp(-offset * offset)
    }

    public static func height(of strand: Strand, x: Double, time: Double, amplitude: Double) -> Double {
        let taper = pow(sin(.pi * min(1, max(0, x))), 1.3)
        let breath = 0.85 + 0.15 * sin(time * strand.breath + strand.phase * 1.7)
        return amplitude * strand.amplitude * breath * taper * sin(2 * .pi * strand.frequency * x + strand.phase + strand.speed * time)
    }

    public static func brightness(y: Double, heights: [Double], rowSpacing: Double, strands: [Strand] = standard) -> Double {
        var sum = 0.0
        for (strand, height) in zip(strands, heights) {
            let distance = (y - height) / rowSpacing / 0.3
            sum += strand.weight * exp(-0.5 * distance * distance)
        }
        return 1 - exp(-1.5 * sum)
    }
}

/// The strands without a voice: low and dim at rest (0), livelier when awake (1).
public struct WaveAmbience: Sendable, Equatable {
    public var amplitude: Double
    public var gain: Double
    public var speed: Float

    public init(amplitude: Double, gain: Double, speed: Float) {
        self.amplitude = amplitude
        self.gain = gain
        self.speed = speed
    }

    public static let rest = WaveAmbience(amplitude: 0.18, gain: 0.3, speed: 0.12)
    public static let awake = WaveAmbience(amplitude: 0.45, gain: 0.7, speed: 0.4)

    public static func mix(_ energy: Double) -> WaveAmbience {
        let t = min(1, max(0, energy.isFinite ? energy : 0))
        return WaveAmbience(amplitude: rest.amplitude + (awake.amplitude - rest.amplitude) * t,
                            gain: rest.gain + (awake.gain - rest.gain) * t,
                            speed: rest.speed + (awake.speed - rest.speed) * Float(t))
    }

    /// Wakes in about a quarter of a second and settles back in about a second.
    public static func ease(_ energy: Double, to target: Double, elapsed: Double) -> Double {
        let elapsed = min(0.25, max(0, elapsed.isFinite ? elapsed : 0))
        let constant = target > energy ? 0.08 : 0.35
        return energy + (target - energy) * (1 - exp(-elapsed / constant))
    }

    public func with(voice level: Float) -> WaveAmbience {
        WaveAmbience(amplitude: max(amplitude, Double(WaveStrands.amplitude(level: level))),
                     gain: max(gain, WaveStrands.gain(level: level)),
                     speed: max(speed, min(1, max(0, level.isFinite ? level : 0))))
    }
}

public enum WaveformScale {
    /// Levels are read this far behind real time so they fall between two audio chunks.
    public static let delay = 0.05

    public static func edgeFade(column: Int, columns: Int, width: Double = 0.16) -> Float {
        guard columns > 1 else { return 1 }
        let position = Double(column) / Double(columns - 1)
        let distance = min(position, 1 - position) / width
        let clamped = min(1, max(0, distance))
        return Float(clamped * clamped * (3 - 2 * clamped))
    }
}
