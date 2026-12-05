import Foundation
import Testing
import NamiCore
import NamiAudio
@testable import NamiStudio

/// Answers Groq chat requests from a script and records them; never touches the network.
/// Connection warm-ups (the free models listing) are counted apart.
private final class ScriptedGroq: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [URLRequest] = []
    private var warmed = 0
    private let respond: @Sendable (URLRequest, Int) async throws -> (Data, URLResponse)

    init(_ respond: @escaping @Sendable (URLRequest, Int) async throws -> (Data, URLResponse)) { self.respond = respond }

    var requests: [URLRequest] { lock.withLock { log } }
    var warms: Int { lock.withLock { warmed } }
    var models: [String] { requests.compactMap { (try? json($0))?["model"] as? String } }

    var transport: HTTPTransport {
        { [self] request in
            if request.url == GroqCleanupClient.modelsEndpoint {
                #expect(request.httpMethod == "GET" && request.httpBody == nil)
                lock.withLock { warmed += 1 }
                return http(200)
            }
            let attempt = lock.withLock { log.append(request); return log.count - 1 }
            return try await respond(request, attempt)
        }
    }
}

private func http(_ status: Int, _ body: String = "{}") -> (Data, URLResponse) {
    (Data(body.utf8), HTTPURLResponse(url: GroqCleanupClient.endpoint, statusCode: status, httpVersion: nil, headerFields: nil)!)
}

private func answer(_ content: String) -> (Data, URLResponse) {
    let body: [String: Any] = ["choices": [["index": 0, "message": ["role": "assistant", "content": content]]],
                               "usage": ["prompt_tokens": 120, "completion_tokens": 9]]
    return http(200, String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self))
}

private func json(_ request: URLRequest) throws -> [String: Any] {
    let body = try #require(request.httpBody)
    return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
}

private func userMessage(_ request: URLRequest) throws -> String {
    let body = try json(request)
    let messages = try #require(body["messages"] as? [[String: String]])
    return try #require(messages.last?["content"])
}

private let messages = [ModelPromptMessage(role: "system", content: "Edit the transcript."),
                        ModelPromptMessage(role: "user", content: "ship it on monday")]

private func client(_ groq: ScriptedGroq, total: Duration = GroqCleanupClient.totalTimeout,
                    primary: Duration = GroqCleanupClient.primaryTimeout) -> GroqCleanupClient {
    GroqCleanupClient(transport: groq.transport, totalTimeout: total, primaryTimeout: primary)
}

// MARK: - Client

@Test func groqRequestUsesTheFastModelWithoutReasoningAndSendsTheKeyOnlyInTheHeader() throws {
    let request = try GroqCleanupClient().request(model: GroqCleanupClient.primary, messages: messages,
                                                  apiKey: "test-key", maxTokens: 300, timeout: 1.6)
    #expect(request.url?.absoluteString == "https://api.groq.com/openai/v1/chat/completions")
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    let body = try json(request)
    #expect(body["model"] as? String == "qwen/qwen3.8-27b")
    #expect(body["reasoning_effort"] as? String == "none")
    #expect((body["temperature"] as? NSNumber)?.doubleValue == 0)
    #expect(body["stream"] as? Bool == false)
    #expect((body["max_completion_tokens"] as? NSNumber)?.intValue == 300)
    #expect(body["include_reasoning"] == nil)
    #expect(body["messages"] as? [[String: String]] == [["role": "system", "content": "Edit the transcript."],
                                                        ["role": "user", "content": "ship it on monday"]])
    let raw = try #require(request.httpBody)
    #expect(!String(decoding: raw, as: UTF8.self).contains("test-key"))

    let fallback = try json(GroqCleanupClient().request(model: GroqCleanupClient.fallback, messages: messages,
                                                        apiKey: "test-key", maxTokens: 300, timeout: 0.9))
    #expect(fallback["model"] as? String == "openai/gpt-oss-120b")
    #expect(fallback["reasoning_effort"] as? String == "low")
    #expect(fallback["include_reasoning"] as? Bool == false)
    // A reasoning model gets room to think before it answers.
    #expect((fallback["max_completion_tokens"] as? NSNumber)?.intValue == 812)
    #expect(GroqCleanupClient.maxTokens(for: "short") == 256)
    #expect(GroqCleanupClient.maxTokens(for: String(repeating: "a", count: 60_000)) == 4_096)
}

