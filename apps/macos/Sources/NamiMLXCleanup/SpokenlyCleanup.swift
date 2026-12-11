import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import NamiCore

/// Spokenly Cleanup 1 by Spokenly (Apache-2.0), a Qwen3-0.6B-Base fine-tune for dictation cleanup,
/// as the 8-bit MLX conversion `cserb/Spokenly-Cleanup-1-MLX-8bit`.
public enum SpokenlyModel {
    public static let title = "Spokenly Cleanup 1"
    public static let repository = "cserb/Spokenly-Cleanup-1-MLX-8bit"
    public static let revision = "0a81afa8a4ba33f4621a8206ec49e7c1b6ef1068"
    public static let languages = ["en", "ru", "fr", "de", "es", "zh", "ja"]

    struct File: Sendable {
        let name: String
        let bytes: Int64
        let sha256: String
    }

    static let files = [
        File(name: "config.json", bytes: 989, sha256: "6e8c19769ae609bb1af6e66f4a33f27a28fcccced2e18ad957a69aad375cbba7"),
        File(name: "generation_config.json", bytes: 138, sha256: "8c970692323e3ea0e9b8b0a4dca79388d31226e41f83c9fd6014804280ebf6e8"),
        File(name: "tokenizer_config.json", bytes: 696, sha256: "5f007d04324afa93876e2a484190e868136c69dfe0e1a29a1063eae583df9d32"),
        File(name: "chat_template.jinja", bytes: 186, sha256: "d00ac771aa8c51ef9627472bf895be6ea546e5110e67e4dded3807a46c818320"),
        File(name: "model.safetensors.index.json", bytes: 49_770, sha256: "9e9d09d5f0eb73a33663314f68b24dd91d33e245ca3af15daed8e69b5adff982"),
        File(name: "LICENSE", bytes: 11_358, sha256: "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"),
        File(name: "NOTICE", bytes: 504, sha256: "e4b812b85722038ee8e9a5ca8cd4cf361fbf4229f4ee0faf67f69a8c2d512828"),
        File(name: "tokenizer.json", bytes: 11_422_650, sha256: "be75606093db2094d7cd20f3c2f385c212750648bd6ea4fb2bf507a6a4c55506"),
        File(name: "model.safetensors", bytes: 633_443_038, sha256: "fcc65b020f51c84e2133945300f8d8b76928f2f67f35f5607661e27c7d5f25be"),
    ]

    public static var downloadBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    public static func folder(root: URL) -> URL {
        root.appendingPathComponent("Spokenly-Cleanup-1-MLX-8bit-\(revision.prefix(8))", isDirectory: true)
    }

    public static func isInstalled(root: URL) -> Bool {
        let folder = folder(root: root)
        guard (try? String(contentsOf: folder.appendingPathComponent("revision.txt"), encoding: .utf8)) == revision else { return false }
        return files.allSatisfy { FileDownload.size(of: folder.appendingPathComponent($0.name)) == $0.bytes }
    }

    /// Downloads each pinned file into a staging folder, checks its size and SHA-256, then moves the folder in place.
    public static func install(root: URL, session: URLSession = .shared,
                               progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        if isInstalled(root: root) { return }
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appendingPathComponent(".spokenly-download", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        let total = Double(downloadBytes)
        var done: Int64 = 0
        for file in files {
            try Task.checkCancellation()
            let destination = staging.appendingPathComponent(file.name)
            if FileDownload.size(of: destination) != file.bytes || (try? FileDownload.sha256(of: destination)) != file.sha256 {
                if (FileDownload.size(of: destination) ?? 0) > file.bytes { try? manager.removeItem(at: destination) }
                let url = URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file.name)")!
                let base = done
                try await FileDownload.fetch(url, to: destination, session: session) { bytes in
                    progress(min(1, Double(base + bytes) / total))
                }
                do { try FileDownload.verify(destination, bytes: file.bytes, sha256: file.sha256) } catch {
                    try? manager.removeItem(at: destination)
                    throw error
                }
            }
            done += file.bytes
            progress(Double(done) / total)
        }
        try revision.write(to: staging.appendingPathComponent("revision.txt"), atomically: true, encoding: .utf8)
        let folder = folder(root: root)
        if manager.fileExists(atPath: folder.path) { try manager.removeItem(at: folder) }
        try manager.moveItem(at: staging, to: folder)
    }

