import Foundation
import Testing
@testable import NamiCore

@Test func levelHistoryInterpolatesAndFadesOut() {
    var history = LevelHistory(capacity: 3)
    #expect(history.level(at: 5) == 0)
    history.append(0.2, at: 1)
    history.append(0.6, at: 2)
    history.append(0.1, at: 1.5)
    #expect(abs(history.level(at: 1.5) - 0.4) < 0.0001)
    #expect(history.level(at: 2) == 0.6)
    #expect(history.level(at: 2.5) == 0)
    #expect(history.level(at: 0) == 0)
    history.append(1, at: 3)
    history.append(2, at: 4)
    #expect(history.times == [2, 3, 4] && history.levels == [0.6, 1, 1])
    history.removeAll()
    #expect(history.isEmpty)
}

/// 50 ms of a speech-like 16 kHz tone.
private func speech(amplitude: Float, samples count: Int = 800) -> [Float] {
    (0..<count).map { index in
        let t = Float(index) / Float(AudioChunk.sampleRate)
        return amplitude * (0.6 * sin(2 * .pi * 180 * t) + 0.5 * sin(2 * .pi * 360 * t + 1) + 0.35 * sin(2 * .pi * 540 * t + 2))
    }
}

private func voice(of samples: [Float], through gate: inout VoiceGate) -> [Float] {
    let levels = AudioLevels.rms(samples)
    return levels.map { gate.voice(rms: $0, seconds: Double(samples.count) / Double(levels.count) / AudioChunk.sampleRate) }
}