@Test func groqRepliesAreReadAsPlainText() throws {
    let parsed = try GroqCleanupClient.parse(answer(#""Ship it on Monday.""#).0, original: "ship it on monday")
    #expect(parsed.text == "Ship it on Monday." && parsed.inputTokens == 120 && parsed.outputTokens == 9)
    #expect(try GroqCleanupClient.parse(answer("<think>\n</think>\n“Ship it.”").0, original: "ship it").text == "Ship it.")
    // Quotes the user dictated are kept.
    #expect(try GroqCleanupClient.parse(answer(#""Hello," she said."#).0, original: "hello she said").text == #""Hello," she said."#)
    #expect(try GroqCleanupClient.parse(answer(#""yes" and "no""#).0, original: "yes and no").text == #""yes" and "no""#)
    #expect(throws: GroqCleanupClient.Failure.emptyOutput) { try GroqCleanupClient.parse(answer("  \"\" ").0, original: "x") }
    #expect(throws: GroqCleanupClient.Failure.unreadable) { try GroqCleanupClient.parse(Data("<html>".utf8), original: "x") }
}

@Test func failingPrimaryModelFallsBackOnceToGptOss() async throws {
    for status in [404, 429, 500, 503] {
        let groq = ScriptedGroq { _, attempt in attempt == 0 ? http(status) : answer("Ship it on Monday.") }
        let reply = try await client(groq).complete(messages: messages, apiKey: "test-key", original: "ship it on monday")
        #expect(reply.text == "Ship it on Monday." && reply.model == "openai/gpt-oss-120b")
        #expect(reply.failures.count == 1 && reply.failures[0].hasPrefix("qwen/qwen3.8-27b: "))
        #expect(groq.models == ["qwen/qwen3.8-27b", "openai/gpt-oss-120b"])
    }
    let empty = ScriptedGroq { _, attempt in attempt == 0 ? answer(" ") : answer("Done.") }
    #expect(try await client(empty).complete(messages: messages, apiKey: "k", original: "done").model == "openai/gpt-oss-120b")
    let healthy = ScriptedGroq { _, _ in answer("Done.") }
    let reply = try await client(healthy).complete(messages: messages, apiKey: "k", original: "done")
    #expect(reply == .init(text: "Done.", model: "qwen/qwen3.8-27b", inputTokens: 120, outputTokens: 9, failures: []))
    #expect(healthy.requests.count == 1)
}

@Test func rejectedKeysAndMissingConnectionsFailWithoutRetrying() async throws {
    let rejected = ScriptedGroq { _, _ in http(401) }
    await #expect(throws: GroqCleanupClient.Failure.http(401)) {
        try await client(rejected).complete(messages: messages, apiKey: "bad", original: "x")
    }
    #expect(rejected.requests.count == 1)
    let offline = ScriptedGroq { _, _ in throw URLError(.notConnectedToInternet) }
    await #expect(throws: GroqCleanupClient.Failure.offline) {
        try await client(offline).complete(messages: messages, apiKey: "k", original: "x")
    }
    #expect(offline.requests.count == 1)
    let down = ScriptedGroq { _, attempt in http(attempt == 0 ? 500 : 502) }
    await #expect(throws: GroqCleanupClient.Failure.http(502)) {
        try await client(down).complete(messages: messages, apiKey: "k", original: "x")
    }
    #expect(down.requests.count == 2)
    // Errors are safe to show: no key, body or URL.
    #expect(GroqCleanupClient.Failure.http(401).localizedDescription.contains("Original text kept"))
}

@Test func slowGroqGivesUpWithinTheTotalBudget() async throws {
    let groq = ScriptedGroq { _, _ in try await Task.sleep(for: .seconds(30)); return answer("Too late.") }
    let started = ContinuousClock.now
    await #expect(throws: GroqCleanupClient.Failure.timedOut) {
        try await client(groq, total: .milliseconds(800), primary: .milliseconds(200))
            .complete(messages: messages, apiKey: "k", original: "x")
    }
    let elapsed = started.duration(to: .now)
    #expect(elapsed >= .milliseconds(750) && elapsed < .seconds(2))
    // The slow primary still left time to try the fallback.
    #expect(groq.models == ["qwen/qwen3.8-27b", "openai/gpt-oss-120b"])
    // A primary that answers after the fallback deadline would leave too little time.
    let late = ScriptedGroq { _, _ in try await Task.sleep(for: .seconds(30)); return answer("Too late.") }
    await #expect(throws: GroqCleanupClient.Failure.timedOut) {
        try await client(late, total: .milliseconds(500), primary: .milliseconds(300))
            .complete(messages: messages, apiKey: "k", original: "x")
    }
    #expect(late.requests.count == 1)
}

