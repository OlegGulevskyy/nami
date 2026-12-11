import Foundation
import NamiCore
import NaturalLanguage

public enum HexCleanupTaggerModel {
    public static let title = "Hex CleanupTagger v3.1"
    public static let downloadBytes = CleanupV3ModelStore.taggerV3MacOS.bytes
    public static let sha256 = CleanupV3ModelStore.taggerV3MacOS.sha256

    public static func modelsDirectory(root: URL) -> URL { root.appendingPathComponent("HexCleanupTagger", isDirectory: true) }
    public static func folder(root: URL) -> URL { CleanupV3ModelStore.defaultDirectory(in: modelsDirectory(root: root)) }
    public static func isInstalled(root: URL) -> Bool { CleanupV3ModelStore.isInstalled(in: folder(root: root)) }

    /// Downloads the pinned release archive, checks its size and SHA-256, unpacks it and compiles the model.
    public static func install(root: URL, session: URLSession = .shared,
                               progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let artifact = CleanupV3ModelStore.taggerV3MacOS
        let folder = try await CleanupV3ModelStore.installFolder(artifact: artifact, modelsDir: modelsDirectory(root: root)) { partial in
            try await FileDownload.fetch(artifact.downloadURL, to: partial, session: session) { bytes in
                progress(min(1, Double(bytes) / Double(artifact.bytes)))
            }
        }
        _ = try CleanupV3ModelStore.resolveCompiledModelURL(in: folder)
    }

    public static func remove(root: URL) throws {
        let directory = modelsDirectory(root: root)
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }
}

public enum EnglishText {
    /// Hex is trained on English only. Mixed English and Russian or French dictation is left alone.
    public static func isEnglish(_ text: String, language: String) -> Bool {
        guard language.isEmpty || language == "auto" || language == "en" else { return false }
        let latin = text.unicodeScalars.filter(\.properties.isAlphabetic).allSatisfy { $0.value < 0x0250 }
        guard latin, text.split(whereSeparator: \.isWhitespace).count >= 2 else { return false }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard (recognizer.languageHypotheses(withMaximum: 3)[.english] ?? 0) >= 0.8 else { return false }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var mixed = false
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = String(text[range])
            guard sentence.split(whereSeparator: \.isWhitespace).count >= 4 else { return true }
            recognizer.reset()
            recognizer.processString(sentence)
            mixed = recognizer.dominantLanguage != .english
            return !mixed
        }
        return !mixed
    }
}

/// Hex's filler, restart and self-correction tagger. It only deletes words, adjusts punctuation and capitals,
/// and writes numbers, and its safety rules keep protected terms, digits, negations and whole lines.
public final class HexCleanupTaggerProcessor: TextProcessor, @unchecked Sendable {
    public static let identifier = "hex-cleanup-tagger-3"
    public var identifier: String { Self.identifier }
    public let root: URL
    private let engine: CleanupV3Engine
    private let budget: Duration

    public init(root: URL, budget: Duration = .milliseconds(1_000)) {
        self.root = root
        self.budget = budget
        engine = CleanupV3Engine(directory: HexCleanupTaggerModel.folder(root: root))
    }

    init(scorer: @escaping CleanupV3Engine.LineScorer) {
        root = URL(fileURLWithPath: "/nonexistent")
        budget = .seconds(5)
        engine = CleanupV3Engine(scorer: scorer)
    }

    public var isInstalled: Bool { engine.isInstalled }

    public func prepare() async throws {
        guard engine.isInstalled else {
            throw CleanupFailure.unavailable("Download \(HexCleanupTaggerModel.title) in Labs first.")
        }
        let engine = engine
        try await Task.detached(priority: .userInitiated) { try engine.load() }.value
    }

    public func unload() async { engine.unload() }

    public func process(_ request: CleanupRequest) async throws -> String {
        guard EnglishText.isEnglish(request.rawText, language: request.language) else { return request.rawText }
        let terms = request.vocabulary + request.memory.vocabulary.map(\.replacement).filter { !$0.isEmpty }
        let asr: CleanupV3Asr = request.speechEngine == "fast" ? .parakeet : .qwen3
        let deadline = ContinuousClock.now.advanced(by: budget)
        let engine = engine, text = request.rawText
        let output = try await Task.detached(priority: .userInitiated) {
            try engine.clean(text, asr: asr, protectedTerms: terms, deadline: deadline)
        }.value
        try Task.checkCancellation()
        return output
    }
}
