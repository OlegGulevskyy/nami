import Foundation
import Testing
import NamiCore
@testable import NamiStudio

@Test func diagnosticSummaryListsTimingsCleanupAndInput() {
    let date = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 10, minute: 42, second: 5))!
    var run = RecordingRun(id: UUID(), date: date, transcript: "Hello", audioSeconds: 4.26,
                           latency: 1.234, averageDB: -31.4, peakDB: -6.2, input: "MacBook Pro Microphone",
                           savedURL: nil, engine: "fast", model: "parakeet-tdt-0.6b-v3", prompt: "")
    run.transcriptionSeconds = 0.456
    run.cleanupResult = CleanupResult(id: UUID(), provider: "groq", rawText: "hello", text: "Hello", outcome: .timedOut,
                                      elapsedSeconds: 1, preparationSeconds: nil, memoryRevision: 0, reason: "slow network")
    run.snippetName = "standup"

    #expect(run.diagnosticSummary == [
        "2026-12-07 10:42:05", "completed", "fast parakeet-tdt-0.6b-v3", "4.3 s audio", "text after 0.46 s",
        "total 1.23 s", "cleanup groq timedOut (slow network)", "snippet standup",
        "input MacBook Pro Microphone", "level -31 dB, peak -6 dB",
    ].joined(separator: " · "))
}

@Test func diagnosticSummaryLeavesOutWhatDidNotHappen() {
    var run = RecordingRun(id: UUID(), date: Date(timeIntervalSince1970: 0), transcript: "", audioSeconds: 2,
                           latency: 0.5, averageDB: -40, peakDB: -20, input: "USB", savedURL: nil,
                           engine: "groq", model: "whisper-large-v3-turbo", prompt: "")
    run.outcome = .failed

    let summary = run.diagnosticSummary
    #expect(summary.contains("failed · groq whisper-large-v3-turbo · 2.0 s audio · total 0.50 s · input USB"))
    #expect(!summary.contains("text after"))
    #expect(!summary.contains("cleanup"))
    #expect(!summary.contains("snippet"))
}