@Test func captureChunksGiveVoiceLevelsAboveTheRoom() {
    let levels = AudioLevels.rms(speech(amplitude: 0.12))
    #expect(levels.count == 2 && levels.allSatisfy { $0 > 0.03 })

    var gate = VoiceGate()
    for _ in 0..<10 { #expect(voice(of: speech(amplitude: 0.002), through: &gate).allSatisfy { $0 == 0 }) }
    let spoken = voice(of: speech(amplitude: 0.12), through: &gate)
    #expect(spoken.count == 2 && spoken.allSatisfy { $0 > 0.7 })
    let whisper = voice(of: speech(amplitude: 0.01), through: &gate)
    #expect(whisper.allSatisfy { $0 > 0.05 && $0 < 0.35 })
    #expect(voice(of: speech(amplitude: 0.002), through: &gate).allSatisfy { $0 == 0 })
    #expect(AudioLevels.rms(speech(amplitude: 0)).allSatisfy { $0 == 0 })
}

private func rms(_ decibels: Float) -> Float { pow(10, decibels / 20) }

@Test func voiceGateIgnoresRoomNoiseAndFollowsTheVoice() {
    var gate = VoiceGate()
    let slice = 0.02
    let first = gate.voice(rms: rms(-20), seconds: slice)
    #expect(first > 0.5 && first < 0.7)
    #expect(gate.voice(rms: rms(-55), seconds: slice) == 0)
    for _ in 0..<20 { _ = gate.voice(rms: rms(-55), seconds: slice) }
    #expect(gate.floor == -55)
    #expect(gate.voice(rms: rms(-55), seconds: slice) == 0)
    #expect(gate.voice(rms: rms(-49), seconds: slice) == 0)
    let whisper = gate.voice(rms: rms(-40), seconds: slice)
    let normal = gate.voice(rms: rms(-22), seconds: slice)
    let loud = gate.voice(rms: rms(-12), seconds: slice)
    #expect(whisper > 0.1 && whisper < 0.3)
    #expect(normal > 0.7 && normal < 1)
    #expect(loud == 1)

    for _ in 0..<40 {
        for _ in 0..<10 { _ = gate.voice(rms: rms(-20), seconds: slice) }
        _ = gate.voice(rms: rms(-52), seconds: slice)
    }
    #expect(gate.voice(rms: rms(-22), seconds: slice) > 0.7)

    // Automatic gain lifts the room by 12 dB in a pause: within 3 s it is noise again.
    for _ in 0..<150 { _ = gate.voice(rms: rms(-43), seconds: slice) }
    #expect(gate.voice(rms: rms(-43), seconds: slice) == 0)
    _ = gate.voice(rms: rms(-60), seconds: slice)
    #expect(gate.floor == -60)

    var talking = VoiceGate()
    let during = (0..<20).map { _ in talking.voice(rms: rms(-24), seconds: slice) }
    #expect(during.allSatisfy { $0 > 0.35 })
    #expect(talking.voice(rms: rms(-24), seconds: slice) > 0.35)
    #expect(talking.floor! <= VoiceGate.prior + 1)

    var silent = VoiceGate()
    for _ in 0..<30 { _ = silent.voice(rms: 0, seconds: slice) }
    #expect(silent.voice(rms: rms(-66), seconds: slice) == 0)
    #expect(silent.voice(rms: rms(-30), seconds: slice) > 0.5)
    #expect(VoiceGate.decibels(.nan) == -120)
}

@Test func audioLevelsSplitChunksEvenly() {
    #expect(AudioLevels.rms([]).isEmpty)
    #expect(AudioLevels.rms([Float](repeating: 0.5, count: 100)) == [0.5])
    #expect(AudioLevels.rms([Float](repeating: 0.5, count: 683)).count == 2)
    let rising = (0..<640).map { $0 < 320 ? Float(0.1) : Float(0.4) }
    #expect(AudioLevels.rms(rising).map { ($0 * 100).rounded() } == [10, 40])
}

@Test func levelEnvelopeReactsAtOnceAndSettlesWithinAThirdOfASecond() {
    var envelope = LevelEnvelope()
    #expect(envelope.update(1, at: 0) == 0)
    var value: Float = 0
    for step in 1...2 { value = envelope.update(1, at: Double(step) / 60) }
    #expect(value > 0.6)
    for step in 3...6 { value = envelope.update(1, at: Double(step) / 60) }
    #expect(value > 0.95)
    let stop = 6.0 / 60
    for step in 1...18 { value = envelope.update(0, at: stop + Double(step) / 60) }
    #expect(value < 0.06)
    #expect(envelope.update(.nan, at: 3) <= value)
}

@Test func waveClockStandsAlmostStillInSilence() {
    func run(level: Float) -> Double {
        var clock = WaveClock()
        var time = 0.0
        for frame in 0...60 { time = clock.advance(to: 100 + Double(frame) / 60, level: level) }
        return time
    }
    #expect(run(level: 0) < 0.05)
    #expect(abs(run(level: 1) - 1) < 0.001)
    #expect(abs(run(level: 0.5) - 0.52) < 0.01)
    var clock = WaveClock()
    _ = clock.advance(to: 0, level: 1)
    #expect(clock.advance(to: 10, level: 1) == 0.25)
}

@Test func strandsLieStillInSilenceAndSwellWithTheVoice() {
    let strands = WaveStrands.standard
    let flat = strands.flatMap { strand in
        (0..<50).map { WaveStrands.height(of: strand, x: Double($0) / 49, time: 0.7, amplitude: Double(WaveStrands.amplitude(level: 0))) }
    }
    #expect(flat.map(abs).max()! < 0.25 * 0.3)
    #expect(WaveStrands.gain(level: 0) == 0)
    #expect(WaveStrands.idleGlow(x: 0.5, time: 0) > 0.05 && WaveStrands.idleGlow(x: 0.5, time: 0) < 0.2)
    #expect(WaveStrands.idleGlow(x: 0.3, time: 0) < 0.01)
    #expect(WaveStrands.gain(level: 0.1) > 0.2 && WaveStrands.gain(level: 0.1) < 0.3)
    #expect(WaveStrands.gain(level: 0.5) == 1)
    #expect(WaveStrands.amplitude(level: 1) == WaveStrands.fullAmplitude && WaveStrands.fullAmplitude >= 1)
    #expect(WaveStrands.amplitude(level: 0.2) > 4 * WaveStrands.amplitude(level: 0))
    #expect(WaveStrands.amplitude(level: 0.8) > 3 * WaveStrands.amplitude(level: 0.2))
    for strand in strands {
        #expect(abs(WaveStrands.height(of: strand, x: 0, time: 3.7, amplitude: 1)) < 1e-9)
        #expect(abs(WaveStrands.height(of: strand, x: 1, time: 3.7, amplitude: 1)) < 1e-6)
    }
    let heights = strands.map { WaveStrands.height(of: $0, x: 0.4, time: 2, amplitude: 1) }
    #expect(Set(heights.map { ($0 * 1000).rounded() }).count == strands.count)
    for strand in strands {
        let now = WaveStrands.height(of: strand, x: 0.4, time: 2, amplitude: 1)
        let later = WaveStrands.height(of: strand, x: 0.4, time: 2.1, amplitude: 1)
        #expect(abs(now - later) > 0.01)
    }
}

@Test func strandsLightTheDotsTheyPassAndCrossingsGlowBrighter() {
    let two = Array(WaveStrands.standard.prefix(2))
    let spacing = 0.25
    let onOne = WaveStrands.brightness(y: 0.5, heights: [0.5, -0.8], rowSpacing: spacing, strands: two)
    let crossing = WaveStrands.brightness(y: 0.5, heights: [0.5, 0.5], rowSpacing: spacing, strands: two)
    let nextRow = WaveStrands.brightness(y: 0.25, heights: [0.5, -0.8], rowSpacing: spacing, strands: two)
    let away = WaveStrands.brightness(y: -0.2, heights: [0.5, 0.9], rowSpacing: spacing, strands: two)
    #expect(onOne > 0.6)
    #expect(crossing > onOne && crossing < 1)
    #expect(nextRow < 0.15)
    #expect(away < 0.05)
}

@Test func waveformEndsFade() {
    #expect(WaveformScale.edgeFade(column: 0, columns: 40) == 0)
    #expect(WaveformScale.edgeFade(column: 20, columns: 40) == 1)
    #expect(WaveformScale.edgeFade(column: 39, columns: 40) == 0)
}

@Test func restingStrandsWakeUpAndLetTheVoiceTakeOver() {
    let rest = WaveAmbience.rest, awake = WaveAmbience.awake
    #expect(rest.amplitude > Double(WaveStrands.idleAmplitude) && rest.amplitude < 0.25)
    #expect(rest.gain > 0 && rest.gain < 0.4)
    #expect(rest.speed > Float(WaveClock.idleSpeed) && rest.speed < 0.2)
    #expect(awake.amplitude > 2 * rest.amplitude && awake.gain > 2 * rest.gain && awake.speed > 3 * rest.speed)
    #expect(awake.amplitude < Double(WaveStrands.amplitude(level: 0.5)))
    #expect(WaveAmbience.mix(0) == rest && WaveAmbience.mix(1) == awake && WaveAmbience.mix(.nan) == rest)
    #expect(WaveAmbience.mix(0.5).gain > rest.gain && WaveAmbience.mix(0.5).gain < awake.gain)
    var energy = 0.0
    for _ in 0..<20 { energy = WaveAmbience.ease(energy, to: 1, elapsed: 1.0 / 60) }
    #expect(energy > 0.9)
    for _ in 0..<20 { energy = WaveAmbience.ease(energy, to: 0, elapsed: 1.0 / 60) }
    #expect(energy > 0.3)
    for _ in 0..<60 { energy = WaveAmbience.ease(energy, to: 0, elapsed: 1.0 / 60) }
    #expect(energy < 0.1)
    #expect(awake.with(voice: 0) == awake)
    let speaking = awake.with(voice: 0.8)
    #expect(speaking.amplitude == Double(WaveStrands.amplitude(level: 0.8)) && speaking.gain == 1 && speaking.speed == 0.8)
}

@Test func thinkingIsAFewOrbitingLightsOnADarkGridThatMove() {
    let columns = 70, rows = 9
    var previousBrightest: (Int, Int)?
    var moved = 0
    for step in 0..<40 {
        let field = ThinkingField(columns: columns, rows: rows, time: Double(step) * 0.25)
        var brightest = (0, 0, -1.0)
        var dark = 0
        for column in 0..<columns {
            for row in 0..<rows {
                let value = field.brightness(column: column, row: row)
                #expect(value >= 0 && value <= 1)
                if value < 0.15 { dark += 1 }
                if value > brightest.2 { brightest = (column, row, value) }
            }
        }
        #expect(brightest.2 > 0.6)
        #expect(abs(Double(brightest.0) - Double(columns - 1) / 2) < Double(columns) * 0.3)
        #expect(Double(dark) / Double(columns * rows) > 0.8)
        if let previousBrightest, previousBrightest != (brightest.0, brightest.1) { moved += 1 }
        previousBrightest = (brightest.0, brightest.1)
    }
    #expect(moved > 30)
    #expect(ThinkingField.breath(at: ThinkingField.breathPeriod * 0.75) < 0.01)
    #expect(ThinkingField.breath(at: ThinkingField.breathPeriod * 0.25) > 0.99)
}
