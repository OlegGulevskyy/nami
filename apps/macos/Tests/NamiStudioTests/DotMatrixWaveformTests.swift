import AppKit
import Foundation
import Testing
@testable import NamiStudio

@MainActor struct DotMatrixWaveformTests {
    private let now = Date().timeIntervalSinceReferenceDate

    private func matrix(width: CGFloat = 200, mode: DotMatrixView.Mode, meter: WaveformMeter? = nil) -> DotMatrixView {
        let view = DotMatrixView(rows: 9, dot: 2, gap: 1.2)
        view.frame = NSRect(x: 0, y: 0, width: width, height: 28)
        view.meter = meter
        view.mode = mode
        view.settle()
        view.layoutSubtreeIfNeeded()
        return view
    }

    /// The brightest each dot gets over `seconds` of frames, with `level` pushed as the voice.
    private func peaks(_ view: DotMatrixView, from offset: Double = 0, seconds: Double, level: Float? = nil) -> [Double] {
        var peaks = [Double](repeating: 0, count: view.opacities.count)
        for frame in 0..<Int(seconds * 60) {
            let time = now + offset + Double(frame) / 60
            if let level { view.meter?.push(level: level, at: Date(timeIntervalSinceReferenceDate: time)) }
            view.render(at: time)
            peaks = zip(peaks, view.opacities).map { max($0, $1) }
        }
        return peaks
    }

    @Test func buildsAFullWidthGridOfDots() {
        let view = matrix(mode: .idle)
        #expect(view.opacities.count == 62 * 9)
        #expect(view.matrixHeight == 9 * 2 + 8 * 1.2)
        #expect(view.opacities.allSatisfy { $0 > 0 && $0 < 0.4 })
    }

    @Test func idleDriftsDimlyAndTheVoiceLightsItUp() {
        let resting = peaks(matrix(mode: .idle), seconds: 2)
        #expect(resting.max()! < 0.45)

        let meter = WaveformMeter()
        let quiet = peaks(matrix(mode: .listening, meter: meter), seconds: 2, level: 0)
        let loud = peaks(matrix(mode: .listening, meter: meter), from: 2, seconds: 2, level: 0.8)
        #expect(quiet.max()! > resting.max()! && quiet.max()! < 0.85)
        #expect(loud.max()! > 0.95)
        #expect(loud.filter { $0 > 0.5 }.count > 2 * quiet.filter { $0 > 0.5 }.count)
    }

    @Test func thinkingGathersLightNearTheMiddle() {
        let view = matrix(mode: .thinking)
        view.render(at: now + 0.1)
        let opacities = view.opacities
        let brightest = opacities.indices.max { opacities[$0] < opacities[$1] }!
        #expect(opacities[brightest] > 0.6)
        #expect(abs(Double(brightest / 9) - 30.5) < 62 * 0.3)
        #expect(Double(opacities.filter { $0 < 0.3 }.count) / Double(opacities.count) > 0.8)
    }

    @Test func listeningFlowsIntoThinking() {
        let view = matrix(mode: .listening, meter: WaveformMeter())
        _ = peaks(view, seconds: 1, level: 0.8)
        // Beyond the reach of the thinking lights, only the strands light dots.
        let outer = Set((9...13).flatMap { column in (0..<9).map { column * 9 + $0 } }
            + (48...52).flatMap { column in (0..<9).map { column * 9 + $0 } })
        func outerBright() -> Int { view.opacities.indices.filter { outer.contains($0) && view.opacities[$0] > 0.5 }.count }
        #expect(outerBright() > 0)
        view.mode = .thinking
        view.render(at: now + 1 + 1.0 / 60)
        #expect(outerBright() > 0)
        _ = peaks(view, from: 1.1, seconds: 0.5)
        #expect(outerBright() == 0)
        #expect(view.opacities.max()! > 0.6)
    }

    @Test func dictationPhasesPickTheirLook() {
        let meter = WaveformMeter()
        typealias State = DotMatrixWaveform.State
        #expect(State.dictation(phase: .idle, waitingForMicrophone: false, meter: meter) == .idle)
        #expect(State.dictation(phase: .preparing, waitingForMicrophone: false, meter: meter) == .idle)
        #expect(State.dictation(phase: .recording, waitingForMicrophone: true, meter: meter) == .idle)
        #expect(State.dictation(phase: .recording, waitingForMicrophone: false, meter: meter) == .listening(meter))
        #expect(State.dictation(phase: .recording, waitingForMicrophone: false, meter: nil) == .idle)
        #expect(State.dictation(phase: .processing, waitingForMicrophone: false, meter: meter) == .thinking)
        #expect(State.listening(meter) != .listening(WaveformMeter()))
    }

    @Test func meterGatesRoomNoiseAndFollowsSpeech() {
        let meter = WaveformMeter()
        let start = now
        func chunk(_ amplitude: Float, at seconds: Double) {
            let samples = (0..<683).map { amplitude * sin(Float($0) * 0.07) }
            meter.push(samples: samples, at: Date(timeIntervalSinceReferenceDate: start + seconds))
        }
        for index in 0..<12 { chunk(0.002, at: Double(index) * 0.043) }
        var level: Float = 0
        for index in 12..<24 {
            chunk(0.15, at: Double(index) * 0.043)
            level = meter.level(at: start + Double(index) * 0.043)
        }
        #expect(level > 0.6)
        meter.reset()
        #expect(meter.level(at: start + 2) == 0)
    }
}
