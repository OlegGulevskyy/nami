import Foundation
import NamiCore
import FluidAudio

struct FastDecodedAudio: Sendable {
    struct Word: Sendable { let text: String; let confidence: Float }
    let text: String
    let words: [Word]
    let confidence: Float
    /// Kept for CTC vocabulary rescoring of the same audio.
    var tokenTimings: [TokenTiming]? = nil
}

/// Rescores a transcript against CTC keyword evidence for the bias terms; nil keeps the text.
typealias VocabularyRescore = @Sendable (_ text: String, _ timings: [TokenTiming], _ audio: [Float],
                                         _ terms: [VocabularyBiasTerm]) async -> String?

/// Full-context fast recognition. The final transcript is rescored with FluidAudio's CTC
/// keyword spotter for the session's bias terms (vocabulary, saved corrections and words
/// on screen), so jargon is spelled right without a second recognizer. An optional
/// verifier (Whisper) can re-check uncertain acronyms; the app runs without one because it
/// adds seconds and reverted valid CTC fixes. No audio or partial text is committed
/// before the complete utterance has been recognized.
@MainActor public final class FastTranscriptionEngine: TranscriptionEngine {
    public let capabilities = EngineCapabilities(incrementalProcessing: true, requiresNetwork: false)
    public static var modelDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Nami/Models/parakeet-ultra")
    }
    private let preparePrimary: @Sendable () async throws -> Void
    private let decodePrimary: @Sendable ([Float], String?) async throws -> FastDecodedAudio
    private let rescore: VocabularyRescore?
    private let warmRescore: (@Sendable ([VocabularyBiasTerm]) async -> Void)?
    private let verifier: (any TranscriptionEngine)?
    /// Whisper re-checks uncertain words only when a verifier is passed; the app passes none.
    var verifiesWithWhisper: Bool { verifier != nil }
    private var prepared = false
    private var buffer = AudioSessionBuffer()
    private var language: String?
    private var vocabulary = ""
    /// nil until the session sets them; the vocabulary's terms are used then.
    private var biasTerms: [VocabularyBiasTerm]?
    private var observer: ModelPromptObserver?
    private var inference: Task<String, Error>?
    private var activeID: UUID?
    private var live = false
    private var liveAudio: [Float] = []
    private var partial: (@Sendable (String) -> Void)?
    private var partialWorker: Task<Void, Never>?
    private var latest: (count: Int, result: FastDecodedAudio)?
    private var partialFailed = false
    // A coalesced full-context preview every 300 ms; no unbounded decode queue.
    private let previewSamples = 4_800

    /// - Parameter vocabularyBoost: rescore with FluidAudio's CTC model when it is installed.
    public convenience init(modelFolder: String = FastTranscriptionEngine.modelDirectory.path, verifier: (any TranscriptionEngine)? = nil,
                            vocabularyBoost: Bool = true) {
        let runtime = ParakeetRuntime(folder: URL(fileURLWithPath: modelFolder), boostFolder: vocabularyBoost ? Self.boostDirectory : nil)
        var rescore: VocabularyRescore?
        var warm: (@Sendable ([VocabularyBiasTerm]) async -> Void)?
        if vocabularyBoost {
            rescore = { text, timings, audio, terms in
                await runtime.rescore(text: text, timings: timings, audio: audio, terms: terms)
            }
            warm = { terms in await runtime.warmBoost(terms) }
        }
        self.init(verifier: verifier, prepare: { try await runtime.prepare() }, decode: { audio, language in
            try await runtime.decode(audio, language: language)
        }, rescore: rescore, warmRescore: warm)
    }

    init(verifier: (any TranscriptionEngine)? = nil, prepare: @escaping @Sendable () async throws -> Void,
         decode: @escaping @Sendable ([Float], String?) async throws -> FastDecodedAudio,
         rescore: VocabularyRescore? = nil, warmRescore: (@Sendable ([VocabularyBiasTerm]) async -> Void)? = nil) {
        self.verifier = verifier; self.preparePrimary = prepare; self.decodePrimary = decode
        self.rescore = rescore; self.warmRescore = warmRescore
    }

    public static var installed: Bool { AsrModels.modelsExist(at: modelDirectory, version: .ultra) }
    /// FluidAudio's own cache, which its CTC tokenizer reads from.
    public static var boostDirectory: URL { CtcModels.defaultCacheDirectory(for: .ctc110m) }
    /// The CTC keyword spotter (about 100 MB) that spells vocabulary and on-screen terms.
    public static var vocabularyBoostInstalled: Bool {
        CtcModels.modelsExist(at: boostDirectory)
            && FileManager.default.fileExists(atPath: boostDirectory.appendingPathComponent("tokenizer.json").path)
    }
    /// The explicit Download action: Parakeet and the CTC vocabulary booster.
    public static func download() async throws {
        _ = try await AsrModels.download(to: modelDirectory, version: .ultra)
        try await downloadVocabularyBoost()
    }
    public static func downloadVocabularyBoost() async throws {
        guard !vocabularyBoostInstalled else { return }
        _ = try await CtcModels.download(to: boostDirectory, variant: .ctc110m)
    }

    public func setPromptObserver(_ observer: ModelPromptObserver?) async {
        self.observer = observer
        await verifier?.setPromptObserver(observer)
    }

    public func prepare() async throws {
        guard !prepared else { return }
        try await preparePrimary()
        try await verifier?.prepare()
        try Task.checkCancellation()
        prepared = true
    }

    public func start(sessionID: UUID, language: String?, vocabulary: String, onPartial: (@Sendable (String) -> Void)?) async throws {
        guard prepared else { throw EngineError.notPrepared }
        guard inference == nil else { throw EngineError.invalidState }
        if verifier == nil, let language, !RecognitionReview.supportedLanguages.contains(language) {
            throw EngineError.transcriptionFailed("Parakeet does not support the selected language. Choose Groq in Settings → Models or change the transcription language.")
        }
        try buffer.start(sessionID)
        activeID = sessionID
        live = false; liveAudio = []; latest = nil; partialFailed = false
        self.language = language; self.vocabulary = vocabulary; biasTerms = nil
    }

    public func setBiasTerms(_ terms: [VocabularyBiasTerm], sessionID: UUID) async {
        guard activeID == sessionID else { return }
        biasTerms = terms
        // Build the boosting session while the user is still speaking, so Stop doesn't wait for it.
        if let warmRescore, !terms.isEmpty { Task { await warmRescore(terms) } }
    }

    public func startLive(sessionID: UUID, language: String?, vocabulary: String, onPartial: (@Sendable (String) -> Void)?) async throws {
        try await start(sessionID: sessionID, language: language, vocabulary: vocabulary, onPartial: onPartial)
        live = onPartial != nil && (language.map(RecognitionReview.supportedLanguages.contains) ?? true)
        partial = onPartial
    }

    public func append(_ chunk: AudioChunk, sessionID: UUID) async throws {
        try buffer.append(chunk, sessionID: sessionID)
        guard live else { return }
        liveAudio += chunk.samples
        guard partialWorker == nil, !partialFailed, liveAudio.count - (latest?.count ?? 0) >= self.previewSamples else { return }
        partialWorker = Task { [weak self] in
            guard let self else { return }
            defer { self.partialWorker = nil }
            while self.live, self.liveAudio.count - (self.latest?.count ?? 0) >= self.previewSamples {
                let audio = self.liveAudio
                do {
                    let result = try await self.decodePrimary(audio, self.language)
                    try Task.checkCancellation()
                    self.latest = (audio.count, result)
                    if self.verifier == nil || RecognitionReview.reason(for: result, vocabulary: self.vocabulary) == nil {
                        self.partial?(RecognitionReview.canonicalCase(result.text, vocabulary: self.vocabulary))
                    }
                } catch { self.partialFailed = true; return }
            }
        }
    }

    public func finish(sessionID: UUID) async throws -> String {
        guard prepared else { throw EngineError.notPrepared }
        let audio = try buffer.beginFinish(sessionID)
        live = false
        // Core ML work already in flight must finish before another decode can
        // run. Keep its preview usable for overlapping cleanup while the final
        // full-audio decode verifies it, instead of throwing that work away.
        let partialWorker = self.partialWorker
        let terms = biasTerms ?? VocabularyBias.terms(vocabulary: vocabulary)
        let work = Task { [decodePrimary, rescore, language, vocabulary, verifier, observer] in
            await partialWorker?.value
            try Task.checkCancellation()
            let text: String
            if let verifier, let language, !RecognitionReview.supportedLanguages.contains(language) {
                try await verifier.start(sessionID: sessionID, language: language, vocabulary: vocabulary, onPartial: nil)
                try await verifier.append(AudioChunk(samples: audio, timestamp: 0), sessionID: sessionID)
                text = try await verifier.finish(sessionID: sessionID)
            } else {
                let boosting = rescore != nil && !terms.isEmpty
                let record = ModelPromptRecord(requestID: sessionID, provider: "Parakeet Ultra",
                    messages: [.init(role: "vocabulary", content: vocabulary)],
                    details: (verifier == nil ? "Complete utterance · on-device" : "Complete utterance · on-device · uncertain vocabulary and acronyms checked with Whisper")
                        + (boosting ? " · CTC vocabulary boost for \(terms.count) terms" : ""))
                await observer?(record)
                let start = ContinuousClock.now
                var result: FastDecodedAudio
                do {
                    if let latest = self.latest, latest.count == audio.count { result = latest.result }
                    else { result = try await decodePrimary(audio, language) }
                }
                catch {
                    await observer?(record.responding(.init(output: "", error: error.localizedDescription, seconds: start.secondsElapsed)))
                    throw error
                }
                try Task.checkCancellation()
                var boostDetail = ""
                if let rescore, boosting, let timings = result.tokenTimings, !timings.isEmpty {
                    let boostStart = ContinuousClock.now
                    if let boosted = await rescore(result.text, timings, audio, terms), boosted != result.text {
                        boostDetail = String(format: " · vocabulary boost changed the text in %.0f ms", boostStart.secondsElapsed * 1_000)
                        result = FastDecodedAudio(text: boosted, words: result.words, confidence: result.confidence, tokenTimings: timings)
                    } else {
                        boostDetail = String(format: " · vocabulary boost checked in %.0f ms", boostStart.secondsElapsed * 1_000)
                    }
                    try Task.checkCancellation()
                }
                let review = RecognitionReview.reason(for: result, vocabulary: vocabulary)
                await observer?(record.responding(.init(output: result.text, seconds: start.secondsElapsed,
                    details: (verifier == nil ? "Full utterance recognized" : (review.map { "Whisper verification: " + $0 } ?? "Full utterance recognized")) + boostDetail)))
                if review != nil, let verifier {
                    try await verifier.start(sessionID: sessionID, language: language, vocabulary: vocabulary, onPartial: nil)
                    try await verifier.append(AudioChunk(samples: audio, timestamp: 0), sessionID: sessionID)
                    text = try await verifier.finish(sessionID: sessionID)
                } else { text = RecognitionReview.canonicalCase(result.text, vocabulary: vocabulary) }
            }
            try Task.checkCancellation()
            return text
        }
        inference = work
        defer { inference = nil; activeID = nil; liveAudio = []; latest = nil; partial = nil; biasTerms = nil }
        do {
            let text = try await withTaskCancellationHandler { try await work.value } onCancel: {
                partialWorker?.cancel(); work.cancel()
            }
            try Task.checkCancellation()
            try buffer.complete(sessionID)
            return text
        } catch {
            buffer.cancel(sessionID)
            await verifier?.cancel(sessionID: sessionID)
            if error is CancellationError { throw EngineError.cancelled }
            throw error
        }
    }

    public func cancel(sessionID: UUID) async {
        guard activeID == sessionID else { return }
        buffer.cancel(sessionID)
        live = false
        partialWorker?.cancel()
        inference?.cancel()
        await partialWorker?.value
        liveAudio = []; latest = nil; partial = nil
        await verifier?.cancel(sessionID: sessionID)
        _ = await inference?.result
    }
}

