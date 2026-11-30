import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import NamiCore

public actor QwenTextProcessor: TextProcessor {
    public nonisolated let identifier: String
    private let model: QwenModel
    private let directory: URL
    private let speculativeDecoding: Bool
    private var container: ModelContainer?
    private var loading: Task<ModelContainer, Error>?
    private var promptCache = DraftGeneration.PromptCache()
    /// One per chat purpose, so the command router's long context survives a summary.
    private var chatCaches: [String: DraftGeneration.PromptCache] = [:]

    public init(model: QwenModel = .qwen06, directory: URL? = nil, speculativeDecoding: Bool = true) {
        self.model = model
        self.speculativeDecoding = speculativeDecoding
        self.identifier = model.processorID
        self.directory = directory ?? QwenModelAssets.directory(for: model)
    }

    public func prepare() async throws {
        guard QwenModelAssets.isInstalled(model, at: directory) else {
            container = nil
            throw CleanupFailure.unavailable("Download \(model.engine.title) in Models first.")
        }
        if container != nil { return }
        if loading == nil {
            let folder = directory
            loading = Task {
                try await LLMModelFactory.shared.loadContainer(configuration: .init(directory: folder))
            }
        }
        do {
            container = try await loading!.value
            loading = nil
        } catch { loading = nil; throw error }
        try Task.checkCancellation()
    }

    public func unload() async {
        loading?.cancel()
        if let loading { _ = try? await loading.value }
        loading = nil
        container = nil
        promptCache = DraftGeneration.PromptCache()
        chatCaches = [:]
        GPU.clearCache()
    }

    public func process(_ request: CleanupRequest) async throws -> String {
        guard request.language == "en" || request.language == "auto" else {
            throw CleanupFailure.unavailable("This cleanup experiment currently supports English dictation.")
        }
        guard request.rawText.utf8.count <= 8_000 else {
            throw CleanupFailure.unavailable("This dictation exceeds Qwen's current cleanup limit. Original text kept.")
        }
        try await prepare()
        guard let container else { throw CleanupFailure.unavailable("Qwen could not load.") }
        let identifier = self.identifier
        let speculativeDecoding = self.speculativeDecoding && (model == .qwen17 || model == .qwen4)
        let promptCache = model == .qwen4 ? self.promptCache : nil
        let blockSize = model == .qwen4 ? 32 : 4
        let settings = request.prompts.qwenGeneration.clamped
        return try await container.perform { context in
            try Task.checkCancellation()
            let messages = [
                ModelPromptMessage(role: "system", content: request.prompts[.qwenSystem]),
                ModelPromptMessage(role: "user", content: CleanupPrompt.input(request, highlightEdits: true)),
            ]
            let input = try await context.processor.prepare(input: UserInput(
                messages: messages.map { ["role": $0.role, "content": $0.content] },
                additionalContext: ["enable_thinking": settings.thinking]))
            let record = ModelPromptRecord(requestID: request.id, provider: identifier, messages: messages, details: settings.summary)
            await request.promptObserver?(record)
            try Task.checkCancellation()
            if settings.temperature > 0, let seed = settings.seed { MLXRandom.seed(seed) }
            // Keep iteration inside this operation until MLX really stops. This
            // lets CleanupRunner bound outstanding GPU work even after a timeout;
            // the stream convenience API finishes its consumer before its task joins.
            let parameters = GenerateParameters(maxTokens: settings.maxOutputTokens, temperature: Float(settings.temperature),
                topP: Float(settings.topP), repetitionPenalty: settings.repetitionPenalty.map(Float.init),
                repetitionContextSize: settings.repetitionContextSize)
            let started = ContinuousClock.now
            let result: GenerateResult
            do {
                if speculativeDecoding && !settings.thinking && (promptCache == nil || settings.temperature == 0) {
                    let draft = request.memory.replacingVocabulary(in: request.rawText, language: request.language)
                    result = try DraftGeneration.generate(input: input, draft: context.tokenizer.encode(text: draft),
                        parameters: parameters, context: context, blockSize: blockSize, promptCache: promptCache)
                } else {
                    result = try MLXLMCommon.generate(input: input, parameters: parameters, context: context) { (_: [Int]) in
                        Task.isCancelled ? .stop : .more
                    }
                }
            } catch {
                await request.promptObserver?(record.responding(.init(output: "", error: error.localizedDescription,
                    seconds: started.secondsElapsed)))
                throw error
            }
            let limitReached = result.tokens.count >= settings.maxOutputTokens
            await request.promptObserver?(record.responding(.init(output: result.output,
                error: Task.isCancelled ? "Stopped early: cancelled or past the cleanup deadline."
                    : limitReached ? CleanupFailure.outputLimitReached.localizedDescription : nil,
                seconds: started.secondsElapsed, inputTokens: result.promptTokenCount, outputTokens: result.tokens.count,
                promptSeconds: result.promptTime, generationSeconds: result.generateTime)))
            try Task.checkCancellation()
            guard !limitReached else { throw CleanupFailure.outputLimitReached }
            let output = settings.thinking ? Self.removingReasoning(result.output) : result.output
            return CleanupOutput.removingStringEnvelope(output, original: request.rawText)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Greedy, so the same command and context always route the same way.
    private func generate(_ messages: [ModelPromptMessage], draft: String, maxTokens: Int, cache key: String) async throws -> String {
        try await prepare()
        guard let container else { throw CleanupFailure.unavailable("Qwen could not load.") }
        let cache = chatCaches[key] ?? DraftGeneration.PromptCache()
        chatCaches[key] = cache
        return try await container.perform { context in
            try Task.checkCancellation()
            let input = try await context.processor.prepare(input: UserInput(
                messages: messages.map { ["role": $0.role, "content": $0.content] },
                additionalContext: ["enable_thinking": false]))
            let result = try DraftGeneration.generate(input: input, draft: draft.isEmpty ? [] : context.tokenizer.encode(text: draft),
                parameters: GenerateParameters(maxTokens: maxTokens, temperature: 0), context: context, blockSize: 16, promptCache: cache)
            try Task.checkCancellation()
            return Self.removingReasoning(result.output).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Thinking output starts with a reasoning block. Drop only a complete one;
    /// an unfinished block stays so the format check rejects it.
    static func removingReasoning(_ output: String) -> String {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("<think>"), let end = text.range(of: "</think>") else { return output }
        return String(text[end.upperBound...])
    }
}

extension QwenTextProcessor: ChatModel {
    public func warm(_ messages: [ModelPromptMessage], cache: String) async throws {
        _ = try await generate(messages, draft: "", maxTokens: 1, cache: cache)
    }

    public func reply(to messages: [ModelPromptMessage], copying draft: String, maxTokens: Int, cache: String) async throws -> String {
        try await generate(messages, draft: draft, maxTokens: maxTokens, cache: cache)
    }
}
