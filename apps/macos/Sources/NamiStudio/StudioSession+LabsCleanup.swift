import Foundation
import NamiCore

extension StudioSession {
    /// No pre-pass unless Labs is on and one is chosen there.
    nonisolated static func labsPrePass(_ options: StudioSettings) -> CleanupPrePass {
        options.labsEnabled ? options.labs.cleanupPrePass : .off
    }

    /// The Settings cleanup that runs after the pre-pass, or nil when cleanup is off.
    var standardCleanupTitle: String? { cleanupMode == .off ? nil : cleanupMode.title }

    func labsCleanupTitle(_ prePass: CleanupPrePass) -> String { prePass.title(then: standardCleanupTitle) }

    func labsCleanupReady(_ prePass: CleanupPrePass) -> Bool {
        (!prePass.usesHex || cleanupService.labInstalled.contains(.hex))
            && (!prePass.usesSpokenly || cleanupService.labInstalled.contains(.spokenly))
    }

    func prewarmLabsCleanup(_ options: StudioSettings) {
        let prePass = Self.labsPrePass(options)
        if prePass != .off { cleanupService.prewarmLab(prePass) }
    }

    func deleteLabsCleanupModel(_ model: LabsCleanupModel) async {
        do {
            try await cleanupService.deleteLab(model)
            if !labsCleanupReady(settings.labs.cleanupPrePass) { settings.labs.cleanupPrePass = .off }
        } catch {
            labsCleanup.errorMessage = error.localizedDescription
        }
    }

    func labsCleanupRequest(id: UUID = UUID(), text: String, language: String, speechEngine: String,
                            options: StudioSettings, screenContext: ScreenContext? = nil) -> CleanupRequest {
        var request = CleanupRequest(id: id, rawText: text, language: language,
                                     memory: options.cleanupUseMemory ? debugging.cleanupLab.memory : CleanupMemory())
        request.prompts = debugging.promptStore.configuration
        request.screenContext = screenContext
        request.vocabulary = VocabularyList.parse(options.vocabulary)
        request.speechEngine = speechEngine
        return request
    }

    func labsStageTitle(_ stage: CleanupLogEntry.Stage) -> String {
        cleanupService.labModel(provider: stage.provider).map { $0 == .hex ? "Hex" : "Spokenly" } ?? standardCleanupTitle ?? stage.provider
    }

    func recordLabsCleanup(_ result: CleanupResult, stages: [CleanupLogEntry.Stage], prePass: CleanupPrePass,
                           language: String, source: CleanupLogEntry.Source) {
        labsCleanup.record(CleanupLogEntry(source: source, engine: labsCleanupTitle(prePass),
            language: LabsLibrary.language(language, text: result.rawText), raw: result.rawText, cleaned: result.text,
            outcome: result.outcome.rawValue, seconds: result.elapsedSeconds,
            stages: stages.isEmpty ? [.init(provider: result.provider, text: result.text, outcome: result.outcome.rawValue,
                                            seconds: result.elapsedSeconds)] : stages))
    }

    /// Runs one raw transcript through each chain in turn, never at once, so the timings compare fairly.
    func compareCleanup(_ source: LabsCleanupLab.Source, prePasses: [CleanupPrePass]) async {
        guard labsCleanup.running == nil, !phase.busy else { return }
        labsCleanup.begin(source)
        defer { labsCleanup.setRunning(nil) }
        let options = settings
        let language = source.language.isEmpty ? options.language : source.language
        for prePass in prePasses {
            guard !phase.busy else { return }
            labsCleanup.setRunning(prePass)
            let request = labsCleanupRequest(text: source.text, language: language, speechEngine: source.speechEngine, options: options)
            do {
                let run = try await cleanupService.runLab(request, prePass: prePass, standard: options.cleanupEngine,
                    standardEnabled: options.cleanupEnabled, timeout: options.cleanupTimeoutSeconds, source: "Labs comparison")
                recordLabsCleanup(run.result, stages: run.stages, prePass: prePass, language: language, source: .replay)
                labsCleanup.finish(prePass, source: source, result: .init(text: run.result.text, seconds: run.result.elapsedSeconds,
                    changed: run.result.text != source.text, reason: run.result.succeeded ? nil : run.result.reason,
                    steps: run.stages.count > 1 ? run.stages.map { .init(title: labsStageTitle($0), seconds: $0.seconds) } : []))
            } catch {
                return
            }
        }
    }
}
