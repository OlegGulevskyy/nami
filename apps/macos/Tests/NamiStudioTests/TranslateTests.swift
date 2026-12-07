import AppKit
import CoreGraphics
import Foundation
import Testing
import NamiAudio
import NamiCore
@testable import NamiStudio

/// Answers Groq chat requests from a script and records them; never touches the network.
private final class ScriptedGroq: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [URLRequest] = []
    private let respond: @Sendable (URLRequest, Int) async throws -> (Data, URLResponse)

    init(_ respond: @escaping @Sendable (URLRequest, Int) async throws -> (Data, URLResponse)) { self.respond = respond }

    var requests: [URLRequest] { lock.withLock { log } }
    var models: [String] { requests.compactMap { (try? json($0))?["model"] as? String } }

    var transport: HTTPTransport {
        { [self] request in
            if request.url == GroqCleanupClient.modelsEndpoint { return http(200) }
            let attempt = lock.withLock { log.append(request); return log.count - 1 }
            return try await respond(request, attempt)
        }
    }
}

private func http(_ status: Int, _ body: String = "{}") -> (Data, URLResponse) {
    (Data(body.utf8), HTTPURLResponse(url: GroqCleanupClient.endpoint, statusCode: status, httpVersion: nil, headerFields: nil)!)
}

private func answer(_ content: String) -> (Data, URLResponse) {
    let body: [String: Any] = ["choices": [["index": 0, "message": ["role": "assistant", "content": content]]]]
    return http(200, String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self))
}

private func json(_ request: URLRequest) throws -> [String: Any] {
    let body = try #require(request.httpBody)
    return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
}

private func messages(_ request: URLRequest) throws -> [[String: String]] {
    try #require(try json(request)["messages"] as? [[String: String]])
}

@Test func translationUsesGPTOSSAndFallsBackToQwenWhenItIsBusy() async throws {
    let groq = ScriptedGroq { _, attempt in attempt == 0 ? http(429) : answer("Vous me manquez tellement.") }
    var session = TranslationSession(original: "I miss you guys so much", source: "en", target: "fr")
    let result = try await GroqTranslator(transport: groq.transport).translate(session, .first, apiKey: "k")
    #expect(result.text == "Vous me manquez tellement.")
    #expect(result.model == "qwen/qwen3.8-27b")
    #expect(groq.models == ["openai/gpt-oss-120b", "qwen/qwen3.8-27b"])
    let first = try json(groq.requests[0])
    #expect(first["reasoning_effort"] as? String == "low")
    #expect(first["include_reasoning"] as? Bool == false)
    #expect((first["temperature"] as? NSNumber)?.doubleValue == 0.2)

    session.add(result.text, for: .first)
    let again = ScriptedGroq { _, _ in answer("\"Tu me manques trop.\"") }
    let rewrite = try await GroqTranslator(transport: again.transport).translate(session, .tone(.casual), apiKey: "k")
    #expect(rewrite.text == "Tu me manques trop.")
    #expect(try messages(again.requests[0]).count == 4)
    #expect((try json(again.requests[0])["temperature"] as? NSNumber)?.doubleValue == 0.5)
}

@Test func translationFailuresAreShortAndSayWhatToDo() async {
    let offline = GroqTranslator(transport: { _ in throw URLError(.notConnectedToInternet) })
    let session = TranslationSession(original: "salut", source: "fr", target: "en")
    await #expect(throws: TranslationFailure.groq(.offline)) { try await offline.translate(session, .first, apiKey: "k") }
    #expect(TranslationFailure.groq(.offline).localizedDescription.contains("Check your connection"))
    #expect(TranslationFailure.groq(.http(401)).localizedDescription.contains("rejected the key"))
    #expect(TranslationFailure.noKey.localizedDescription == "Translate needs a Groq key. Add it in Settings → Models.")
}