private actor ParakeetRuntime {
    let folder: URL
    /// Where the CTC keyword spotter lives; nil disables vocabulary boosting.
    let boostFolder: URL?
    private var manager: AsrManager?
    private var ctcModels: CtcModels?
    /// Boosting sessions by term list. Building one tokenizes the terms, so it starts
    /// as soon as the terms are known and finish reuses the result.
    private var boosts: [String: Task<VocabularyBoostingSession?, Never>] = [:]
    private var boostOrder: [String] = []
    /// Proven on real dictation: catches mishearings of listed terms without rewriting other words.
    static let minimumSimilarity: Float = 0.8

    init(folder: URL, boostFolder: URL?) { self.folder = folder; self.boostFolder = boostFolder }

    func prepare() async throws {
        if manager == nil {
            // loadLocal never downloads, even for absent/corrupt components.
            let models = try AsrModels.loadLocal(from: folder, version: .ultra)
            let manager = AsrManager()
            try await manager.loadModels(models)
            self.manager = manager
        }
        // Optional: dictation works without it. loadDirect reads the folder and never downloads.
        if ctcModels == nil, let boostFolder, CtcModels.modelsExist(at: boostFolder),
           FileManager.default.fileExists(atPath: boostFolder.appendingPathComponent("tokenizer.json").path) {
            ctcModels = try? await CtcModels.loadDirect(from: boostFolder, variant: .ctc110m)
        }
    }

    func decode(_ audio: [Float], language: String?) async throws -> FastDecodedAudio {
        guard let manager else { throw EngineError.notPrepared }
        try Task.checkCancellation()
        var state = try TdtDecoderState()
        // The language keeps Parakeet in the right script (no Cyrillic in English dictation).
        let result = try await manager.transcribe(audio, decoderState: &state, language: language.flatMap(Language.init(rawValue:)))
        try Task.checkCancellation()
        var words: [FastDecodedAudio.Word] = []
        var text = "", confidence: Float = 1
        func flush() {
            if !text.isEmpty { words.append(.init(text: text, confidence: confidence)) }
            text = ""; confidence = 1
        }
        for token in result.tokenTimings ?? [] {
            let piece = token.token.replacingOccurrences(of: "▁", with: " ")
            if piece.first?.isWhitespace == true { flush() }
            text += piece.trimmingCharacters(in: .whitespaces)
            if piece.contains(where: \.isLetter) { confidence = min(confidence, token.confidence) }
        }
        flush()
        return FastDecodedAudio(text: result.text.trimmingCharacters(in: .whitespacesAndNewlines), words: words,
                                confidence: result.confidence, tokenTimings: result.tokenTimings)
    }

    func warmBoost(_ terms: [VocabularyBiasTerm]) async { _ = await boost(for: terms) }

    func rescore(text: String, timings: [TokenTiming], audio: [Float], terms: [VocabularyBiasTerm]) async -> String? {
        guard let session = await boost(for: terms) else { return nil }
        guard let output = await session.rescore(text: text, tokenTimings: timings, audioSamples: audio), output.wasModified else { return nil }
        return output.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func boost(for terms: [VocabularyBiasTerm]) async -> VocabularyBoostingSession? {
        guard let ctcModels, !terms.isEmpty else { return nil }
        let key = terms.map { ([$0.text] + $0.aliases).joined(separator: "\u{1F}") }.joined(separator: "\u{1E}")
        if let task = boosts[key] { return await task.value }
        let vocabulary = CustomVocabularyContext(
            terms: terms.map { CustomVocabularyTerm(text: $0.text, aliases: $0.aliases.isEmpty ? nil : $0.aliases) },
            minSimilarity: Self.minimumSimilarity)
        let task = Task { try? await VocabularyBoostingSession(vocabulary: vocabulary, ctcModels: ctcModels) }
        boosts[key] = task
        boostOrder.append(key)
        // The vocabulary rarely changes; screen terms do. Keep a few recent lists.
        if boostOrder.count > 4 { boosts[boostOrder.removeFirst()] = nil }
        return await task.value
    }
}
