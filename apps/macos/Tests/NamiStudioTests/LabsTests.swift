import Foundation
import os
import Testing
import NamiCore
import NamiAudio
@testable import NamiStudio

@MainActor private final class LabsCapture: AudioCapturing {
    var inputDescription = "Synthetic Labs input"
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?

    func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let pair = AsyncThrowingStream<AudioChunk, Error>.makeStream(bufferingPolicy: .bufferingOldest(128))
        continuation = pair.continuation
        return pair.stream
    }

    func emit(seconds: Double) {
        continuation?.yield(AudioChunk(samples: Array(repeating: 0.1, count: Int(seconds * 16_000)), timestamp: 0))
    }

    func stop() { continuation?.finish(); continuation = nil }
}

@MainActor private final class LabsEngine: TranscriptionEngine {
    let capabilities = EngineCapabilities(incrementalProcessing: false, requiresNetwork: false)
    var transcript = "um please call dolphin at noon today"
    var confidence: RecognitionConfidence?
    func prepare() async throws {}
    func start(sessionID: UUID, language: String?, vocabulary: String, onPartial: (@Sendable (String) -> Void)?) async throws {}
    func append(_ chunk: AudioChunk, sessionID: UUID) async throws {}
    func finish(sessionID: UUID) async throws -> String { transcript }
    func cancel(sessionID: UUID) async {}
    func recognitionConfidence(sessionID: UUID) -> RecognitionConfidence? { confidence }
}

@MainActor private final class LabsCleanup: TextProcessor {
    nonisolated let identifier = "labs-cleanup"
    var output = "Please call Dolphin at noon today."
    func prepare() async throws {}
    func process(_ request: CleanupRequest) async throws -> String { output }
}

private final class ScriptedField: FieldProbing, @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<(readings: [FieldReading], reads: Int)>

    init(_ readings: [FieldReading]) {
        state = OSAllocatedUnfairLock(initialState: (readings, 0))
    }

    var reads: Int { state.withLock { $0.reads } }

    func read() -> FieldReading {
        state.withLock { state in
            let reading = state.readings[min(state.reads, state.readings.count - 1)]
            state.reads += 1
            return reading
        }
    }
}

private func labsProject() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("nami-labs-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor private func labsPermissions() -> StudioPermissions {
    StudioPermissions(microphoneStatus: { .authorized }, inputMonitoringStatus: { true },
                      accessibilityStatus: { true }, requestAccessibility: { false },
                      requestMicrophone: { false }, requestInputMonitoring: { false }, openSettings: { _ in false })
}

private func environment(_ field: FocusedField, limit: Duration = .seconds(5), sync: LabsSyncEnvironment = .unavailable) -> LabsEnvironment {
    LabsEnvironment(focusedField: { field }, random: { 1 }, settleDelay: .zero, pollInterval: .milliseconds(5),
                    observationLimit: limit, sync: sync)
}

@MainActor private func waitFor(_ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    try #require(condition())
}

@MainActor private final class LabsHarness {
    let project: URL
    let engine = LabsEngine()
    let capture = LabsCapture()
    let cleanup = LabsCleanup()
    var pasted: [String] = []
    var events: [String] = []
    var pasteResult: TranscriptPasteResult = .sent
    var session: StudioSession!

    init(field: FocusedField = FocusedField(), limit: Duration = .seconds(5), cleanupOn: Bool = true,
         sync: LabsSyncEnvironment = .unavailable) throws {
        project = try labsProject()
        session = StudioSession(project: project, historyDirectory: project.appendingPathComponent("history"),
            permissions: labsPermissions(), pastePreparer: { [unowned self] in { [unowned self] text, _ in
                self.pasted.append(text)
                self.events.append("paste")
                return self.pasteResult
            } },
            engineBuilder: { [unowned self] _ in self.engine }, dictationKeyStore: .unavailable,
            cleanupProcessors: [.qwen: cleanup], captureBuilder: { [unowned self] _ in self.capture },
            labsEnvironment: environment(field, limit: limit, sync: sync), clipboardWriter: { _ in true })
        if cleanupOn {
            session.settings.cleanupEngine = .qwen
            session.settings.cleanupEnabled = true
            session.settings.cleanupTimeoutSeconds = 5
        }
    }

