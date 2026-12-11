import Foundation
import Testing
import NamiCore
import NamiAudio
@testable import NamiStudio

private struct FakeCleanup: TextProcessor {
    let identifier: String
    let transform: @Sendable (String) throws -> String
    func prepare() async throws {}
    func process(_ request: CleanupRequest) async throws -> String { try transform(request.rawText) }
}

private let hex = FakeCleanup(identifier: "hex") { $0.replacingOccurrences(of: "um ", with: "") }
private let spokenly = FakeCleanup(identifier: "spokenly") { $0.prefix(1).uppercased() + $0.dropFirst() + "." }
private let qwen = FakeCleanup(identifier: "qwen") { $0 + "!" }

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("nami-labs-cleanup-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor private func service(_ root: URL, labs: [LabsCleanupModel: any TextProcessor] = [.hex: hex, .spokenly: spokenly]) -> CleanupService {
    CleanupService(processors: [.qwen: qwen], modelsRoot: root, labProcessors: labs)
}

@Test func labsPrePassIsOffUnlessChosen() throws {
    let project = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: project) }
    let file = project.appendingPathComponent("nami.json")
    #expect(try StudioSettings.load(project: project).labs.cleanupPrePass == .off)
    try Data(#"{"studio": {"labsEnabled": true, "labs": {"cleanupPrePass": "hexThenSpokenly"}}}"#.utf8).write(to: file)
    var settings = try StudioSettings.load(project: project)
    #expect(settings.labs.cleanupPrePass == .hexThenSpokenly && StudioSession.labsPrePass(settings) == .hexThenSpokenly)
    settings.labsEnabled = false
    #expect(StudioSession.labsPrePass(settings) == .off)
    settings.labs.cleanupPrePass = .spokenly
    try settings.save(project: project)
    #expect(try StudioSettings.load(project: project).labs.cleanupPrePass == .spokenly)
    #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("cleanupPrePass"))

    let older: [(String, CleanupPrePass)] = [("hexThenSpokenly", .hexThenSpokenly), ("spokenly", .spokenly),
                                             ("hexThenStandard", .hex), ("standard", .off), ("retired-engine", .off)]
    for (engine, prePass) in older {
        try Data(#"{"studio": {"labs": {"cleanupEngine": "\#(engine)", "speaker": "Anna"}}}"#.utf8).write(to: file)
        let loaded = try StudioSettings.load(project: project)
        #expect(loaded.labs.cleanupPrePass == prePass && loaded.labs.speaker == "Anna")
    }
    #expect(CleanupPrePass.hex.title(then: "Groq") == "Hex → Groq" && CleanupPrePass.off.title(then: "Groq") == "Groq")
    #expect(CleanupPrePass.hexThenSpokenly.title(then: nil) == "Hex → Spokenly" && CleanupPrePass.off.title(then: nil) == "No cleanup")
}

@Test @MainActor func prePassFeedsTheSettingsCleanup() async throws {
    let root = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: root) }
    let cleanup = service(root)
    #expect(cleanup.labInstalled == [.hex, .spokenly])
    let request = CleanupRequest(rawText: "um send the report to maria by friday", language: "en")
    func run(_ prePass: CleanupPrePass, cleanupOn: Bool = true) async throws -> CleanupService.LabRun {
        try await cleanup.runLab(request, prePass: prePass, standard: .qwen, standardEnabled: cleanupOn, timeout: 5, source: "Test")
    }

    let both = try await run(.hexThenSpokenly)
    #expect(both.stages.map(\.text) == ["send the report to maria by friday", "Send the report to maria by friday.",
                                         "Send the report to maria by friday.!"])
    #expect(both.result.text == "Send the report to maria by friday.!" && both.result.rawText == request.rawText)
    #expect(both.result.outcome == .cleaned && both.result.provider == "hex → spokenly → qwen" && both.result.reason == nil)

    let hexFirst = try await run(.hex)
    #expect(hexFirst.result.text == "send the report to maria by friday!" && hexFirst.result.provider == "hex → qwen")
    let spokenlyFirst = try await run(.spokenly)
    #expect(spokenlyFirst.result.text == "Um send the report to maria by friday.!" && spokenlyFirst.stages.count == 2)
    let none = try await run(.off)
    #expect(none.result.text == "um send the report to maria by friday!" && none.result.provider == "qwen")

    let cleanupOff = try await run(.hex, cleanupOn: false)
    #expect(cleanupOff.result.text == "send the report to maria by friday" && cleanupOff.stages.count == 1)
    #expect(cleanupOff.result.outcome == .cleaned && cleanupOff.result.provider == "hex")
}

