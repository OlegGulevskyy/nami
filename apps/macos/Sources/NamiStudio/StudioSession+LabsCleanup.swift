import Foundation
import NamiCore

extension StudioSession {
    /// The Settings cleanup unless Labs is on and another engine is chosen there.
    nonisolated static func labsCleanupEngine(_ options: StudioSettings) -> LabsCleanupEngine {
        options.labsEnabled ? options.labs.cleanupEngine : .standard
    }

    var standardCleanupTitle: String { cleanupMode == .off ? "No cleanup" : cleanupMode.title }

    func labsCleanupTitle(_ engine: LabsCleanupEngine) -> String { engine.title(standard: standardCleanupTitle) }

    func labsCleanupReady(_ engine: LabsCleanupEngine) -> Bool {
        (!engine.usesHex || cleanupService.labInstalled.contains(.hex))
            && (!engine.usesSpokenly || cleanupService.labInstalled.contains(.spokenly))
            && !(engine == .hexThenStandard && cleanupMode == .off)
    }

    func prewarmLabsCleanup(_ options: StudioSettings) {
        let engine = Self.labsCleanupEngine(options)
        if engine.usesHex || engine.usesSpokenly { cleanupService.prewarmLab(engine) }
    }

    func deleteLabsCleanupModel(_ model: LabsCleanupModel) async {
        do {
            try await cleanupService.deleteLab(model)
            if !labsCleanupReady(settings.labs.cleanupEngine) { settings.labs.cleanupEngine = .standard }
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

    func recordLabsCleanup(_ result: CleanupResult, stages: [CleanupLogEntry.Stage], engine: LabsCleanupEngine,
                           language: String, source: CleanupLogEntry.Source) {
        labsCleanup.record(CleanupLogEntry(source: source, engine: labsCleanupTitle(engine),
            language: LabsLibrary.language(language, text: result.rawText), raw: result.rawText, cleaned: result.text,
            outcome: result.outcome.rawValue, seconds: result.elapsedSeconds,
            stages: stages.isEmpty ? [.init(provider: result.provider, text: result.text, outcome: result.outcome.rawValue,
                                            seconds: result.elapsedSeconds)] : stages))
    }

    /// Runs one raw transcript through each engine in turn, never at once, so the timings compare fairly.
    func compareCleanup(_ source: LabsCleanupLab.Source, engines: [LabsCleanupEngine]) async {
        guard labsCleanup.running == nil, !phase.busy else { return }
        labsCleanup.begin(source)
        defer { labsCleanup.setRunning(nil) }
        let options = settings
        let language = source.language.isEmpty ? options.language : source.language
        for engine in engines {
            guard !phase.busy else { return }
            labsCleanup.setRunning(engine)
            let request = labsCleanupRequest(text: source.text, language: language, speechEngine: source.speechEngine, options: options)
            do {
                let run = try await cleanupService.runLab(request, engine: engine, standard: options.cleanupEngine,
                    standardEnabled: options.cleanupEnabled, timeout: options.cleanupTimeoutSeconds, source: "Labs comparison")
                recordLabsCleanup(run.result, stages: run.stages, engine: engine, language: language, source: .replay)
                labsCleanup.finish(engine, source: source, result: .init(text: run.result.text, seconds: run.result.elapsedSeconds,
                    changed: run.result.text != source.text, reason: run.result.succeeded ? nil : run.result.reason))
            } catch {
                return
            }
        }
    }
}