    func enableCollection() {
        session.settings.labsEnabled = true
        session.settings.labs.collect = true
    }

    func dictate() async throws {
        session.startRecording()
        try await waitFor { self.session.phase == .recording }
        capture.emit(seconds: 0.5)
        try await waitFor { self.session.capturedSeconds >= 0.5 }
        session.stopRecording()
        try await waitFor { !self.session.phase.busy }
    }

    func clips() async -> [TrainingClip] {
        await session.labs.settle()
        await session.labs.load()
        return session.labs.clips
    }

    deinit { try? FileManager.default.removeItem(at: project) }
}

@Test func labsSettingsAreOffByDefaultAndDecodeOlderFiles() throws {
    let project = try labsProject(); defer { try? FileManager.default.removeItem(at: project) }
    let defaults = try StudioSettings.load(project: project)
    #expect(!defaults.labsEnabled && !defaults.labs.collect && defaults.labs.observeCorrections)
    #expect(defaults.labs.speaker == "Oleg" && defaults.labs.speakers == ["Oleg", "Delphine"])
    #expect(!defaults.collectsTrainingData)

    try Data(#"{"studio": {"language": "fr", "labsEnabled": true, "labs": {"collect": true, "speaker": "Anna"}}}"#.utf8)
        .write(to: project.appendingPathComponent("nami.json"))
    var loaded = try StudioSettings.load(project: project)
    #expect(loaded.labsEnabled && loaded.labs.collect && loaded.collectsTrainingData)
    #expect(loaded.labs.speaker == "Anna" && loaded.labs.speakers == ["Oleg", "Delphine", "Anna"])
    loaded.labs.addSpeaker("  delphine ")
    #expect(loaded.labs.speaker == "Delphine" && loaded.labs.speakers.count == 3)
    loaded.labsEnabled = false
    #expect(!loaded.collectsTrainingData)
    try loaded.save(project: project)
    let saved = try StudioSettings.load(project: project)
    #expect(!saved.labsEnabled && saved.labs.speaker == "Delphine" && saved.language == "fr")
}

@Test @MainActor func labsIsAPageOfTheMainWindowOnlyWhileLabsIsOn() {
    typealias Page = StudioView.Page
    let pages = Page.rail.map(RailEntry.page)
    #expect(GhostRail.entries(labs: false) == pages + [.divider(above: .settings), .page(.settings)])
    #expect(GhostRail.entries(labs: true)
        == pages + [.divider(above: .settings), .page(.settings), .divider(above: .labs), .page(.labs)])
    #expect(Page.sheetSections(labs: false) == Page.sheetSections)
    #expect(Page.sheetSections(labs: true) == Page.sheetSections + [.labs])
    #expect(Page.labs.railTitle == "Labs" && Page.labs.settingsPage == nil && Page.labs.help?.title == "Labs")
    #expect(Page.labs.shortcutLabel == "⌘7")
    #expect(Page.section(forShortcut: 7, labs: true) == .labs && Page.section(forShortcut: 7, labs: false) == nil)
    #expect(Page.section(forShortcut: 8, labs: true) == nil)
    #expect((1...6).map { Page.section(forShortcut: $0, labs: true) } == Page.sheetSections)
}

@Test @MainActor func labsOffCollectsNothing() async throws {
    for (labs, collect) in [(false, true), (true, false), (false, false)] {
        let harness = try LabsHarness(field: FocusedField(bundleID: "com.example.chat"))
        harness.session.settings.labsEnabled = labs
        harness.session.settings.labs.collect = collect
        try await harness.dictate()
        #expect(harness.pasted == [harness.cleanup.output])
        #expect(await harness.clips().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: harness.session.labs.clipsDirectory.path))
        #expect(harness.session.runs.count == 1)
    }
}