private struct SlowCleanup: TextProcessor {
    let identifier = "qwen"
    func prepare() async throws {}
    func process(_ request: CleanupRequest) async throws -> String {
        try await Task.sleep(for: .seconds(10))
        return request.rawText
    }
}

@Test @MainActor func aFailedSettingsCleanupPastesThePrePass() async throws {
    let root = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: root) }
    let request = CleanupRequest(rawText: "um what is the capital of france and why is it called that", language: "en")
    let prePassed = "what is the capital of france and why is it called that"
    let offline = FakeCleanup(identifier: "qwen") { _ in throw CleanupFailure.unavailable("Groq is offline.") }
    let down = CleanupService(processors: [.qwen: offline], modelsRoot: root, labProcessors: [.hex: hex, .spokenly: spokenly])
    let failed = try await down.runLab(request, prePass: .hex, standard: .qwen, standardEnabled: true, timeout: 5, source: "Test")
    #expect(failed.result.text == prePassed && failed.result.outcome == .cleaned && failed.result.succeeded)
    #expect(failed.stages.map(\.outcome) == ["cleaned", "unavailable"] && failed.result.reason?.contains("offline") == true)

    let slow = CleanupService(processors: [.qwen: SlowCleanup()], modelsRoot: root, labProcessors: [.hex: hex, .spokenly: spokenly])
    let late = try await slow.runLab(request, prePass: .hex, standard: .qwen, standardEnabled: true, timeout: 0.2, source: "Test")
    #expect(late.result.text == prePassed && late.stages.map(\.outcome) == ["cleaned", "timedOut"])

    let answers = FakeCleanup(identifier: "qwen") { _ in "Paris." }
    let answered = try await CleanupService(processors: [.qwen: answers], modelsRoot: root, labProcessors: [.hex: hex])
        .runLab(request, prePass: .hex, standard: .qwen, standardEnabled: true, timeout: 5, source: "Test")
    #expect(answered.result.text == prePassed && answered.stages.last?.outcome == "invalidOutput")

    let missing = service(root, labs: [.hex: hex])
    #expect(missing.labInstalled == [.hex])
    let partial = try await missing.runLab(request, prePass: .hexThenSpokenly, standard: .qwen, standardEnabled: true,
                                           timeout: 5, source: "Test")
    #expect(partial.result.text == prePassed + "!")
    #expect(partial.stages.map(\.outcome) == ["cleaned", "unavailable", "cleaned"] && partial.result.reason?.contains("Download") == true)
}

@Test @MainActor func theChainIsCheckedAgainstTheRawTranscript() async throws {
    let root = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: root) }
    func firstWords(_ identifier: String, _ count: Int) -> FakeCleanup {
        FakeCleanup(identifier: identifier) { $0.split(separator: " ").prefix(count).joined(separator: " ") }
    }
    let cleanup = CleanupService(processors: [.qwen: firstWords("qwen", 3)], modelsRoot: root, labProcessors: [.hex: firstWords("hex", 6)])
    let request = CleanupRequest(rawText: "please send the quarterly report to maria by next friday", language: "en")
    let run = try await cleanup.runLab(request, prePass: .hex, standard: .qwen, standardEnabled: true, timeout: 5, source: "Test")
    #expect(run.stages.map(\.outcome) == ["cleaned", "cleaned"] && run.stages.last?.text == "please send the")
    #expect(run.result.outcome == .invalidOutput && run.result.text == request.rawText && run.result.rejectedText == "please send the")
}

