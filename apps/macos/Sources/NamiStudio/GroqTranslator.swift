import Foundation
import NamiCore
import os

/// GPT-OSS 120B was the most accurate of Groq's models on family messages in Nami for iOS: it
/// keeps who misses whom, names and tu/vous right. Qwen only answers when GPT-OSS can't.
struct GroqTranslator: Sendable {
    static let primary = GroqCleanupClient.Model(id: "openai/gpt-oss-120b", reasoningEffort: "low")
    static let fallback = GroqCleanupClient.Model(id: "qwen/qwen3.8-27b", reasoningEffort: "none")
    static let totalTimeout: Duration = .seconds(10)
    static let primaryTimeout: Duration = .seconds(6)
    private static let log = Logger(subsystem: "local.nami.studio", category: "Translate")

    var transport: HTTPTransport = { try await GroqCleanupNetwork.session.data(for: $0) }

    struct Result: Sendable, Equatable {
        let text: String
        let model: String
        let seconds: Double
    }

    func translate(_ session: TranslationSession, _ request: TranslationRequest, apiKey: String) async throws -> Result {
        guard session.original.utf8.count <= 16_000 else { throw TranslationFailure.tooLong }
        var client = GroqCleanupClient(transport: transport)
        client.models = [Self.primary, Self.fallback]
        client.totalTimeout = Self.totalTimeout
        client.primaryTimeout = Self.primaryTimeout
        client.temperature = request.temperature
        let started = ContinuousClock.now
        do {
            let reply = try await client.complete(messages: session.messages(for: request), apiKey: apiKey,
                                                  original: session.original + " " + (session.current?.text ?? ""))
            let result = Result(text: reply.text, model: reply.model, seconds: started.secondsElapsed)
            Self.log.info("Translated (\(request.kind, privacy: .public)) into \(session.target, privacy: .public) by \(result.model, privacy: .public) in \(result.seconds, format: .fixed(precision: 2)) s")
            return result
        } catch let failure as GroqCleanupClient.Failure {
            Self.log.error("Translation (\(request.kind, privacy: .public)) failed: \(failure.localizedDescription, privacy: .public)")
            throw TranslationFailure.groq(failure)
        }
    }

    func warm(apiKey: String) async {
        await GroqCleanupClient(transport: transport).warm(apiKey: apiKey)
    }
}

enum TranslationFailure: Error, LocalizedError, Equatable {
    case noKey, tooLong, groq(GroqCleanupClient.Failure)

    var errorDescription: String? {
        switch self {
        case .noKey: "Translate needs a Groq key. Add it in Settings → Models."
        case .tooLong: "Too long to translate."
        case .groq(.offline), .groq(.network), .groq(.timedOut): "No answer from Groq. Check your connection and retry."
        case .groq(.http(401)), .groq(.http(403)): "Groq rejected the key. Check it in Settings → Models."
        case .groq(.http(429)): "Groq is busy. Try again in a minute."
        case .groq: "Couldn't translate. Try again."
        }
    }
}
