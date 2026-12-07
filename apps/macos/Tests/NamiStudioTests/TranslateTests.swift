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
    #expect(TranslationFailure.noKey.localizedDescription == "Translate needs a Groq key. Add it in Models.")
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
    func tap(_ gesture: inout ModifierTapGesture, _ chord: CGEventFlags, at time: Double,
             phase: StudioPhase = .idle) -> ModifierTapGesture.Action? {
        _ = gesture.handle(type: .flagsChanged, flags: .maskShift, time: time, phase: phase)
        _ = gesture.handle(type: .flagsChanged, flags: chord, time: time + 0.02, phase: phase)
        return gesture.handle(type: .flagsChanged, flags: [], time: time + 0.04, phase: phase)
    }
    let all: CGEventFlags = [.maskShift, .maskAlternate, .maskCommand]
    var translate = ModifierTapGesture.translate
    #expect(tap(&translate, all, at: 0) == nil)
    #expect(tap(&translate, all, at: 0.2) == .start)
    var dictation = ModifierTapGesture()
    #expect(tap(&dictation, all, at: 0) == nil && tap(&dictation, all, at: 0.2) == nil)
    var plain = ModifierTapGesture.translate
    #expect(tap(&plain, [.maskAlternate, .maskCommand], at: 0) == nil && tap(&plain, [.maskAlternate, .maskCommand], at: 0.2) == nil)
    // While recording, two taps still toggle Translate, and neither stops the take.
    var recording = ModifierTapGesture.translate
    #expect(tap(&recording, all, at: 0, phase: .recording) == nil)
    #expect(tap(&recording, all, at: 0.2, phase: .recording) == .start)
    var stopping = ModifierTapGesture()
    #expect(tap(&stopping, all, at: 0, phase: .recording) == nil && tap(&stopping, all, at: 0.2, phase: .recording) == nil)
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
    var holdFinish = false
    func prepare() async throws {}
    func start(sessionID: UUID, language: String?, vocabulary: String, onPartial: (@Sendable (String) -> Void)?) async throws {}
    func append(_ chunk: AudioChunk, sessionID: UUID) async throws {}
    func finish(sessionID: UUID) async throws -> String {
        while holdFinish { try await Task.sleep(for: .milliseconds(5)) }
        return transcript
    }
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

    init(groq: ScriptedGroq, cleanup: any TextProcessor = RejectingCleanup()) throws {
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
            cleanupProcessors: [.groq: cleanup, .qwen4: RejectingCleanup()],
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
    #expect(session.recordingMode == .translation && session.listeningLabel == nil)
    #expect(session.indicatorTranslate == IndicatorTranslate(on: true, target: "fr", enabled: true))
    #expect(session.indicatorTranslate?.label == "→ FR")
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

// MARK: - The indicator's Translate switch

private struct MarkingCleanup: TextProcessor {
    var identifier = "marking"
    func prepare() async throws {}
    func process(_ request: CleanupRequest) async throws -> String { "Cleaned: " + request.rawText }
}

extension Harness {
    func startTake() async throws {
        session.startRecording()
        try await eventually { session.phase == .recording }
        capture.emit(seconds: 0.1)
        try await eventually { session.capturedSeconds >= 0.1 }
    }
}

@Test @MainActor func theIndicatorSwitchIsTheAppsOwnTranslateSetting() async throws {
    let harness = try Harness(groq: ScriptedGroq { _, _ in http(500) })
    let session = harness.session
    try await harness.startTake()
    #expect(session.indicatorTranslate == IndicatorTranslate(on: false, target: "fr", enabled: true))

    // A click on the indicator flips the same saved setting the main screen and ⇧⌥⌘ use, without a notice.
    session.toggleTranslate(announce: false)
    #expect(session.settings.translateEnabled && session.recordingMode == .translation)
    #expect(session.indicatorTranslate?.on == true && session.translation.notice == nil)
    #expect(try StudioSettings.load(project: harness.project).translateEnabled)

    // The main screen's button…
    session.settings.translateEnabled = false
    #expect(session.indicatorTranslate?.on == false && session.recordingMode == .dictation)
    // …and ⇧⌥⌘ twice show on the indicator straight away.
    let shortcut = ModifierRecordingShortcut()
    for offset in [0.0, 0.2] {
        shortcut.handle(type: .flagsChanged, flags: .maskShift, time: offset, session: session)
        shortcut.handle(type: .flagsChanged, flags: [.maskShift, .maskAlternate, .maskCommand], time: offset + 0.02, session: session)
        shortcut.handle(type: .flagsChanged, flags: [], time: offset + 0.04, session: session)
    }
    #expect(session.indicatorTranslate?.on == true && session.phase == .recording)

    // Picking a language on the indicator sets the app's target, and turns Translate on when it was off.
    session.translate(into: "de")
    #expect(session.settings.translationTarget == "de" && session.indicatorTranslate?.label == "→ DE")
    session.toggleTranslate(announce: false)
    session.translate(into: "es")
    #expect(session.settings.translateEnabled && session.settings.translationTarget == "es")
    #expect(try StudioSettings.load(project: harness.project).translationTarget == "es")
    session.cancel()
    try await eventually { session.phase == .idle }
    #expect(session.indicatorTranslate == nil)
}

@Test @MainActor func turningTranslateOnMidTakeSendsThatTakeToThePanel() async throws {
    let groq = ScriptedGroq { request, _ in
        let system = (try? messages(request).first?["content"]) ?? ""
        return answer(system.contains("into German") ? "Hallo Mama, wir kommen morgen." : "Coucou maman")
    }
    let harness = try Harness(groq: groq)
    let session = harness.session
    session.settings.cleanupEnabled = false
    try await harness.startTake()
    #expect(session.recordingMode == .dictation)
    session.toggleTranslate(announce: false)
    session.translate(into: "de")
    session.stopRecording()
    try await eventually { session.translation.hasTranslation }
    #expect(session.translation.state.text == "Hallo Mama, wir kommen morgen.")
    #expect(harness.pasted.isEmpty && harness.copied.isEmpty)
    #expect(session.translation.state.session?.target == "de")
}

@Test @MainActor func turningTranslateOffMidTakePastesItAsUsual() async throws {
    let groq = ScriptedGroq { _, _ in
        Issue.record("A take switched back to dictation must not be translated")
        return http(500)
    }
    let harness = try Harness(groq: groq, cleanup: MarkingCleanup())
    let session = harness.session
    session.settings.translateEnabled = true
    try await harness.startTake()
    #expect(session.recordingMode == .translation)
    session.toggleTranslate(announce: false)
    #expect(session.recordingMode == .dictation && session.indicatorTranslate?.on == false)
    session.stopRecording()
    try await eventually { !harness.pasted.isEmpty }
    #expect(harness.pasted == ["Cleaned: мам привет мы завтра приедем"])
    #expect(!session.translation.isOpen && groq.requests.isEmpty)
    #expect(try harness.storedRun().transcript == "Cleaned: мам привет мы завтра приедем")
}

@Test @MainActor func onceATakeStopsTheSwitchWaitsForTheNextOne() async throws {
    let harness = try Harness(groq: ScriptedGroq { _, _ in answer("Coucou maman") })
    let session = harness.session
    session.settings.cleanupEnabled = false
    harness.engine.holdFinish = true
    try await harness.startTake()
    session.stopRecording()
    try await eventually { session.phase == .processing }
    // Thinking: the switch stays in view, unclickable, and shows what this take will do.
    #expect(session.indicatorTranslate == IndicatorTranslate(on: false, target: "fr", enabled: false))
    session.toggleTranslate()
    #expect(session.settings.translateEnabled && session.recordingMode == .dictation)
    #expect(session.indicatorTranslate?.on == false)
    harness.engine.holdFinish = false
    try await eventually { !session.phase.busy }
    #expect(harness.pasted == ["мам привет мы завтра приедем"] && !session.translation.hasTranslation)

    harness.engine.transcript = "целую"
    try await harness.startTake()
    #expect(session.recordingMode == .translation)
    session.stopRecording()
    try await eventually { session.translation.hasTranslation }
    #expect(harness.pasted.count == 1)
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

@Suite(.serialized) @MainActor struct IndicatorTranslateSwitchTests {
    /// The middle of the 文A glyph, from the indicator's own layout: discard, finish, then the switch,
    /// whose glyph stays at its leading end while the label grows the capsule.
    private func translateGlyph(on: Bool) -> NSPoint {
        let view = RecordingIndicatorView.self
        let size = view.recordingControlSize, grow = on ? IndicatorTranslate.labelWidth : 0
        let right = (view.windowSize.width + view.capsuleWidth + grow) / 2 - view.controlsTrailing
        return NSPoint(x: right - 2 * (size + view.controlSpacing) - grow - size / 2, y: view.windowSize.height / 2)
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                           pressure: type == .leftMouseUp ? 0 : 1)!
    }

    private func click(at point: NSPoint, in window: NSWindow) {
        NSApp.sendEvent(mouse(.leftMouseDown, at: point, in: window))
        NSApp.sendEvent(mouse(.leftMouseUp, at: point, in: window))
    }

    @Test func clickingTheSwitchFlipsTranslateWithoutTakingFocus() async throws {
        _ = NSApplication.shared
        let harness = try Harness(groq: ScriptedGroq { _, _ in http(500) })
        let session = harness.session
        session.settings.cleanupEnabled = false
        let indicator = RecordingIndicatorController(session: session)
        defer { indicator.panel?.orderOut(nil) }
        // Stands in for the app being dictated into, with the cursor in a text field.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 120), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 20, y: 40, width: 280, height: 24))
        window.contentView?.addSubview(field)
        window.orderBack(nil)
        window.makeKey()
        defer { window.orderOut(nil) }
        window.makeFirstResponder(field)
        let typing = window.firstResponder
        // Key only when the test process is the active app; activating it would take focus from the Mac's user.
        let key = NSApp.keyWindow
        let active = NSApp.isActive
        let frontmost = NSWorkspace.shared.frontmostApplication

        try await harness.startTake()
        try await eventually { indicator.panel?.isVisible == true && indicator.panel?.ignoresMouseEvents == false }
        let panel = try #require(indicator.panel)
        #expect(panel.styleMask.contains(.nonactivatingPanel) && !panel.canBecomeKey && !panel.canBecomeMain)
        let content = try #require(panel.contentView)
        #expect(content.acceptsFirstMouse(for: mouse(.leftMouseDown, at: .zero, in: panel)))
        func focusStays() {
            #expect(NSApp.keyWindow === key && window.firstResponder === typing && !panel.isKeyWindow)
            #expect(NSApp.isActive == active && NSWorkspace.shared.frontmostApplication == frontmost)
        }

        click(at: translateGlyph(on: false), in: panel)
        try await eventually { session.settings.translateEnabled }
        #expect(session.recordingMode == .translation && session.translation.notice == nil)
        focusStays()

        // A right-click lists the target languages; choosing one sets the app's target.
        try await Task.sleep(for: .milliseconds(500))
        let menu = try #require(content.menu(for: mouse(.rightMouseDown, at: translateGlyph(on: true), in: panel)))
        #expect(menu.items.map(\.title) == ["Translate into", "French", "English", "Russian", "German", "Spanish", "Italian"])
        #expect(menu.items.filter { $0.state == .on }.map(\.title) == ["French"])
        let german = try #require(menu.items.firstIndex { $0.title == "German" })
        menu.performActionForItem(at: german)
        try await eventually { session.settings.translationTarget == "de" }
        #expect(session.settings.translateEnabled)
        focusStays()

        // Off again before stopping: this take is pasted like any dictation.
        click(at: translateGlyph(on: true), in: panel)
        try await eventually { !session.settings.translateEnabled }
        focusStays()
        session.stopRecording()
        try await eventually { !harness.pasted.isEmpty }
        #expect(harness.pasted == ["мам привет мы завтра приедем"] && !session.translation.hasTranslation)
        focusStays()
    }
}