    public static func remove(root: URL) throws {
        let manager = FileManager.default
        for url in [folder(root: root), root.appendingPathComponent(".spokenly-download", isDirectory: true)]
        where manager.fileExists(atPath: url.path) {
            try manager.removeItem(at: url)
        }
    }
}

/// The model card's prompt: `key: value` lines in a fixed order, then `out:`. The answer starts with a space.
public enum SpokenlyPrompt {
    public static func text(_ transcript: String, app: String = "", site: String = "", tone: String = "") -> String {
        var lines: [String] = []
        func add(_ key: String, _ value: String) {
            let value = value.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { lines.append("\(key): \(value)") }
        }
        add("app", app)
        add("site", site)
        add("tone", tone)
        lines.append("text: " + transcript)
        return lines.joined(separator: "\n") + "\nout:"
    }

    public static func text(for request: CleanupRequest) -> String {
        let transcript = request.memory.replacingVocabulary(in: request.rawText, language: request.language)
        return text(transcript, app: request.screenContext?.appName ?? "", site: request.screenContext?.host ?? "")
    }
}

public actor SpokenlyTextProcessor: TextProcessor {
    public static let identifier = "spokenly-cleanup-1-mlx8-\(SpokenlyModel.revision.prefix(7))"
    public nonisolated var identifier: String { Self.identifier }
    public let root: URL
    private let speculative: Bool
    private let blockSize: Int
    private var container: ModelContainer?
    private var loading: Task<ModelContainer, Error>?

    public init(root: URL, speculative: Bool = true, blockSize: Int = 8) {
        self.root = root
        self.speculative = speculative
        self.blockSize = blockSize
    }

    public func prepare() async throws {
        guard SpokenlyModel.isInstalled(root: root) else {
            container = nil
            throw CleanupFailure.unavailable("Download \(SpokenlyModel.title) in Labs first.")
        }
        if container != nil { return }
        if loading == nil {
            let folder = SpokenlyModel.folder(root: root)
            loading = Task { try await LLMModelFactory.shared.loadContainer(configuration: .init(directory: folder)) }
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
        GPU.clearCache()
    }

    public func process(_ request: CleanupRequest) async throws -> String {
        guard request.rawText.utf8.count <= 8_000 else {
            throw CleanupFailure.unavailable("This dictation exceeds Spokenly's cleanup limit. Original text kept.")
        }
        try await prepare()
        guard let container else { throw CleanupFailure.unavailable("\(SpokenlyModel.title) could not load.") }
        let prompt = SpokenlyPrompt.text(for: request)
        let draft = " " + request.memory.replacingVocabulary(in: request.rawText, language: request.language)
        let identifier = self.identifier, speculative = self.speculative, blockSize = self.blockSize
        let maxTokens = min(4_096, max(128, request.rawText.utf8.count * 2 / 3 + 64))
        return try await container.perform { context in
            try Task.checkCancellation()
            let record = ModelPromptRecord(requestID: request.id, provider: identifier,
                messages: [ModelPromptMessage(role: "user", content: prompt)],
                details: "Greedy · \(speculative ? "copies the transcript ahead, \(blockSize) tokens at a time" : "no draft")")
            await request.promptObserver?(record)
            let input = LMInput(tokens: MLXArray(context.tokenizer.encode(text: prompt, addSpecialTokens: false)))
            let parameters = GenerateParameters(maxTokens: maxTokens, temperature: 0)
            let started = ContinuousClock.now
            let result: GenerateResult
            do {
                if speculative {
                    result = try DraftGeneration.generate(input: input, draft: context.tokenizer.encode(text: draft, addSpecialTokens: false),
                        parameters: parameters, context: context, blockSize: blockSize)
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
            let limitReached = result.tokens.count >= maxTokens
            await request.promptObserver?(record.responding(.init(output: result.output,
                error: limitReached ? CleanupFailure.outputLimitReached.localizedDescription : nil,
                seconds: started.secondsElapsed, inputTokens: result.promptTokenCount, outputTokens: result.tokens.count,
                promptSeconds: result.promptTime, generationSeconds: result.generateTime)))
            try Task.checkCancellation()
            guard !limitReached else { throw CleanupFailure.outputLimitReached }
            return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
