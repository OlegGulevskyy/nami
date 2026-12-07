import Foundation
import NamiCore
import os

/// Groq cleanup: after speech to text, Groq's fast chat model polishes the text
/// with the screen context. Every failure keeps the on-device transcript, so cleanup can
/// never drop a dictation or hold it longer than `totalTimeout`.
struct GroqCleanupClient: Sendable {
    struct Model: Sendable, Equatable {
        let id: String
        let reasoningEffort: String
    }

    /// Benchmarked at about 0.2 s per cleanup. A preview model, so it can disappear.
    static let primary = Model(id: "qwen/qwen3.8-27b", reasoningEffort: "none")
    /// Production model used once when the primary fails.
    static let fallback = Model(id: "openai/gpt-oss-120b", reasoningEffort: "low")
    static let endpoint = URL(string: "https://api.groq.com/openai/v1/chat/completions")!
    static let modelsEndpoint = URL(string: "https://api.groq.com/openai/v1/models")!
    /// The whole cleanup, including the fallback, finishes within this time.
    static let totalTimeout: Duration = .milliseconds(2_500)
    /// A slow primary still leaves the fallback time to answer.
    static let primaryTimeout: Duration = .milliseconds(1_600)
    /// Don't start the fallback with less time than this left.
    static let minimumFallbackTime: Duration = .milliseconds(400)

    var transport: HTTPTransport = { try await GroqCleanupNetwork.session.data(for: $0) }
    var models: [Model] = [primary, fallback]
    var totalTimeout = Self.totalTimeout
    var primaryTimeout = Self.primaryTimeout
    /// 0 for cleanup, which must not invent; translation rewrites use a little more.
    var temperature = 0.0

    struct Reply: Sendable, Equatable {
        let text: String
        let model: String
        let inputTokens: Int?
        let outputTokens: Int?
        /// Models tried before the one that answered, with why each failed.
        let failures: [String]
    }

    /// Descriptions are safe to show and record: never response bodies, URLs or keys.
    enum Failure: Error, LocalizedError, Equatable {
        case http(Int), timedOut, offline, network, unreadable, emptyOutput

        var errorDescription: String? {
            switch self {
            case .http(401), .http(403): "Groq rejected the API key. Check it in Settings → Models. Original text kept."
            case .http(429): "Groq's rate limit was reached. Original text kept."
            case .http(let code): "Groq returned HTTP \(code). Original text kept."
            case .timedOut: "Groq didn't answer in time. Original text kept."
            case .offline: "No internet connection for Groq cleanup. Original text kept."
            case .network: "Could not reach Groq. Original text kept."
            case .unreadable: "Groq returned an unreadable response. Original text kept."
            case .emptyOutput: "Groq returned no text. Original text kept."
            }
        }
    }

    /// Model-side failures move on to the fallback model; a rejected key or a missing
    /// connection would fail the same way again, so those end cleanup immediately.
    static func shouldTryFallback(after error: Error) -> Bool {
        switch error as? Failure {
        case .http(let code): return [400, 404, 408, 409, 422, 429].contains(code) || code >= 500
        case .timedOut, .unreadable, .emptyOutput: return true
        case .offline, .network, nil: return false
        }
    }

    func request(model: Model, messages: [ModelPromptMessage], apiKey: String, maxTokens: Int, timeout: TimeInterval) throws -> URLRequest {
        var body: [String: Any] = [
            "model": model.id,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
            "temperature": temperature,
            "reasoning_effort": model.reasoningEffort,
            // Reasoning models spend completion tokens thinking before they answer.
            "max_completion_tokens": maxTokens + (model.reasoningEffort == "none" ? 0 : 512),
            "stream": false,
        ]
        if model.id.hasPrefix("openai/gpt-oss") { body["include_reasoning"] = false }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = max(0.1, timeout)
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// Room for the edited transcript: about one token per three bytes, doubled.
    static func maxTokens(for text: String) -> Int { min(4_096, max(256, text.utf8.count * 2 / 3 + 64)) }

    func complete(messages: [ModelPromptMessage], apiKey: String, original: String) async throws -> Reply {
        let started = ContinuousClock.now
        let deadline = started.advanced(by: totalTimeout)
        var failures: [String] = []
        var lastError: Error = Failure.timedOut
        for (index, model) in models.enumerated() {
            let remaining = ContinuousClock.now.duration(to: deadline)
            if index > 0 {
                guard Self.shouldTryFallback(after: lastError), remaining >= Self.minimumFallbackTime else { break }
            }
            let attemptDeadline = index == 0 && models.count > 1 ? min(deadline, started.advanced(by: primaryTimeout)) : deadline
            do {
                let request = try request(model: model, messages: messages, apiKey: apiKey,
                                          maxTokens: Self.maxTokens(for: original),
                                          timeout: Self.seconds(ContinuousClock.now.duration(to: attemptDeadline)))
                let (data, response) = try await Self.within(attemptDeadline) { [transport] in try await transport(request) }
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse else { throw Failure.unreadable }
                guard http.statusCode == 200 else { throw Failure.http(http.statusCode) }
                let parsed = try Self.parse(data, original: original)
                return Reply(text: parsed.text, model: model.id, inputTokens: parsed.inputTokens,
                             outputTokens: parsed.outputTokens, failures: failures)
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled, Task.isCancelled { throw CancellationError() }
                lastError = Self.classify(error)
                failures.append("\(model.id): \(lastError.localizedDescription)")
            }
        }
        throw lastError
    }

    /// Opens the TLS connection while the user speaks, so the cleanup request after Stop
    /// reuses it. Listing models is free; failures are ignored.
    func warm(apiKey: String) async {
        var request = URLRequest(url: Self.modelsEndpoint)
        request.timeoutInterval = 5
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        _ = try? await transport(request)
    }

    static func parse(_ data: Data, original: String) throws -> (text: String, inputTokens: Int?, outputTokens: Int?) {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
            }
            struct Usage: Decodable { let prompt_tokens: Int?; let completion_tokens: Int? }
            let choices: [Choice]
            let usage: Usage?
        }
        guard let completion = try? JSONDecoder().decode(Completion.self, from: data) else { throw Failure.unreadable }
        let text = CleanupOutput.plainText(completion.choices.first?.message.content ?? "", original: original)
        guard !text.isEmpty else { throw Failure.emptyOutput }
        return (text, completion.usage?.prompt_tokens, completion.usage?.completion_tokens)
    }

    private static func classify(_ error: Error) -> Error {
        if error is Failure { return error }
        guard let url = error as? URLError else { return Failure.network }
        switch url.code {
        case .timedOut: return Failure.timedOut
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: return Failure.offline
        default: return Failure.network
        }
    }

    /// URLRequest timeouts measure idle time, not the whole request, so the deadline is a race.
    static func within<T: Sendable>(_ deadline: ContinuousClock.Instant,
                                    _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(until: deadline, clock: .continuous)
                throw Failure.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw Failure.timedOut }
            return first
        }
    }

    static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