@Test @MainActor func cleanupLogSurvivesReopeningAndSummarizesDictations() async throws {
    let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
    let lab = LabsCleanupLab(directory: folder)
    lab.record(CleanupLogEntry(source: .dictation, engine: "Hex", language: "en", raw: "um hi there", cleaned: "Hi there", outcome: "cleaned", seconds: 0.002))
    lab.record(CleanupLogEntry(source: .dictation, engine: "Hex", language: "ru", raw: "привет", cleaned: "привет", outcome: "unchanged", seconds: 0.004))
    lab.record(CleanupLogEntry(source: .replay, engine: "Spokenly", language: "fr", raw: "euh salut", cleaned: "Salut.", outcome: "cleaned", seconds: 0.07,
                               stages: [.init(provider: "spokenly", text: "Salut.", outcome: "cleaned", seconds: 0.07)]))
    await lab.settle()
    await lab.loadLog()
    #expect(lab.entries.count == 3)
    let reopened = LabsCleanupLab(directory: folder)
    await reopened.loadLog()
    #expect(reopened.entries.count == 3 && reopened.entries.map(\.id) == lab.entries.map(\.id))
    #expect(reopened.entries.map(\.cleaned) == lab.entries.map(\.cleaned) && reopened.entries.map(\.stages) == lab.entries.map(\.stages))
    #expect(abs(reopened.entries[0].date.timeIntervalSince(lab.entries[0].date)) < 1)
    let row = try #require(reopened.summary.rows.first)
    #expect(reopened.summary.rows.count == 1 && row.engine == "Hex" && row.runs == 2 && row.changed == 1)
    #expect(abs(row.medianSeconds - 0.003) < 1e-9)

    let lines = String(repeating: String(decoding: try Data(contentsOf: lab.logURL), as: UTF8.self).split(separator: "\n")[0] + "\n",
                       count: LabsCleanupLab.keptEntries * 2 + 1)
    try Data(lines.utf8).write(to: lab.logURL)
    let long = LabsCleanupLab(directory: folder)
    await long.loadLog()
    #expect(long.entries.count == LabsCleanupLab.keptEntries)
    #expect(try String(contentsOf: lab.logURL, encoding: .utf8).split(separator: "\n").count == LabsCleanupLab.keptEntries)
}

@Test @MainActor func comparisonSourcesAreRawTranscriptsNewestFirst() throws {
    let lab = LabsCleanupLab(directory: FileManager.default.temporaryDirectory)
    func run(_ minutes: Double, _ transcript: String, raw: String? = nil, cleaned: Bool = false, snippet: String? = nil,
             translated: String? = nil) -> RecordingRun {
        var run = RecordingRun(id: UUID(), date: Date(timeIntervalSince1970: minutes * 60), transcript: transcript, audioSeconds: 1, latency: 0,
                               averageDB: 0, peakDB: 0, input: "Mic", engine: "fast", model: "Parakeet", prompt: "")
        run.rawTranscript = raw
        run.snippetName = snippet
        run.translatedTo = translated
        if cleaned {
            run.cleanupResult = CleanupResult(id: run.id, provider: "groq", rawText: raw ?? "", text: transcript, outcome: .cleaned,
                                              elapsedSeconds: 0.2, preparationSeconds: nil, memoryRevision: 0, reason: nil)
        }
        return run
    }
    let runs = [
        run(5, "Send it to Maria.", raw: "um send it to maria", cleaned: true),
        run(4, "plain words as said"),
        run(3, "Snippet text", raw: "snippet address", snippet: "Address"),
        run(2, "Bonjour", raw: "hello", translated: "fr"),
        run(1, "um send it to maria"),
    ]
    let clip = TrainingClip(date: Date(timeIntervalSince1970: 270), duration: 1, speaker: "Oleg", language: "ru", appBundleID: nil,
                            engine: "fast", rawTranscript: "э привет", insertedText: nil)
    let sources = lab.sources(runs: runs, clips: [clip])
    #expect(sources.map(\.text) == ["um send it to maria", "э привет", "plain words as said"])
    #expect(sources.map(\.origin) == ["History", "Labs clip", "History"])
    #expect(sources[1].language == "ru" && sources[0].language == "" && sources[0].speechEngine == "fast")
}

@MainActor private final class SilentCapture: AudioCapturing {
    var inputDescription = "Synthetic input"
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?

