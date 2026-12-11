import Foundation
import HexCleanupTagger
import NamiCore
import NamiMLXCleanup
import os

public enum LabsCleanupModel: String, CaseIterable, Identifiable, Sendable {
    case hex, spokenly

    public var id: String { rawValue }
    var title: String { self == .hex ? HexCleanupTaggerModel.title : SpokenlyModel.title }
    var icon: String { self == .hex ? "scissors" : "cpu" }
    var bytes: Int64 { self == .hex ? Int64(HexCleanupTaggerModel.downloadBytes) : SpokenlyModel.downloadBytes }
    var size: String { "\((bytes + 500_000) / 1_000_000) MB" }
    var detail: String { self == .hex ? "\(size) · English" : "\(size) · 7 languages" }
}

extension CleanupService {
    struct LabRun: Sendable {
        var result: CleanupResult
        var stages: [CleanupLogEntry.Stage]
    }

    static func labProcessors(root: URL) -> [LabsCleanupModel: any TextProcessor] {
        [.hex: HexCleanupTaggerProcessor(root: root), .spokenly: SpokenlyTextProcessor(root: root)]
    }

    func refreshLabAvailability() {
        let root = modelsRoot
        labInstalled = Set(LabsCleanupModel.allCases.filter {
            labInjected.contains($0) || ($0 == .hex ? HexCleanupTaggerModel.isInstalled(root: root) : SpokenlyModel.isInstalled(root: root))
        })
    }

    func labBusy(_ model: LabsCleanupModel) -> Bool { labTasks[model] != nil || labRemoving.contains(model) }

    func downloadLab(_ model: LabsCleanupModel) {
        guard !labBusy(model) else { return }
        labError = nil
        labProgress[model] = 0
        let root = modelsRoot
        let reported = OSAllocatedUnfairLock(initialState: -1.0)
        let progress: @Sendable (Double) -> Void = { [weak self] value in
            let step = (value * 200).rounded(.down)
            guard reported.withLock({ last in
                guard step != last else { return false }
                last = step
                return true
            }) else { return }
            Task { @MainActor in if self?.labTasks[model] != nil { self?.labProgress[model] = value } }
        }
        labTasks[model] = Task { [weak self] in
            do {
                switch model {
                case .hex: try await HexCleanupTaggerModel.install(root: root, progress: progress)
                case .spokenly: try await SpokenlyModel.install(root: root, progress: progress)
                }
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                self?.labError = "\(model.title) download failed: \(error.localizedDescription)"
            }
            self?.labTasks[model] = nil
            self?.labProgress[model] = nil
            self?.refreshLabAvailability()
        }
    }

    func cancelLabDownload(_ model: LabsCleanupModel) { labTasks[model]?.cancel() }

    func deleteLab(_ model: LabsCleanupModel) async throws {
        guard !labBusy(model) else { throw StudioError.message("Wait for the current model operation to finish.") }
        labRemoving.insert(model)
        defer { labRemoving.remove(model); refreshLabAvailability() }
        labWarm?.cancel()
        await labWarm?.value
        guard await labRunners[model]?.isProcessing == false else {
            throw StudioError.message("This model is still processing. Wait for it to stop, then delete it.")
        }
        await labProcessors[model]?.unload()
        switch model {
        case .hex: try HexCleanupTaggerModel.remove(root: modelsRoot)
        case .spokenly: try SpokenlyModel.remove(root: modelsRoot)
        }
    }

    /// Loads the chosen Labs models while the user speaks. Missing models never download.
    func prewarmLab(_ prePass: CleanupPrePass) {
        refreshLabAvailability()
        guard labWarm == nil else { return }
        let processors = LabsCleanupModel.allCases.filter {
            ($0 == .hex ? prePass.usesHex : prePass.usesSpokenly) && labInstalled.contains($0) && !labRemoving.contains($0)
        }.compactMap { labProcessors[$0] }
        guard !processors.isEmpty else { return }
        labWarm = Task { [weak self] in
            for processor in processors { try? await processor.prepare() }
            self?.labWarm = nil
        }
    }

    /// The Labs model that produced a stage, from its provider identifier.
    func labModel(provider: String) -> LabsCleanupModel? {
        LabsCleanupModel.allCases.first { labProcessors[$0]?.identifier == provider }
    }

    /// The pre-pass on this Mac, then the Settings cleanup on its text. A step that fails passes its input on,
    /// and the result is checked against the raw transcript.
    func runLab(_ request: CleanupRequest, prePass: CleanupPrePass, standard: CleanupEngine, standardEnabled: Bool,
                timeout: Double, source: String) async throws -> LabRun {
        let started = ContinuousClock.now
        var request = request
        if let promptStore {
            request.prompts = promptStore.configuration
            request.promptObserver = promptStore.observer(source: source)
        }
        refreshLabAvailability()
        var stages: [CleanupLogEntry.Stage] = []
        var results: [CleanupResult] = []
        var text = request.rawText
        func stage(_ result: CleanupResult) {
            results.append(result)
            stages.append(.init(provider: result.provider, text: result.text, outcome: result.outcome.rawValue, seconds: result.elapsedSeconds))
            if result.succeeded { text = result.text }
        }
        func next() -> CleanupRequest {
            var next = request
            next.rawText = text
            return next
        }
        if prePass.usesHex { stage(try await runLabModel(.hex, next(), timeout: 2)) }
        if prePass.usesSpokenly { stage(try await runLabModel(.spokenly, next(), timeout: min(30, max(3, timeout)))) }
        if standardEnabled { stage(try await run(next(), engine: standard, timeout: timeout, source: source)) }
        try Task.checkCancellation()
        let elapsed = started.secondsElapsed
        let provider = results.isEmpty ? "none" : results.map(\.provider).joined(separator: " → ")
        if text != request.rawText, let reason = CleanupOutput.rejectionReason(text, original: request.rawText) {
            return LabRun(result: CleanupResult(id: request.id, provider: provider, rawText: request.rawText, text: request.rawText,
                outcome: .invalidOutput, elapsedSeconds: elapsed, preparationSeconds: nil, memoryRevision: request.memory.revision,
                reason: reason, rejectedText: text), stages: stages)
        }
        let outcome: CleanupResult.Outcome = text != request.rawText ? .cleaned
            : (results.isEmpty || results.contains(where: \.succeeded) ? .unchanged : results.last!.outcome)
        let failures = results.filter { !$0.succeeded }.compactMap(\.reason)
        return LabRun(result: CleanupResult(id: request.id, provider: provider, rawText: request.rawText, text: text,
            outcome: outcome, elapsedSeconds: elapsed, preparationSeconds: results.first?.preparationSeconds,
            memoryRevision: request.memory.revision, reason: failures.isEmpty ? nil : failures.joined(separator: " ")), stages: stages)
    }

    private func runLabModel(_ model: LabsCleanupModel, _ request: CleanupRequest, timeout: Double) async throws -> CleanupResult {
        guard labInstalled.contains(model), !labRemoving.contains(model), let runner = labRunners[model] else {
            return CleanupResult(id: request.id, provider: labProcessors[model]?.identifier ?? model.rawValue, rawText: request.rawText,
                text: request.rawText, outcome: .unavailable, elapsedSeconds: 0, preparationSeconds: nil,
                memoryRevision: request.memory.revision, reason: "Download \(model.title) in Labs first. Original text kept.")
        }
        let result = try await runner.run(request, timeout: .seconds(timeout))
        promptStore?.record(result)
        return result
    }
}
