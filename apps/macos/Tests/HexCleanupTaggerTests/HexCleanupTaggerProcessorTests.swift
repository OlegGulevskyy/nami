import Foundation
import NamiCore
import os
import Testing
@testable import HexCleanupTagger

private final class ScorerLog: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: [(words: [String], asr: String)]())
    var calls: [(words: [String], asr: String)] { state.withLock { $0 } }
    func add(_ words: [String], _ asr: CleanupV3Asr) { state.withLock { $0.append((words, asr.name)) } }
}

private func processor(fillers: Set<String> = [], log: ScorerLog) -> HexCleanupTaggerProcessor {
    HexCleanupTaggerProcessor(scorer: { words, asr, _ in
        log.add(words, asr)
        var logits = CleanupV3Tests.keepLogits(count: words.count)
        for (index, word) in words.enumerated() where fillers.contains(word.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            logits[index].action[0] = 0
            logits[index].action[3] = 20
        }
        return (logits, try CleanupV3Tests.testConfig())
    })
}

@Test func englishGateAcceptsOnlyEnglish() {
    #expect(EnglishText.isEnglish("Sorry, I missed your call, I'll call you back tonight.", language: "auto"))
    #expect(EnglishText.isEnglish("um so let's schedule a meeting for 2 pm, sorry, for 6 pm", language: "en"))
    #expect(!EnglishText.isEnglish("Sorry, I missed your call, I'll call you back tonight.", language: "fr"))
    #expect(!EnglishText.isEnglish("Отправь отчёт Ивану, то есть Марии, до пятницы.", language: "auto"))
    #expect(!EnglishText.isEnglish("C'est très, très important pour demain.", language: "auto"))
    #expect(!EnglishText.isEnglish("Envoie le rapport à Pierre, pardon, je veux dire à Claire, avant vendredi.", language: "auto"))
    #expect(!EnglishText.isEnglish("Давай обсудим deployment на завтра, um, в десять", language: "auto"))
    #expect(!EnglishText.isEnglish("I'll send the deck tonight. On se voit demain matin avec toute l'équipe.", language: "auto"))
    #expect(!EnglishText.isEnglish("Hello", language: "auto"))
}

@Test func hexKeepsEveryWordWhenTheTaggerKeepsThem() async throws {
    let log = ScorerLog()
    let text = "Sorry, I missed your call, I'll call you back tonight."
    #expect(try await processor(log: log).process(CleanupRequest(rawText: text, language: "auto")) == text)
    #expect(log.calls.count == 1)
}

@Test func hexDropsTaggedFillersAndPicksTheSpeechEngine() async throws {
    let log = ScorerLog()
    var request = CleanupRequest(rawText: "Um, send the report to Maria by Friday.", language: "en")
    request.speechEngine = "fast"
    let output = try await processor(fillers: ["um"], log: log).process(request)
    #expect(output == "send the report to Maria by Friday.")
    request.speechEngine = "groq"
    _ = try await processor(fillers: ["um"], log: log).process(request)
    #expect(log.calls.map(\.asr) == ["parakeet", "qwen3"])
}

@Test func hexLeavesOtherLanguagesAndMixedDictationAlone() async throws {
    let log = ScorerLog()
    let hex = processor(fillers: ["um", "euh", "э"], log: log)
    for text in ["э давай встретимся в два, извини, в шесть", "euh on se voit à quatorze heures, enfin non, à dix-huit heures",
                 "Давай обсудим deployment на завтра, um, в десять"] {
        #expect(try await hex.process(CleanupRequest(rawText: text, language: "auto")) == text)
    }
    #expect(try await hex.process(CleanupRequest(rawText: "um send it", language: "ru")) == "um send it")
    #expect(log.calls.isEmpty)
}

@Test func hexIsUnavailableUntilDownloaded() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("nami-hex-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(!HexCleanupTaggerModel.isInstalled(root: root))
    await #expect(throws: CleanupFailure.self) { try await HexCleanupTaggerProcessor(root: root).prepare() }
}