@Test @MainActor func collectsAudioAndTheRawTranscriptBeforeCleanup() async throws {
    let harness = try LabsHarness(field: FocusedField(bundleID: "com.example.chat"))
    harness.pasteResult = .targetUnavailable
    harness.enableCollection()
    harness.session.settings.labs.addSpeaker("Delphine")
    try await harness.dictate()
    let clip = try #require(await harness.clips().first)
    #expect(clip.rawTranscript == harness.engine.transcript)
    #expect(clip.insertedText == harness.cleanup.output)
    #expect(clip.speaker == "Delphine" && clip.language == "en" && clip.appBundleID == "com.example.chat")
    #expect(clip.engine == "fast" && abs(clip.duration - 0.5) < 0.01)
    #expect(clip.status == .unverified && clip.label == harness.engine.transcript && clip.exportable)
    let audio = try AudioFile.read(harness.session.labs.clipsDirectory.appendingPathComponent(clip.id.uuidString + ".wav"))
    #expect(audio.count == 8_000)
    #expect(harness.session.labs.summary.speakerLine == "Delphine 1 s")
}

@Test @MainActor func autoLanguageIsDetectedFromTheTranscript() async throws {
    let harness = try LabsHarness(cleanupOn: false)
    harness.enableCollection()
    harness.session.settings.language = "auto"
    harness.engine.transcript = "Bonjour, je voudrais réserver une table pour ce soir à huit heures."
    try await harness.dictate()
    #expect(try #require(await harness.clips().first).language == "fr")
}

@Test @MainActor func aSmallFixInTheFieldBecomesTheRawFormLabel() async throws {
    let field = ScriptedField([
        FieldReading(value: "Hi Anna, Please call Dolphin at noon today.", cursor: 43),
        FieldReading(value: "Hi Anna, Please call Delphine at noon today."),
        FieldReading(value: "Hi Anna, Please call Delphine at noon today.", focused: false),
    ])
    let harness = try LabsHarness(field: FocusedField(bundleID: "com.apple.mail", probe: field))
    harness.enableCollection()
    try await harness.dictate()
    let clip = try #require(await harness.clips().first)
    #expect(clip.status == .corrected)
    #expect(clip.label == "um please call Delphine at noon today")
    #expect(clip.source == "auto" && clip.exportable)
    #expect(field.reads == 3)
    #expect(harness.events == ["paste"])
}

@Test @MainActor func aBigChangeWaitsForReviewAndAcceptingMakesItReviewed() async throws {
    let field = ScriptedField([
        FieldReading(value: "Please call Dolphin at noon today."),
        FieldReading(value: "Please call Delphine at one today.", focused: false),
    ])
    let harness = try LabsHarness(field: FocusedField(probe: field))
    harness.enableCollection()
    try await harness.dictate()
    let clip = try #require(await harness.clips().first)
    #expect(clip.status == .flagged && clip.flags == [.bigCorrection])
    #expect(clip.reviewText == "um please call Delphine at one today")
    #expect(harness.session.labs.reviewQueue.map(\.id) == [clip.id])
    #expect(harness.session.labs.summary.exportableClips == 0 && harness.session.labs.summary.waiting == 1)

    harness.session.labs.accept(clip.id, text: "um please call Delphine at noon today")
    #expect(harness.session.labs.reviewQueue.isEmpty)
    let reloaded = LabsLibrary(directory: harness.session.labs.directory, environment: .unavailable)
    await reloaded.load()
    let stored = try #require(reloaded.clips.first)
    #expect(stored.status == .reviewed && stored.source == "reviewed" && stored.label == "um please call Delphine at noon today")
}

@Test @MainActor func observingNeverHoldsUpThePasteAndStopsWhenCollectionIsOff() async throws {
    let field = ScriptedField([FieldReading(value: "Please call Dolphin at noon today.")])
    let harness = try LabsHarness(field: FocusedField(probe: field), limit: .seconds(60))
    harness.enableCollection()
    try await harness.dictate()
    #expect(harness.pasted == [harness.cleanup.output])
    try await waitFor { harness.session.labs.observing == 1 && field.reads > 1 }
    harness.session.settings.labs.collect = false
    #expect(harness.session.labs.observing == 0)
    let clip = try #require(await harness.clips().first)
    #expect(clip.status == .unverified)
    try await harness.dictate()
    #expect(await harness.clips().count == 1)
}