@Test func keyIsReadOnceUntilItChanges() async {
    let reads = Counter()
    let cache = GroqKeyCache(load: { reads.increment(); return "  gsk-test \n" })
    #expect(await cache.key() == "gsk-test")
    #expect(await cache.key() == "gsk-test")
    #expect(reads.value == 1)
    cache.invalidate()
    _ = await cache.key()
    #expect(reads.value == 2)
    let missing = GroqKeyCache(load: { "   " })
    #expect(await missing.key() == nil)
}

private actor PromptLog {
    var records: [ModelPromptRecord] = []
    func add(_ record: ModelPromptRecord) { records.append(record) }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

// MARK: - Cleanup service

@Test @MainActor func groqCleanupKeepsTheRecognizedTextWhenGroqFailsOrIsSlow() async throws {
    let original = "ship it on monday"
    func run(_ groq: ScriptedGroq, key: String? = "test-key", total: Duration = .milliseconds(400)) async throws -> CleanupResult {
        let processor = GroqTextProcessor(apiKey: { key }, client: client(groq, total: total, primary: .milliseconds(150)))
        return try await CleanupService(processors: [.groq: processor])
            .run(CleanupRequest(rawText: original), engine: .groq, timeout: 0.05)
    }

    let cleaned = try await run(ScriptedGroq { _, _ in answer("Ship it on Monday.") })
    #expect(cleaned.outcome == .cleaned && cleaned.text == "Ship it on Monday." && cleaned.provider == "groq-cleanup")

    for groq in [ScriptedGroq { _, _ in http(503) }, ScriptedGroq { _, _ in throw URLError(.notConnectedToInternet) },
                 ScriptedGroq { _, _ in try await Task.sleep(for: .seconds(30)); return answer("Too late.") }] {
        let started = ContinuousClock.now
        let result = try await run(groq)
        #expect(result.text == original && result.outcome == .failed, "\(result.outcome)")
        #expect(started.duration(to: .now) < .seconds(2))
    }

    // The saved prompt log never keeps text read from another app; Groq still gets it.
    let logged = PromptLog()
    var request = CleanupRequest(rawText: original)
    request.screenContext = ScreenContext(appName: "Mail", bundleID: "com.apple.mail", nearbyText: "Your PIN is 4412",
                                          selectedText: "4412", terms: ["PIN"])
    request.promptObserver = { record in await logged.add(record) }
    let seen = ScriptedGroq { _, _ in answer("Ship it on Monday.") }
    _ = try await GroqTextProcessor(apiKey: { "test-key" }, client: client(seen)).process(request)
    let sentRequest = try #require(seen.requests.first)
    #expect(try userMessage(sentRequest).contains("Your PIN is 4412"))
    let saved = await logged.records.flatMap { $0.messages.map(\.content) }.joined(separator: "\n")
    #expect(!saved.contains("4412") && saved.contains("[16 characters, not saved]") && saved.contains("Mail"))
    #expect(await logged.records.last?.response?.output == "Ship it on Monday.")

    let noKey = ScriptedGroq { _, _ in answer("Never sent.") }
    let unavailable = try await run(noKey, key: nil)
    #expect(unavailable.outcome == .unavailable && unavailable.text == original)
    #expect(noKey.requests.isEmpty)
}

@Test func groqPromptCarriesScreenContextVocabularyAndCorrections() throws {
    var memory = CleanupMemory()
    memory.vocabulary = [.init(heard: "post hog", replacement: "PostHog"), .init(heard: "name me", replacement: "Nami", language: "fr")]
    var request = CleanupRequest(rawText: "ask sarah about post hog", language: "en", memory: memory)
    request.vocabulary = ["Nami", "CLAUDE.md"]
    request.screenContext = ScreenContext(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap", windowTitle: "#nami-dev",
                                          nearbyText: "Sarah: did the PostHog export land?", terms: ["Sarah", "PostHog"])
    let prompt = CleanupPrompt.groqMessages(request)
    #expect(prompt.map(\.role) == ["system", "user"])
    let system = prompt[0].content, user = prompt[1].content
    for rule in ["filler", "corrects themselves", "negation", "uncertainty", "feedbit", "never answer", "plain text"] {
        #expect(system.localizedCaseInsensitiveContains(rule), "system prompt lacks \(rule)")
    }
    #expect(user.contains("- App: Slack (chat)"))
    #expect(user.contains(#"- Text near the cursor: "Sarah: did the PostHog export land?""#))
    #expect(user.contains("- Names and terms on screen: Sarah, PostHog"))
    #expect(user.contains("The user's vocabulary (preferred spellings): Nami, CLAUDE.md"))
    #expect(user.contains(#"- "post hog" → "PostHog""#) && !user.contains("name me"))
    // Saved corrections are already applied; the transcript is quoted as data.
    #expect(user.hasSuffix(#"Transcript to edit:"# + "\n" + #""ask sarah about PostHog""#))

    let bare = CleanupPrompt.groqMessages(CleanupRequest(rawText: "hello"))[1].content
    #expect(bare == "Transcript to edit:\n\"hello\"")
}

// MARK: - Session

@MainActor private final class Capture: AudioCapturing {
    var inputDescription = "Synthetic test input"
    var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let pair = AsyncThrowingStream<AudioChunk, Error>.makeStream(bufferingPolicy: .bufferingOldest(128))
        continuation = pair.continuation
        return pair.stream
    }
    func emit(seconds: Double) {
        continuation?.yield(AudioChunk(samples: Array(repeating: 0.1, count: Int(seconds * 16000)), timestamp: 0))
    }
    func stop() { continuation?.finish(); continuation = nil }
}