/// One long-lived session keeps Groq's TLS connection open between dictations. Ephemeral:
/// nothing is cached on disk, and redirects never forward the key to another host.
enum GroqCleanupNetwork {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 15
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: DictationNetwork.shared, delegateQueue: nil)
    }()
}

/// The key loads from Keychain once and stays in memory until it is changed.
final class GroqKeyCache: Sendable {
    private let state = OSAllocatedUnfairLock<String??>(initialState: nil)
    private let load: @Sendable () async -> String?

    init(load: @escaping @Sendable () async -> String?) { self.load = load }

    func key() async -> String? {
        if let cached = state.withLock({ $0 }) { return cached }
        let key = await load()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = key?.isEmpty == false ? key : nil
        state.withLock { $0 = .some(value) }
        return value
    }

    func invalidate() { state.withLock { $0 = nil } }
}

struct GroqTextProcessor: TextProcessor {
    static let identifier = "groq-cleanup"
    var identifier: String { Self.identifier }
    let apiKey: @Sendable () async -> String?
    var client = GroqCleanupClient()
    private let lastWarm = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)

    init(apiKey: @escaping @Sendable () async -> String?, client: GroqCleanupClient = GroqCleanupClient()) {
        self.apiKey = apiKey
        self.client = client
    }

    static let missingKey = "Add your Groq API key in Settings → Models to use Groq cleanup. Original text kept."

    func prepare() async throws {
        guard await apiKey() != nil else { throw CleanupFailure.unavailable(Self.missingKey) }
    }

    /// At most every 20 seconds: an open connection stays usable for a while.
    func warm() async {
        let now = ContinuousClock.now
        let due = lastWarm.withLock { last -> Bool in
            guard last.map({ $0.duration(to: now) > .seconds(20) }) ?? true else { return false }
            last = now
            return true
        }
        guard due, let key = await apiKey() else { return }
        await client.warm(apiKey: key)
    }

    func process(_ request: CleanupRequest) async throws -> String {
        guard let key = await apiKey() else { throw CleanupFailure.unavailable(Self.missingKey) }
        guard request.rawText.utf8.count <= 16_000 else {
            throw CleanupFailure.unavailable("This dictation is too long for Groq cleanup. Original text kept.")
        }
        let messages = CleanupPrompt.groqMessages(request)
        // The prompt log is saved to disk; it keeps the app, title and terms but not text read from the app.
        var logged = request
        logged.screenContext = request.screenContext?.redactingText
        let record = ModelPromptRecord(requestID: request.id, provider: identifier,
            messages: logged.screenContext == request.screenContext ? messages : CleanupPrompt.groqMessages(logged),
            details: "Groq · \(client.models.map(\.id).joined(separator: ", then ")) · temperature 0 · within \(GroqCleanupClient.seconds(client.totalTimeout)) s")
        await request.promptObserver?(record)
        let started = ContinuousClock.now
        do {
            let reply = try await client.complete(messages: messages, apiKey: key, original: request.rawText)
            var details = "Answered by \(reply.model)"
            if !reply.failures.isEmpty { details += " after " + reply.failures.joined(separator: "; ") }
            await request.promptObserver?(record.responding(.init(output: reply.text, seconds: started.secondsElapsed,
                inputTokens: reply.inputTokens, outputTokens: reply.outputTokens, details: details)))
            try Task.checkCancellation()
            return reply.text
        } catch {
            await request.promptObserver?(record.responding(.init(output: "", error: error.localizedDescription,
                                                                  seconds: started.secondsElapsed)))
            throw error
        }
    }
}
