import Foundation
import NamiCore

public struct StudioSettings: Codable, Equatable, Sendable {
    public var engine = "fast"
    public var modelFolder = ""
    public var language = "en"
    public var vocabulary = ""
    public var transcriptFont: TranscriptFont = .geist
    public var appearance: StudioAppearance = .system
    public var recordButton: RecordButtonStyle = .pill
    public var saveAudio = false
    public var copyWhenFinished = true
    public var pasteWhenFinished = true
    public var cleanupEnabled = false
    public var cleanupEngine: CleanupEngine = .automatic
    public var cleanupTimeoutSeconds = 1.0
    public var cleanupUseMemory = true
    /// Set once the user picks a cleanup mode. Until then Groq cleanup is the default whenever a Groq key is saved.
    public var cleanupChosen = false
    /// Reads the frontmost app's title and text near the cursor at recording start, to spell terms.
    public var screenContextEnabled = true
    /// Screen context only helps Groq cleanup; nothing is read for other modes.
    public var readsScreenContext: Bool { screenContextEnabled && cleanupEnabled && cleanupEngine == .groq }
    public var audioDirectory = ""
    /// nil follows the system default; a UID pins Nami to a specific microphone.
    public var microphoneUID: String?
    /// Where agent skills are installed; empty means Claude Code's `~/.claude/skills`.
    public var skillsFolder = ""
    /// While recording, text highlighted in other apps replaces the "this" or "that" said about it.
    public var quoteHighlights = false
    /// Dictations are translated by Groq and shown on the translation panel instead of pasted.
    public var translateEnabled = false
    public var translationTarget = TranslationLanguages.defaultTarget
    /// Address of a Nami server that transcribes or cleans up instead of local models.
    public var serverURL = ""
    /// Model choices and regions are safe to persist; API keys live only in Keychain.
    public var cloudModels: [String: String] = [:]
    public var cloudRegions: [String: DictationCloudRegion] = [:]
    public var labsEnabled = false
    public var labs = LabsSettings()
    public var collectsTrainingData: Bool { labsEnabled && labs.collect }
    public var syncsTrainingData: Bool { labsEnabled && labs.sync }
    public func cloudModel(for provider: DictationProvider) -> String {
        cloudModels[provider.rawValue] ?? provider.models[0].id
    }
    public func cloudRegion(for provider: DictationProvider) -> DictationCloudRegion {
        cloudRegions[provider.rawValue] ?? .eu
    }
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case engine, modelFolder, language, vocabulary, transcriptFont, appearance, recordButton, saveAudio, copyWhenFinished, pasteWhenFinished, audioDirectory, microphoneUID, skillsFolder
        case cleanupEnabled, cleanupEngine, cleanupTimeoutSeconds, cleanupUseMemory, cleanupChosen, screenContextEnabled
        case quoteHighlights, translateEnabled, translationTarget, serverURL
        case cloudModels, cloudRegions, labsEnabled, labs
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        engine = try values.decodeIfPresent(String.self, forKey: .engine) ?? "fast"
        modelFolder = try values.decodeIfPresent(String.self, forKey: .modelFolder) ?? ""
        language = try values.decodeIfPresent(String.self, forKey: .language) ?? "en"
        vocabulary = try values.decodeIfPresent(String.self, forKey: .vocabulary) ?? ""
        transcriptFont = (try values.decodeIfPresent(String.self, forKey: .transcriptFont))
            .flatMap(TranscriptFont.init(rawValue:)) ?? .geist
        appearance = (try values.decodeIfPresent(String.self, forKey: .appearance))
            .flatMap(StudioAppearance.init(rawValue:)) ?? .system
        recordButton = (try values.decodeIfPresent(String.self, forKey: .recordButton))
            .flatMap(RecordButtonStyle.init(rawValue:)) ?? .pill
        saveAudio = try values.decodeIfPresent(Bool.self, forKey: .saveAudio) ?? false
        copyWhenFinished = try values.decodeIfPresent(Bool.self, forKey: .copyWhenFinished) ?? true
        pasteWhenFinished = try values.decodeIfPresent(Bool.self, forKey: .pasteWhenFinished) ?? true
        cleanupEnabled = try values.decodeIfPresent(Bool.self, forKey: .cleanupEnabled) ?? false
        cleanupEngine = (try values.decodeIfPresent(String.self, forKey: .cleanupEngine)).flatMap(CleanupEngine.init(rawValue:)) ?? .automatic
        let timeout = try values.decodeIfPresent(Double.self, forKey: .cleanupTimeoutSeconds) ?? 1
        cleanupTimeoutSeconds = timeout.isFinite ? min(10, max(0.1, timeout)) : 1
        cleanupUseMemory = try values.decodeIfPresent(Bool.self, forKey: .cleanupUseMemory) ?? true
        cleanupChosen = try values.decodeIfPresent(Bool.self, forKey: .cleanupChosen) ?? false
        screenContextEnabled = try values.decodeIfPresent(Bool.self, forKey: .screenContextEnabled) ?? true
        audioDirectory = try values.decodeIfPresent(String.self, forKey: .audioDirectory) ?? ""
        microphoneUID = try values.decodeIfPresent(String.self, forKey: .microphoneUID)
        skillsFolder = try values.decodeIfPresent(String.self, forKey: .skillsFolder) ?? ""
        quoteHighlights = try values.decodeIfPresent(Bool.self, forKey: .quoteHighlights) ?? false
        translateEnabled = try values.decodeIfPresent(Bool.self, forKey: .translateEnabled) ?? false
        translationTarget = (try values.decodeIfPresent(String.self, forKey: .translationTarget))
            .flatMap { TranslationLanguages.targets.contains($0) ? $0 : nil } ?? TranslationLanguages.defaultTarget
        serverURL = try values.decodeIfPresent(String.self, forKey: .serverURL) ?? ""
        cloudModels = try values.decodeIfPresent([String: String].self, forKey: .cloudModels) ?? [:]
        cloudRegions = try values.decodeIfPresent([String: DictationCloudRegion].self, forKey: .cloudRegions) ?? [:]
        labsEnabled = try values.decodeIfPresent(Bool.self, forKey: .labsEnabled) ?? false
        labs = (try? values.decodeIfPresent(LabsSettings.self, forKey: .labs)) ?? LabsSettings()
    }

    public static func load(project: URL) throws -> Self {
        let url = project.appendingPathComponent("nami.json")
        var result = Self()
        result.audioDirectory = project.appendingPathComponent("evaluation/audio").path
        guard FileManager.default.fileExists(atPath: url.path) else { return result }
        guard let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw StudioError.message("nami.json must contain a JSON object.")
        }
        if let studio = json["studio"] as? [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: studio)
            result = try JSONDecoder().decode(Self.self, from: data)
        }
        result.engine = json["engine"] as? String ?? result.engine
        result.language = json["language"] as? String ?? result.language
        result.modelFolder = json["modelFolder"] as? String ?? result.modelFolder
        result.modelFolder = resolve(result.modelFolder, project: project)
        result.audioDirectory = resolve(result.audioDirectory, project: project)
        result.normalizeForDictation()
        return result
    }

    /// Applies only to app settings loaded from disk. Evaluation engine catalogs remain intact.
    mutating func normalizeForDictation() {
        // Never silently send local audio to a cloud provider during migration.
        if engine != "fast" && engine != DictationProvider.groq.engineID { engine = "fast" }
        cloudModels[DictationProvider.groq.rawValue] = nil
        copyWhenFinished = true
        pasteWhenFinished = true
        // The removed server setup must not keep forwarding transcripts in the background.
        if cleanupEngine == .server { cleanupEngine = .automatic }
    }

    public func save(project: URL) throws {
        let url = project.appendingPathComponent("nami.json")
        var json: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            guard let original = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
                throw StudioError.message("nami.json is invalid; settings were not overwritten.")
            }
            json = original
        }
        json["engine"] = engine
        json["language"] = language
        json["modelFolder"] = modelFolder
        json["studio"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self))
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try (data + Data("\n".utf8)).write(to: url, options: .atomic)
    }

    private static func resolve(_ path: String, project: URL) -> String {
        guard !path.isEmpty else { return "" }
        let directory = URL(fileURLWithPath: project.path, isDirectory: true)
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, relativeTo: directory).standardizedFileURL.path
    }
}

public enum StudioAppearance: String, Codable, CaseIterable, Sendable {
    case system, light, dark
}

/// The main window's record button: a labelled pill, or a plain disc.
public enum RecordButtonStyle: String, Codable, CaseIterable, Sendable {
    case pill, solid

    var title: String { self == .pill ? "Pill" : "Solid" }
}

public enum StudioError: Error, LocalizedError {
    case message(String)
    public var errorDescription: String? { if case .message(let message) = self { message } else { nil } }
}

public struct ReadingPrompt: Decodable, Identifiable, Sendable {
    public let id: String
    public let reference: String
    public let category: String
}
