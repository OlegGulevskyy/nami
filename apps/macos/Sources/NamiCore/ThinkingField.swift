import Foundation

/// Three points of light orbit the centre with fading tails, drawing in until they nearly meet and
/// spreading out again. A faint ring ripples out each time they meet, and a few dots spark around them.
public struct ThinkingField: Sendable {
    static let angularSpeed = 1.9
    static let breathPeriod = 4.2
    static let particles = 3
    static let tail = 8
    static let tailSpacing = 0.09
    static let tailFade = 0.72

    private struct Light { var x: Double; var y: Double; var weight: Double }

    public let columns: Int
    public let rows: Int
    public let time: Double
    private let lights: [Light]
    private let ripple: (radius: Double, strength: Double)?
    private let centerX: Double
    private let centerY: Double

    public init(columns: Int, rows: Int, time: Double) {
        self.columns = max(columns, 1)
        self.rows = max(rows, 1)
        self.time = time.isFinite ? time : 0
        centerX = Double(self.columns - 1) / 2
        centerY = Double(self.rows - 1) / 2
        let breath = Self.breath(at: self.time)
        // Orbits seen at an angle: wide, low, and brighter at the bottom.
        let radiusX = Double(self.columns) * (0.06 + 0.16 * breath)
        let radiusY = Double(self.rows - 1) / 2 * (0.45 + 0.4 * breath)
        var lights: [Light] = []
        lights.reserveCapacity(Self.particles * (Self.tail + 1))
        for particle in 0..<Self.particles {
            let start = Self.angularSpeed * self.time + 2 * .pi * Double(particle) / Double(Self.particles)
            for step in 0...Self.tail {
                let angle = start - Double(step) * Self.tailSpacing
                let depth = (1 + sin(angle)) / 2
                let weight = pow(Self.tailFade, Double(step)) * (0.55 + 0.45 * depth)
                lights.append(Light(x: centerX + radiusX * cos(angle), y: centerY + radiusY * sin(angle), weight: weight))
            }
        }
        self.lights = lights
        let sinceMeeting = (self.time - Self.breathPeriod * 0.75).truncatingRemainder(dividingBy: Self.breathPeriod)
        let age = sinceMeeting < 0 ? sinceMeeting + Self.breathPeriod : sinceMeeting
        ripple = age < 1.2 ? (radius: 1 + age * Double(self.columns) * 0.3, strength: 0.45 * (1 - age / 1.2)) : nil
    }

    /// 0 when the lights are closest, 1 when furthest apart.
    static func breath(at time: Double) -> Double {
        (1 + sin(2 * .pi * time / breathPeriod)) / 2
    }

    public func brightness(column: Int, row: Int) -> Double {
        let x = Double(column), y = Double(row)
        var orbit = 0.0
        for light in lights {
            let dx = x - light.x, dy = y - light.y
            let distance = dx * dx + dy * dy
            guard distance < 16 else { continue }
            orbit += light.weight * exp(-distance / 1.7)
        }
        var total = min(1, orbit)
        if let ripple {
            let dx = x - centerX, dy = (y - centerY) * 2.2
            let off = (sqrt(dx * dx + dy * dy) - ripple.radius) / 1.3
            total += ripple.strength * exp(-off * off)
        }
        total += spark(column: column, row: row)
        return min(1, max(0, total))
    }

    func spark(column: Int, row: Int) -> Double {
        let seed = Self.hash(column, row)
        guard seed.chance < 0.1 else { return 0 }
        let phase = (time / 1.7 + seed.phase).truncatingRemainder(dividingBy: 1)
        guard phase >= 0, phase < 0.08 else { return 0 }
        let fade = 1 - phase / 0.08
        let nearness = max(0, 1 - abs(Double(column) - centerX) / (Double(columns) * 0.45))
        return 0.5 * fade * fade * nearness
    }

    static func hash(_ column: Int, _ row: Int) -> (chance: Double, phase: Double) {
        var value = UInt64(truncatingIfNeeded: column &* 73_856_093 ^ row &* 19_349_663) &+ 0x9E37_79B9_7F4A_7C15
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31
        return (Double(value & 0xFFFF) / 65_536, Double((value >> 16) & 0xFFFF) / 65_536)
    }
}