@Test func translateAndItsLanguageAreRememberedAndOldSettingsStillLoad() throws {
    let old = try JSONDecoder().decode(StudioSettings.self, from: Data(#"{"language":"ru"}"#.utf8))
    #expect(!old.translateEnabled && old.translationTarget == "fr")
    var settings = old
    settings.translateEnabled = true
    settings.translationTarget = "en"
    let again = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(settings))
    #expect(again.translateEnabled && again.translationTarget == "en" && again.language == "ru")
    let unknown = try JSONDecoder().decode(StudioSettings.self, from: Data(#"{"translationTarget":"xx"}"#.utf8))
    #expect(unknown.translationTarget == "fr")
}

@Test func panelKeysInsertCopyCloseAndStepThroughVersions() {
    #expect(TranslationKey(keyCode: 36, modifiers: [], characters: "\r") == .insert)
    #expect(TranslationKey(keyCode: 76, modifiers: [], characters: "\u{3}") == .insert)
    #expect(TranslationKey(keyCode: 53, modifiers: [], characters: "\u{1b}") == .dismiss)
    #expect(TranslationKey(keyCode: 8, modifiers: .command, characters: "c") == .copy)
    // Another keyboard layout still has ⌘C on the same key.
    #expect(TranslationKey(keyCode: 8, modifiers: .command, characters: "с") == .copy)
    #expect(TranslationKey(keyCode: 123, modifiers: [], characters: nil) == .previous)
    #expect(TranslationKey(keyCode: 124, modifiers: [], characters: nil) == .next)
    #expect(TranslationKey(keyCode: 48, modifiers: [], characters: "\t") == .flip)
    #expect(TranslationKey(keyCode: 8, modifiers: [], characters: "c") == nil)
    #expect(TranslationKey(keyCode: 36, modifiers: .control, characters: "\r") == nil)
    #expect(TranslationKey(keyCode: 9, modifiers: .command, characters: "v") == nil)
}

@Test func shiftOptionCommandTapsAreTheirOwnGesture() {
    func tap(_ gesture: inout ModifierTapGesture, _ chord: CGEventFlags, at time: Double) -> ModifierTapGesture.Action? {
        _ = gesture.handle(type: .flagsChanged, flags: .maskShift, time: time, phase: .idle)
        _ = gesture.handle(type: .flagsChanged, flags: chord, time: time + 0.02, phase: .idle)
        return gesture.handle(type: .flagsChanged, flags: [], time: time + 0.04, phase: .idle)
    }
    let all: CGEventFlags = [.maskShift, .maskAlternate, .maskCommand]
    var translate = ModifierTapGesture.translate
    #expect(tap(&translate, all, at: 0) == nil)
    #expect(tap(&translate, all, at: 0.2) == .start)
    var dictation = ModifierTapGesture()
    #expect(tap(&dictation, all, at: 0) == nil && tap(&dictation, all, at: 0.2) == nil)
    var plain = ModifierTapGesture.translate
    #expect(tap(&plain, [.maskAlternate, .maskCommand], at: 0) == nil && tap(&plain, [.maskAlternate, .maskCommand], at: 0.2) == nil)
}

// MARK: - Session

@MainActor private final class Capture: AudioCapturing {
    var inputDescription = "Synthetic test input"
    var starts = 0
    var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        starts += 1
        let pair = AsyncThrowingStream<AudioChunk, Error>.makeStream(bufferingPolicy: .bufferingOldest(128))
        continuation = pair.continuation
        return pair.stream
    }
    func emit(seconds: Double) {
        continuation?.yield(AudioChunk(samples: Array(repeating: 0.1, count: Int(seconds * 16000)), timestamp: 0))
    }
    func stop() { continuation?.finish(); continuation = nil }
}

@MainActor private final class ScriptedEngine: TranscriptionEngine {
    let capabilities = EngineCapabilities(incrementalProcessing: false, requiresNetwork: false)
    var transcript = "мам привет мы завтра приедем"
    func prepare() async throws {}
    func start(sessionID: UUID, language: String?, vocabulary: String, onPartial: (@Sendable (String) -> Void)?) async throws {}
    func append(_ chunk: AudioChunk, sessionID: UUID) async throws {}
    func finish(sessionID: UUID) async throws -> String { transcript }
    func cancel(sessionID: UUID) async {}
}

private struct RejectingCleanup: TextProcessor {
    var identifier = "rejecting"
    func prepare() async throws {}
    func process(_ request: CleanupRequest) async throws -> String {
        Issue.record("A translation must not be cleaned up")
        return request.rawText
    }
}

@MainActor private func permitted() -> StudioPermissions {
    StudioPermissions(microphoneStatus: { .authorized }, inputMonitoringStatus: { true },
                      accessibilityStatus: { true }, requestAccessibility: { false },
                      requestMicrophone: { false }, requestInputMonitoring: { false }, openSettings: { _ in false })
}

@MainActor private func eventually(_ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    try #require(condition())
}

@MainActor private final class Harness {
    let project: URL
    let engine: ScriptedEngine
    let capture: Capture
    var keys: [DictationProvider: String] = [.groq: "gsk-test"]
    var pasted: [String] = []
    var copied: [String] = []
    var pasteResult = TranscriptPasteResult.sent
    let session: StudioSession

    init(groq: ScriptedGroq) throws {
        project = FileManager.default.temporaryDirectory.appendingPathComponent("nami-translate-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let engine = ScriptedEngine(), capture = Capture()
        self.engine = engine
        self.capture = capture
        weak var me: Harness?
        session = StudioSession(project: project, historyDirectory: project.appendingPathComponent("history"),
            permissions: permitted(),
            pastePreparer: { { text, _ in me?.pasted.append(text); return me?.pasteResult ?? .failed } },
            engineBuilder: { _ in engine },
            dictationKeyStore: DictationAPIKeyStore(load: { me?.keys[$0] }, save: { me?.keys[$0] = $1 }),
            cleanupProcessors: [.groq: RejectingCleanup(), .qwen4: RejectingCleanup()],
            captureBuilder: { _ in capture },
            clipboardWriter: { me?.copied.append($0); return true })
        me = self
        session.translation.translator = GroqTranslator(transport: groq.transport)
        session.translation.noticeDuration = .seconds(30)
        session.translationFocusDelay = .zero
        session.settings.language = "ru"
        session.setCleanupMode(.groq)
    }

    func record(_ words: String) async throws {
        engine.transcript = words
        session.startRecording()
        try await eventually { session.phase == .recording }
        capture.emit(seconds: 0.1)
        try await eventually { session.capturedSeconds >= 0.1 }
        session.stopRecording()
        try await eventually { !session.phase.busy }
    }

    func storedRun() throws -> RecordingRun {
        try #require(try RecordingHistoryStore(directory: session.historyDirectory).load().runs.first)
    }

    deinit { try? FileManager.default.removeItem(at: project) }
}

@Test @MainActor func aTranslateTakeOpensThePanelInsteadOfPastingAndInsertPastesTheChosenVersion() async throws {
    let groq = ScriptedGroq { request, attempt in
        let last = (try? messages(request).last?["content"]) ?? ""
        return attempt == 0 ? answer("Coucou maman, on arrive demain.")
            : last.contains("casual") ? answer("Coucou maman ! On arrive demain 😊") : http(500)
    }
    let harness = try Harness(groq: groq)
    let session = harness.session
    session.settings.translateEnabled = true

    session.startRecording()
    try await eventually { session.phase == .recording }
    #expect(session.recordingMode == .translation && session.listeningLabel == "→ French")
    harness.capture.emit(seconds: 0.1)
    try await eventually { session.capturedSeconds >= 0.1 }
    session.stopRecording()
    try await eventually { session.translation.hasTranslation }

    #expect(harness.pasted.isEmpty && harness.copied.isEmpty)
    #expect(session.translation.state.text == "Coucou maman, on arrive demain.")
    let sent = try messages(groq.requests[0])
    #expect(groq.models.first == "openai/gpt-oss-120b")
    #expect(sent[0]["content"]?.contains("into French") == true)
    #expect(sent[1]["content"] == "Dictated message (Russian):\nмам привет мы завтра приедем")
    try await eventually { (try? harness.storedRun().translatedTo) == "fr" }
    var run = try harness.storedRun()
    #expect(run.transcript == "Coucou maman, on arrive demain." && run.rawTranscript == "мам привет мы завтра приедем")
    #expect(run.cleanupResult == nil)

    session.translation.adjust(.tone(.casual))
    try await eventually { session.translation.state.session?.position == "2/2" }
    #expect(session.translation.state.session?.current?.request.tone == .casual)
    session.translation.goBack()
    session.translation.goForward()
    session.insertTranslation()
    try await eventually { !harness.pasted.isEmpty }
    #expect(harness.pasted == ["Coucou maman ! On arrive demain 😊"])
    #expect(harness.copied == ["Coucou maman ! On arrive demain 😊"])
    #expect(!session.translation.isOpen && session.translation.notice == nil)
    run = try harness.storedRun()
    #expect(run.transcript == "Coucou maman ! On arrive demain 😊" && run.rawTranscript == "мам привет мы завтра приедем")
}

@Test @MainActor func recordingWithThePanelOpenSaysHowToChangeTheTranslation() async throws {
    let groq = ScriptedGroq { request, attempt in
        attempt == 0 ? answer("Je vous embrasse.") : answer("Je t'embrasse fort !")
    }
    let harness = try Harness(groq: groq)
    let session = harness.session
    session.settings.translateEnabled = true
    try await harness.record("целую")
    try await eventually { session.translation.hasTranslation }

    harness.engine.transcript = "more casual, use tu"
    let controller = TranslationPanelController(session: session, takesFocus: false)
    defer { controller.panel?.orderOut(nil) }
    session.startRecording()
    try await eventually { session.phase == .recording }
    #expect(session.recordingMode == .instruction && session.instructionBusy)
    #expect(controller.handle(.insert) && session.translation.isOpen && harness.pasted.isEmpty)
    harness.capture.emit(seconds: 0.1)
    try await eventually { session.capturedSeconds >= 0.1 }
    session.stopRecording()
    try await eventually { session.translation.state.session?.position == "2/2" }
    let rewrite = try messages(groq.requests[1])
    #expect(rewrite.count == 4 && rewrite[2]["content"] == "Je vous embrasse.")
    #expect(rewrite[3]["content"]?.contains("the user said: \"more casual, use tu\"") == true)
    // The instruction is not a recording of its own.
    #expect(session.runs.count == 1)

    #expect(session.copyTranslation())
    #expect(harness.copied == ["Je t'embrasse fort !"] && harness.pasted.isEmpty)
    #expect(!session.translation.isOpen && session.translation.notice == "Copied")
}

@Test @MainActor func insertThatCannotPasteCopiesAndSaysSo() async throws {
    let harness = try Harness(groq: ScriptedGroq { _, _ in answer("Bisous") })
    let session = harness.session
    session.settings.translateEnabled = true
    session.settings.copyWhenFinished = false
    harness.pasteResult = .targetUnavailable
    try await harness.record("целую")
    try await eventually { session.translation.hasTranslation }
    session.insertTranslation()
    try await eventually { session.translation.notice != nil }
    #expect(harness.pasted == ["Bisous"] && harness.copied == ["Bisous"])
    #expect(session.translation.notice?.contains("Copied") == true)
}

@Test @MainActor func translateNeedsAGroqKeyAndTapsTurnItOnAndOff() async throws {
    let harness = try Harness(groq: ScriptedGroq { _, _ in http(500) })
    let session = harness.session
    harness.keys = [:]
    session.settings.translateEnabled = true
    session.startRecording()
    #expect(session.phase == .idle && harness.capture.starts == 0)
    #expect(session.translation.notice == TranslationFailure.noKey.localizedDescription)

    session.settings.translateEnabled = false
    let shortcut = ModifierRecordingShortcut()
    func shiftOptionCommandTwice(at time: Double) {
        for offset in [0.0, 0.2] {
            shortcut.handle(type: .flagsChanged, flags: .maskShift, time: time + offset, session: session)
            shortcut.handle(type: .flagsChanged, flags: [.maskShift, .maskAlternate, .maskCommand], time: time + offset + 0.02, session: session)
            shortcut.handle(type: .flagsChanged, flags: [], time: time + offset + 0.04, session: session)
        }
    }
    shiftOptionCommandTwice(at: 0)
    #expect(!session.settings.translateEnabled)
    harness.keys = [.groq: "gsk-test"]
    shiftOptionCommandTwice(at: 1)
    #expect(session.settings.translateEnabled && session.translation.notice == "Translate on · FR")
    #expect(try StudioSettings.load(project: harness.project).translateEnabled)
    shiftOptionCommandTwice(at: 2)
    #expect(!session.settings.translateEnabled && session.translation.notice == "Translate off")
    #expect(session.phase == .idle && harness.capture.starts == 0)
}

@Test @MainActor func anotherLanguageTranslatesTheMessageAgainAndIsRemembered() async throws {
    let groq = ScriptedGroq { request, _ in
        let system = (try? messages(request).first?["content"]) ?? ""
        return answer(system.contains("into German") ? "Hallo Mama" : "Coucou maman")
    }
    let harness = try Harness(groq: groq)
    let session = harness.session
    session.settings.translateEnabled = true
    try await harness.record("мам привет")
    try await eventually { session.translation.hasTranslation }
    session.retargetTranslation("de")
    try await eventually { session.translation.state.text == "Hallo Mama" }
    #expect(session.settings.translationTarget == "de" && session.translation.state.session?.versions.count == 1)
    session.translation.dismiss()
    #expect(!session.translation.isOpen)
}

@Suite(.serialized) @MainActor struct TranslationPanelTests {
    @Test func thePanelShowsWithAMessageAndItsKeysActOnIt() async throws {
        _ = NSApplication.shared
        let harness = try Harness(groq: ScriptedGroq { _, _ in answer("Bisous") })
        let session = harness.session
        session.settings.translateEnabled = true
        let controller = TranslationPanelController(session: session, takesFocus: false)
        defer { controller.panel?.orderOut(nil) }
        #expect(controller.panel == nil)
        try await harness.record("целую")
        try await eventually { session.translation.hasTranslation && controller.panel?.isVisible == true }
        #expect(controller.panel?.ignoresMouseEvents == false)
        #expect(controller.handle(.flip) && session.translation.state.showingOriginal)
        #expect(controller.handle(.flip) && !session.translation.state.showingOriginal)
        #expect(controller.handle(.insert))
        try await eventually { harness.pasted == ["Bisous"] && controller.panel?.isVisible == false }
        #expect(!controller.handle(.insert))
    }

    @Test func thePanelSitsAboveTheIndicatorWhileItShows() {
        let screen = NSRect(x: 0, y: 40, width: 1440, height: 860)
        let size = NSSize(width: 480, height: 220)
        #expect(TranslationPanelController.origin(in: screen, size: size, lift: 0) == NSPoint(x: 480, y: 56))
        #expect(TranslationPanelController.origin(in: screen, size: size, lift: 72) == NSPoint(x: 480, y: 122))
        let short = TranslationPanelView.size(text: "Bisous", failure: nil)
        let long = TranslationPanelView.size(text: String(repeating: "Coucou maman, on arrive demain. ", count: 40), failure: "No answer from Groq.")
        #expect(short.width == 480 && long.height > short.height)
        #expect(long.height < 420)
    }
}