    func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let pair = AsyncThrowingStream<AudioChunk, Error>.makeStream(bufferingPolicy: .bufferingOldest(128))
        continuation = pair.continuation
        return pair.stream
    }

    func emit() { continuation?.yield(AudioChunk(samples: Array(repeating: 0.1, count: 8_000), timestamp: 0)) }
    func stop() { continuation?.finish(); continuation = nil }
}

@MainActor private final class FixedEngine: TranscriptionEngine {
    let capabilities = EngineCapabilities(incrementalProcessing: false, requiresNetwork: false)
    func prepare() async throws {}
    func start(sessionID: UUID, language: String?, vocabulary: String, onPartial: (@Sendable (String) -> Void)?) async throws {}
    func append(_ chunk: AudioChunk, sessionID: UUID) async throws {}
    func finish(sessionID: UUID) async throws -> String { "um please call dolphin at noon today" }
    func cancel(sessionID: UUID) async {}
    func recognitionConfidence(sessionID: UUID) -> RecognitionConfidence? { nil }
}

@MainActor private final class DictationHarness {
    let project: URL
    let capture = SilentCapture()
    let engine = FixedEngine()
    var pasted: [String] = []
    var session: StudioSession!

    init(cleanup: any TextProcessor = qwen, labs: [LabsCleanupModel: any TextProcessor] = [.hex: hex, .spokenly: spokenly]) throws {
        project = try temporaryFolder()
        session = StudioSession(project: project, historyDirectory: project.appendingPathComponent("history"),
            permissions: StudioPermissions(microphoneStatus: { .authorized }, inputMonitoringStatus: { true },
                                           accessibilityStatus: { true }, requestAccessibility: { false },
                                           requestMicrophone: { false }, requestInputMonitoring: { false }, openSettings: { _ in false }),
            pastePreparer: { [unowned self] in { [unowned self] text, _ in self.pasted.append(text); return .sent } },
            engineBuilder: { [unowned self] _ in self.engine }, dictationKeyStore: .unavailable,
            cleanupProcessors: [.qwen: cleanup], labsCleanupProcessors: labs,
            modelDirectory: project.appendingPathComponent("Models"),
            captureBuilder: { [unowned self] _ in self.capture }, clipboardWriter: { _ in true })
        session.settings.cleanupTimeoutSeconds = 5
    }

    func dictate() async throws {
        session.startRecording()
        try await until { self.session.phase == .recording }
        capture.emit()
        try await until { self.session.capturedSeconds >= 0.5 }
        session.stopRecording()
        try await until { !self.session.phase.busy }
    }

    func logged() async -> [CleanupLogEntry] {
        await session.labsCleanup.settle()
        let reopened = LabsCleanupLab(directory: session.labs.directory)
        await reopened.loadLog()
        return reopened.entries
    }

