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

@Test func labsCleanupEngineIsStandardUnlessChosen() throws {
    let project = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: project) }
    #expect(try StudioSettings.load(project: project).labs.cleanupEngine == .standard)
    try Data(#"{"studio": {"labsEnabled": true, "labs": {"cleanupEngine": "hexThenSpokenly"}}}"#.utf8)
        .write(to: project.appendingPathComponent("nami.json"))
    var settings = try StudioSettings.load(project: project)
    #expect(settings.labs.cleanupEngine == .hexThenSpokenly && StudioSession.labsCleanupEngine(settings) == .hexThenSpokenly)
    settings.labsEnabled = false
    #expect(StudioSession.labsCleanupEngine(settings) == .standard)
    settings.labs.cleanupEngine = .spokenly
    try settings.save(project: project)
    #expect(try StudioSettings.load(project: project).labs.cleanupEngine == .spokenly)
    try Data(#"{"studio": {"labs": {"cleanupEngine": "retired-engine", "speaker": "Anna"}}}"#.utf8)
        .write(to: project.appendingPathComponent("nami.json"))
    let older = try StudioSettings.load(project: project)
    #expect(older.labs.cleanupEngine == .standard && older.labs.speaker == "Anna")
    #expect(LabsCleanupEngine.hexThenStandard.title(standard: "Groq") == "Hex → Groq")
}

@Test @MainActor func labRunChainsHexIntoTheNextStage() async throws {
    let root = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: root) }
    let cleanup = service(root)
    #expect(cleanup.labInstalled == [.hex, .spokenly])
    let request = CleanupRequest(rawText: "um send the report to maria by friday", language: "en")

    let both = try await cleanup.runLab(request, engine: .hexThenSpokenly, standard: .qwen, standardEnabled: true, timeout: 5, source: "Test")
    #expect(both.result.text == "Send the report to maria by friday.")
    #expect(both.result.outcome == .cleaned && both.result.provider == "hex → spokenly" && both.result.reason == nil)
    #expect(both.stages.map(\.text) == ["send the report to maria by friday", "Send the report to maria by friday."])

    let groq = try await cleanup.runLab(request, engine: .hexThenStandard, standard: .qwen, standardEnabled: true, timeout: 5, source: "Test")
    #expect(groq.result.text == "send the report to maria by friday!" && groq.result.provider == "hex → qwen")
    let off = try await cleanup.runLab(request, engine: .hexThenStandard, standard: .qwen, standardEnabled: false, timeout: 5, source: "Test")
    #expect(off.result.text == "send the report to maria by friday" && off.stages.count == 1)
    let alone = try await cleanup.runLab(request, engine: .spokenly, standard: .qwen, standardEnabled: true, timeout: 5, source: "Test")
    #expect(alone.result.text == "Um send the report to maria by friday." && alone.stages.count == 1)
}