/// Returns a fixed transcript and records the vocabulary each recording starts with.
@MainActor private final class ScriptedEngine: TranscriptionEngine {
    let capabilities = EngineCapabilities(incrementalProcessing: false, requiresNetwork: false)
    var transcript = "update claude md for post hog"
    var vocabularies: [String] = []
    func prepare() async throws {}
    func start(sessionID: UUID, language: String?, vocabulary: String, onPartial: (@Sendable (String) -> Void)?) async throws {
        vocabularies.append(vocabulary)
    }
    func append(_ chunk: AudioChunk, sessionID: UUID) async throws {}
    func finish(sessionID: UUID) async throws -> String { transcript }
    func cancel(sessionID: UUID) async {}
}

private func temporaryProject() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("nami-groq-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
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

@Test @MainActor func groqCleanupIsTheDefaultWhileAGroqKeyIsSavedUntilTheUserChooses() throws {
    let project = try temporaryProject(); defer { try? FileManager.default.removeItem(at: project) }
    var keys: [DictationProvider: String] = [:]
    let store = DictationAPIKeyStore(load: { keys[$0] }, save: { keys[$0] = $1 })
    let session = StudioSession(project: project, historyDirectory: project.appendingPathComponent("history"),
        pastePreparer: { { _, _ in .targetUnavailable } }, dictationKeyStore: store,
        captureBuilder: { _ in Capture() }, clipboardWriter: { _ in false })
    session.applyCleanupDefault()
    #expect(session.cleanupMode == .off)
    try session.saveDictationKey(" gsk-test ", provider: .groq)
    #expect(session.cleanupMode == .groq && session.settings.cleanupEngine == .groq && !session.settings.cleanupChosen)
    try session.saveDictationKey("", provider: .groq)
    #expect(session.cleanupMode == .off)
    try session.saveDictationKey("gsk-test", provider: .groq)
    #expect(session.cleanupMode == .groq)
    // An explicit choice sticks, whatever happens to the key.
    session.setCleanupMode(.localQwen)
    #expect(session.cleanupMode == .localQwen && session.settings.cleanupEngine == .qwen4 && session.settings.cleanupChosen)
    try session.saveDictationKey("gsk-other", provider: .groq)
    session.applyCleanupDefault()
    #expect(session.cleanupMode == .localQwen)
    session.setCleanupMode(.off)
    session.applyCleanupDefault()
    #expect(session.cleanupMode == .off)
    let persisted = try String(contentsOf: project.appendingPathComponent("nami.json"), encoding: .utf8)
    #expect(!persisted.contains("gsk-"))
    #expect(try StudioSettings.load(project: project).cleanupChosen)

    // Someone who already used Local Qwen cleanup keeps it when a Groq key appears.
    let earlier = try temporaryProject(); defer { try? FileManager.default.removeItem(at: earlier) }
    let local = StudioSession(project: earlier, historyDirectory: earlier.appendingPathComponent("history"),
        pastePreparer: { { _, _ in .targetUnavailable } }, dictationKeyStore: store,
        captureBuilder: { _ in Capture() }, clipboardWriter: { _ in false })
    local.settings.cleanupEnabled = true
    local.settings.cleanupEngine = .qwen
    local.applyCleanupDefault()
    #expect(local.cleanupMode == .localQwen && local.settings.cleanupEngine == .qwen)
    #expect(local.settings.screenContextEnabled)
}

@Test @MainActor func screenContextReachesOnlyGroqCleanupAndTheRecognizedTextSurvivesGroqFailures() async throws {
    let project = try temporaryProject(); defer { try? FileManager.default.removeItem(at: project) }
    let engine = ScriptedEngine(), capture = Capture()
    let groq = ScriptedGroq { _, attempt in attempt == 0 ? answer("Update CLAUDE.md for PostHog.") : http(503) }
    let captures = Counter()
    var pasted: [String] = []
    let screen = ScreenContext(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap", windowTitle: "#nami-dev",
                               nearbyText: "can you check CLAUDE.md before GPT-1234", terms: ["CLAUDE.md", "GPT-1234", "PostHog"])
    let session = StudioSession(project: project, historyDirectory: project.appendingPathComponent("history"),
        permissions: permitted(), pastePreparer: { { text, _ in pasted.append(text); return .sent } },
        screenContextReading: ScreenContextReading(capture: { captures.increment(); return screen }),
        engineBuilder: { _ in engine },
        dictationKeyStore: DictationAPIKeyStore(load: { _ in nil }, save: { _, _ in }),
        cleanupProcessors: [.groq: GroqTextProcessor(apiKey: { "test-key" }, client: client(groq, total: .milliseconds(600),
                                                                                             primary: .milliseconds(300)))],
        captureBuilder: { _ in capture }, clipboardWriter: { _ in true })
    session.settings.vocabulary = "Nami"
    session.settings.language = "en"
    session.setCleanupMode(.groq)

    func dictate() async throws {
        session.startRecording()
        try await eventually { session.phase == .recording }
        capture.emit(seconds: 0.1)
        try await eventually { session.capturedSeconds >= 0.1 }
        session.stopRecording()
        try await eventually { !session.phase.busy }
    }

    try await dictate()
    #expect(captures.value == 1)
    // The connection to Groq opened while the user spoke.
    try await eventually { groq.warms == 1 }
    // Recognition gets the vocabulary as typed, never screen terms.
    #expect(engine.vocabularies == ["Nami"])
    let first = try #require(groq.requests.first)
    let user = try userMessage(first)
    #expect(user.contains("- App: Slack (chat)") && user.contains("can you check CLAUDE.md before GPT-1234"))
    #expect(user.contains("The user's vocabulary (preferred spellings): Nami"))
    #expect(pasted == ["Update CLAUDE.md for PostHog."])
    #expect(session.runs.first?.cleanupResult?.outcome == .cleaned)
    #expect(session.runs.first?.rawTranscript == engine.transcript)

    // Groq down: the recognized text is pasted, once.
    try await dictate()
    #expect(pasted == ["Update CLAUDE.md for PostHog.", engine.transcript])
    #expect(session.runs.first?.cleanupResult?.outcome == .failed)
    #expect(session.runs.first?.transcript == engine.transcript)

    // Screen context off: nothing is read and Groq gets no screen section.
    session.settings.screenContextEnabled = false
    try await dictate()
    #expect(captures.value == 2)
    let last = try #require(groq.requests.last)
    #expect(try userMessage(last).contains("Screen context") == false)

    // Cleanup off: the screen is not read even with screen context on, and the
    // recognized text is pasted as is.
    session.settings.screenContextEnabled = true
    session.setCleanupMode(.off)
    let sent = groq.requests.count
    try await dictate()
    #expect(captures.value == 2 && groq.requests.count == sent)
    #expect(pasted.last == engine.transcript)
    #expect(engine.vocabularies == ["Nami", "Nami", "Nami", "Nami"])
}

@Test func screenIsReadOnlyForGroqCleanup() {
    var settings = StudioSettings()
    settings.screenContextEnabled = true
    for (enabled, engine, reads) in [(true, CleanupEngine.groq, true), (true, .qwen4, false), (true, .qwen, false),
                                     (false, .groq, false)] {
        settings.cleanupEnabled = enabled
        settings.cleanupEngine = engine
        #expect(settings.readsScreenContext == reads, "\(enabled) \(engine)")
    }
    settings.cleanupEnabled = true
    settings.cleanupEngine = .groq
    settings.screenContextEnabled = false
    #expect(!settings.readsScreenContext)
}

@Test func modelsPagePickersUseDistinctPlainNames() {
    let speech = SpeechToText.allCases.map(\.title), cleanup = StudioSession.CleanupMode.allCases.map(\.title)
    #expect(speech == ["Local Parakeet", "Cloud Groq"])
    #expect(cleanup == ["Off", "Groq", "Local Qwen"])
    #expect(Set(speech).isDisjoint(with: cleanup))
    for title in speech + cleanup {
        #expect(!title.localizedCaseInsensitiveContains("on-device") && !title.localizedCaseInsensitiveContains("hybrid"))
    }
    #expect(SpeechToText.localParakeet.engineID == "fast")
    #expect(SpeechToText.cloudGroq.engineID == DictationProvider.groq.engineID)
}