    private func until(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    deinit { try? FileManager.default.removeItem(at: project) }
}

@Test @MainActor func prePassThenSettingsCleanupCleansDictationAndLogsIt() async throws {
    let harness = try DictationHarness()
    harness.session.settings.labsEnabled = true
    harness.session.settings.labs.cleanupPrePass = .hexThenSpokenly
    harness.session.settings.cleanupEngine = .qwen
    harness.session.settings.cleanupEnabled = true
    try await harness.dictate()
    #expect(harness.pasted == ["Please call dolphin at noon today.!"])
    let run = try #require(harness.session.runs.first)
    #expect(run.rawTranscript == "um please call dolphin at noon today" && run.cleanupResult?.provider == "hex → spokenly → qwen")
    let entry = try #require(await harness.logged().first)
    #expect(entry.source == .dictation && entry.engine == "Hex → Spokenly → Local Qwen" && entry.language == "en")
    #expect(entry.raw == "um please call dolphin at noon today" && entry.cleaned == "Please call dolphin at noon today.!")
    #expect(entry.stages.map(\.provider) == ["hex", "spokenly", "qwen"])
}

@Test @MainActor func prePassAloneCleansWhenCleanupIsOff() async throws {
    let harness = try DictationHarness()
    harness.session.settings.labsEnabled = true
    harness.session.settings.labs.cleanupPrePass = .hex
    #expect(!harness.session.settings.cleanupEnabled)
    try await harness.dictate()
    #expect(harness.pasted == ["please call dolphin at noon today"])
    #expect(harness.session.runs.first?.cleanupResult?.provider == "hex")
    #expect(await harness.logged().first?.engine == "Hex")
}

@Test @MainActor func aFailedSettingsCleanupPastesThePrePassedDictation() async throws {
    let harness = try DictationHarness(cleanup: FakeCleanup(identifier: "qwen") { _ in throw CleanupFailure.unavailable("Offline.") })
    harness.session.settings.labsEnabled = true
    harness.session.settings.labs.cleanupPrePass = .hex
    harness.session.settings.cleanupEngine = .qwen
    harness.session.settings.cleanupEnabled = true
    try await harness.dictate()
    #expect(harness.pasted == ["please call dolphin at noon today"])
    #expect(harness.session.status.contains("pasted with fillers removed"))
    #expect(harness.session.runs.first?.rawTranscript == "um please call dolphin at noon today")
}

@Test @MainActor func labsOnWithoutAPrePassLogsTheSettingsCleanup() async throws {
    let harness = try DictationHarness()
    harness.session.settings.labsEnabled = true
    try await harness.dictate()
    harness.session.settings.cleanupEngine = .qwen
    harness.session.settings.cleanupEnabled = true
    try await harness.dictate()
    #expect(harness.pasted == ["um please call dolphin at noon today", "um please call dolphin at noon today!"])
    let entries = await harness.logged()
    #expect(entries.map(\.engine) == ["No cleanup", "Local Qwen"])
    #expect(entries.map(\.cleaned) == ["um please call dolphin at noon today", "um please call dolphin at noon today!"])
}

@Test @MainActor func labsOffIgnoresThePrePassAndLogsNothing() async throws {
    let harness = try DictationHarness()
    harness.session.settings.labs.cleanupPrePass = .spokenly
    harness.session.settings.cleanupEngine = .qwen
    harness.session.settings.cleanupEnabled = true
    try await harness.dictate()
    #expect(harness.pasted == ["um please call dolphin at noon today!"])
    #expect(harness.session.runs.first?.cleanupResult?.provider == "qwen")
    await harness.session.labsCleanup.settle()
    #expect(!FileManager.default.fileExists(atPath: harness.session.labsCleanup.logURL.path))
}

@Test @MainActor func prePassesNeedTheirModels() throws {
    let harness = try DictationHarness(labs: [.hex: hex])
    #expect(harness.session.labsCleanupReady(.off) && harness.session.labsCleanupReady(.hex))
    #expect(!harness.session.labsCleanupReady(.spokenly) && !harness.session.labsCleanupReady(.hexThenSpokenly))
    #expect(harness.session.standardCleanupTitle == nil && harness.session.labsCleanupTitle(.hex) == "Hex")
    harness.session.settings.cleanupEngine = .qwen
    harness.session.settings.cleanupEnabled = true
    #expect(harness.session.labsCleanupTitle(.hex) == "Hex → Local Qwen" && harness.session.labsCleanupTitle(.off) == "Local Qwen")

    let root = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: root) }
    let bare = CleanupService(processors: [:], modelsRoot: root)
    #expect(bare.labInstalled.isEmpty && !bare.labDownloading)
}

@Test @MainActor func compareShowsEachStepOfAChain() async throws {
    let harness = try DictationHarness()
    harness.session.settings.labsEnabled = true
    harness.session.settings.cleanupEngine = .qwen
    harness.session.settings.cleanupEnabled = true
    let source = LabsCleanupLab.Source(id: UUID(), date: Date(), text: "um send it to maria", language: "en", origin: "History",
                                       speechEngine: "fast")
    await harness.session.compareCleanup(source, prePasses: [.off, .hex, .hexThenSpokenly])
    let results = harness.session.labsCleanup.results
    #expect(results[.off]?.text == "um send it to maria!" && results[.off]?.steps.isEmpty == true)
    #expect(results[.hex]?.text == "send it to maria!" && results[.hex]?.steps.map(\.title) == ["Hex", "Local Qwen"])
    #expect(results[.hexThenSpokenly]?.text == "Send it to maria.!")
    #expect(results[.hexThenSpokenly]?.steps.map(\.title) == ["Hex", "Spokenly", "Local Qwen"])
    #expect(harness.session.labsCleanup.running == nil)
}