@Test @MainActor func secureFieldsAndPasswordManagersAreSkipped() async throws {
    let field = ScriptedField([FieldReading(value: "secret")])
    let harness = try LabsHarness(field: FocusedField(bundleID: "com.1password.1password", probe: field, secure: true))
    harness.enableCollection()
    try await harness.dictate()
    #expect(await harness.clips().isEmpty)
    #expect(field.reads == 0)
}

@Test @MainActor func unsureRecognitionIsFlaggedForReview() async throws {
    let harness = try LabsHarness(cleanupOn: false)
    harness.engine.transcript = "send it to Delphine"
    harness.engine.confidence = RecognitionConfidence(overall: 0.9, words: [.init(text: "Delphine", confidence: 0.2)])
    harness.pasteResult = .targetUnavailable
    harness.enableCollection()
    try await harness.dictate()
    let clip = try #require(await harness.clips().first)
    #expect(clip.status == .flagged && clip.flags == [.lowConfidence] && clip.uncertainWords == ["Delphine"])
}

@Test @MainActor func importsRetriesAndSnippetsAreNotObserved() async throws {
    let field = ScriptedField([FieldReading(value: "anything")])
    let harness = try LabsHarness(field: FocusedField(probe: field), cleanupOn: false)
    harness.enableCollection()
    harness.session.snippets.triggerWord = "snippet"
    harness.session.snippets.snippets = [Snippet(phrases: "sig", template: "Best, Oleg")]
    harness.engine.transcript = "snippet sig"
    try await harness.dictate()
    let clip = try #require(await harness.clips().first)
    #expect(clip.insertedText == nil && clip.status == .unverified && field.reads == 0)
    let run = try #require(harness.session.runs.first)
    harness.session.retranscribeRun(run.id)
    try await waitFor { !harness.session.phase.busy }
    #expect(await harness.clips().count == 1)
}

@MainActor private func storedClip(_ status: TrainingClip.Status, raw: String, in directory: URL,
                                   date: Date, samples: Int = 16_000) throws -> TrainingClip {
    var clip = TrainingClip(date: date, duration: Double(samples) / 16_000, speaker: "Oleg", language: "en", appBundleID: nil,
                            engine: "fast", rawTranscript: raw, insertedText: raw.capitalized)
    switch status {
    case .confirmed: clip.finish(.edited(raw.capitalized), spotCheck: false)
    case .reviewed: clip.finish(.notObserved, spotCheck: true); clip.accept(raw + " checked")
    case .flagged: clip.finish(.notObserved, spotCheck: true)
    default: break
    }
    try LabsStore.write(clip, samples: Array(repeating: 0.25, count: samples), in: directory)
    return clip
}