@Test @MainActor func aFailedLabStagePassesItsInputOn() async throws {
    let root = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: root) }
    let offline = FakeCleanup(identifier: "spokenly") { _ in throw CleanupFailure.unavailable("Spokenly is offline.") }
    let request = CleanupRequest(rawText: "um what is the capital of france and why is it called that", language: "en")
    let failed = try await service(root, labs: [.hex: hex, .spokenly: offline])
        .runLab(request, engine: .hexThenSpokenly, standard: .qwen, standardEnabled: true, timeout: 5, source: "Test")
    #expect(failed.result.text == "what is the capital of france and why is it called that")
    #expect(failed.result.outcome == .cleaned && failed.result.reason == "Spokenly is offline.")
    #expect(failed.stages.map(\.outcome) == ["cleaned", "unavailable"])

    let answers = FakeCleanup(identifier: "spokenly") { _ in "Paris." }
    let rejected = try await service(root, labs: [.hex: hex, .spokenly: answers])
        .runLab(request, engine: .hexThenSpokenly, standard: .qwen, standardEnabled: true, timeout: 5, source: "Test")
    #expect(rejected.result.text == "what is the capital of france and why is it called that")
    #expect(rejected.stages.last?.outcome == "invalidOutput")

    let missing = service(root, labs: [.hex: hex])
    #expect(missing.labInstalled == [.hex])
    let partial = try await missing.runLab(request, engine: .hexThenSpokenly, standard: .qwen, standardEnabled: true,
                                           timeout: 5, source: "Test")
    #expect(partial.result.text == "what is the capital of france and why is it called that")
    #expect(partial.stages.last?.outcome == "unavailable" && partial.result.reason?.contains("Download") == true)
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

    init() throws {
        project = try temporaryFolder()
        session = StudioSession(project: project, historyDirectory: project.appendingPathComponent("history"),
            permissions: StudioPermissions(microphoneStatus: { .authorized }, inputMonitoringStatus: { true },
                                           accessibilityStatus: { true }, requestAccessibility: { false },
                                           requestMicrophone: { false }, requestInputMonitoring: { false }, openSettings: { _ in false }),
            pastePreparer: { [unowned self] in { [unowned self] text, _ in self.pasted.append(text); return .sent } },
            engineBuilder: { [unowned self] _ in self.engine }, dictationKeyStore: .unavailable,
            cleanupProcessors: [.qwen: qwen], labsCleanupProcessors: [.hex: hex, .spokenly: spokenly],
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

@Test @MainActor func labsEngineCleansDictationAndLogsIt() async throws {
    let harness = try DictationHarness()
    harness.session.settings.labsEnabled = true
    harness.session.settings.labs.cleanupEngine = .hexThenSpokenly
    #expect(!harness.session.settings.cleanupEnabled)
    try await harness.dictate()
    #expect(harness.pasted == ["Please call dolphin at noon today."])
    let run = try #require(harness.session.runs.first)
    #expect(run.rawTranscript == "um please call dolphin at noon today" && run.cleanupResult?.provider == "hex → spokenly")
    let entry = try #require(await harness.logged().first)
    #expect(entry.source == .dictation && entry.engine == "Hex → Spokenly" && entry.language == "en")
    #expect(entry.raw == "um please call dolphin at noon today" && entry.cleaned == "Please call dolphin at noon today.")
    #expect(entry.stages.map(\.provider) == ["hex", "spokenly"])
}

@Test @MainActor func labsOnWithTheSettingsCleanupLogsWhatRan() async throws {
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

@Test @MainActor func labsOffIgnoresTheLabsEngineAndLogsNothing() async throws {
    let harness = try DictationHarness()
    harness.session.settings.labs.cleanupEngine = .spokenly
    harness.session.settings.cleanupEngine = .qwen
    harness.session.settings.cleanupEnabled = true
    try await harness.dictate()
    #expect(harness.pasted == ["um please call dolphin at noon today!"])
    #expect(harness.session.runs.first?.cleanupResult?.provider == "qwen")
    await harness.session.labsCleanup.settle()
    #expect(!FileManager.default.fileExists(atPath: harness.session.labsCleanup.logURL.path))
}

@Test @MainActor func labsEnginesNeedTheirModels() throws {
    let harness = try DictationHarness()
    #expect(harness.session.labsCleanupReady(.spokenly) && harness.session.labsCleanupReady(.hexThenSpokenly))
    #expect(!harness.session.labsCleanupReady(.hexThenStandard))
    harness.session.settings.cleanupEngine = .qwen
    harness.session.settings.cleanupEnabled = true
    #expect(harness.session.labsCleanupReady(.hexThenStandard))
    #expect(harness.session.labsCleanupTitle(.hexThenStandard) == "Hex → Local Qwen")

    let root = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: root) }
    let bare = CleanupService(processors: [:], modelsRoot: root)
    #expect(bare.labInstalled.isEmpty && !bare.labDownloading)
}