@Test @MainActor func exportWritesAudioAndANeMoManifest() async throws {
    let root = try labsProject(); defer { try? FileManager.default.removeItem(at: root) }
    let library = LabsLibrary(directory: root.appendingPathComponent("Labs"), environment: .unavailable)
    let now = Date()
    let confirmed = try storedClip(.confirmed, raw: "first one here", in: library.clipsDirectory, date: now.addingTimeInterval(-30))
    let reviewed = try storedClip(.reviewed, raw: "second one", in: library.clipsDirectory, date: now.addingTimeInterval(-20), samples: 24_000)
    let flagged = try storedClip(.flagged, raw: "third one", in: library.clipsDirectory, date: now.addingTimeInterval(-10))
    let interrupted = try storedClip(.observing, raw: "fourth one", in: library.clipsDirectory, date: now)
    await library.load()
    #expect(library.clips.map(\.id) == [interrupted.id, flagged.id, reviewed.id, confirmed.id])
    #expect(library.clips.first?.status == .unverified)
    #expect(library.reviewQueue.map(\.id) == [flagged.id])

    let destination = root.appendingPathComponent("Exports")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let result = try await library.export(into: destination)
    #expect(result.clips == 3 && result.missingAudio == 0 && abs(result.seconds - 3.5) < 0.001)
    #expect(result.folder.lastPathComponent.hasPrefix("nami-dataset-"))
    let manifest = try String(contentsOf: result.folder.appendingPathComponent("manifest.jsonl"), encoding: .utf8)
    let lines = manifest.split(separator: "\n").map(String.init)
    #expect(lines.count == 3 && manifest.hasSuffix("\n"))
    let objects = try lines.map { try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
    #expect(objects.map { $0["text"] as? String } == ["first one here", "second one checked", "fourth one"])
    #expect(objects.map { $0["source"] as? String } == ["auto", "reviewed", "auto"])
    #expect(objects.map { $0["duration"] as? Double } == [1, 1.5, 1])
    #expect(objects.allSatisfy { $0["speaker"] as? String == "Oleg" && $0["language"] as? String == "en" })
    for object in objects {
        let path = try #require(object["audio_filepath"] as? String)
        #expect(path.hasPrefix("audio/") && path.hasSuffix(".wav"))
        let wav = try Data(contentsOf: result.folder.appendingPathComponent(path))
        #expect(String(decoding: wav[0..<4], as: UTF8.self) == "RIFF" && String(decoding: wav[8..<12], as: UTF8.self) == "WAVE")
        #expect(wav[22] == 1 && wav[23] == 0)
        #expect(wav[24..<28].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } == 16_000)
        #expect(wav[34] == 16)
    }
    #expect(!manifest.contains(flagged.id.uuidString))
    let second = try await library.export(into: destination)
    #expect(second.folder != result.folder)
}

@Test @MainActor func discardAndDeleteAllRemoveClipsFromDisk() async throws {
    let root = try labsProject(); defer { try? FileManager.default.removeItem(at: root) }
    let library = LabsLibrary(directory: root.appendingPathComponent("Labs"), environment: .unavailable)
    let flagged = try storedClip(.flagged, raw: "one", in: library.clipsDirectory, date: Date())
    _ = try storedClip(.confirmed, raw: "two", in: library.clipsDirectory, date: Date())
    await library.load()
    library.discard(flagged.id)
    #expect(library.clips.count == 1 && library.reviewQueue.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: library.clipsDirectory.appendingPathComponent(flagged.id.uuidString + ".wav").path))
    library.deleteAll()
    #expect(library.clips.isEmpty && library.summary.clips == 0)
    #expect(!FileManager.default.fileExists(atPath: library.clipsDirectory.path))
}

@Test @MainActor func syncFollowsTheLabsAndSyncSwitches() async throws {
    let stub = EmberStub()
    let harness = try LabsHarness(field: FocusedField(bundleID: "com.example.chat"), sync: stub.environment())
    harness.session.settings.labs.server = stub.base
    harness.session.startLabs()
    try await harness.dictate()
    #expect(!harness.session.settings.syncsTrainingData && stub.log.isEmpty)

    harness.session.settings.labs.sync = false
    harness.enableCollection()
    try await harness.dictate()
    #expect(await harness.clips().count == 1 && stub.log.isEmpty && !harness.session.labs.sync.active)

    harness.session.settings.labs.sync = true
    try await waitFor { harness.session.labs.sync.active }
    await harness.session.labs.settle()
    let clip = try #require(harness.session.labs.clips.first)
    #expect(stub.clip(clip.id)?.meta.text == "um please call dolphin at noon today")
    #expect(stub.clip(clip.id)?.meta.app == "com.example.chat")

    harness.session.settings.labsEnabled = false
    let requests = stub.log.count
    harness.session.labs.sync.refresh()
    await harness.session.labs.settle()
    #expect(!harness.session.labs.sync.active && stub.log.count == requests)
}

@Test @MainActor func aStalledServerNeverHoldsUpDictation() async throws {
    let stub = EmberStub()
    stub.hold()
    let harness = try LabsHarness(field: FocusedField(bundleID: "com.example.chat"), sync: stub.environment())
    harness.session.settings.labs.server = stub.base
    harness.enableCollection()
    try await harness.dictate()
    try await waitFor { stub.heldCount > 0 }
    try await harness.dictate()
    #expect(harness.pasted == [harness.cleanup.output, harness.cleanup.output])
    #expect(!harness.session.phase.busy && harness.session.runs.count == 2 && stub.clips.isEmpty)

    stub.release()
    let clips = await harness.clips()
    #expect(clips.count == 2 && stub.clips.count == 2 && harness.session.labs.sync.state.pending == 0)
}
