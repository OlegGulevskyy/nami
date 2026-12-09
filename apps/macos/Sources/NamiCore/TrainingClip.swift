import Foundation

public struct RecognitionConfidence: Codable, Equatable, Sendable {
    public struct Word: Codable, Equatable, Sendable {
        public let text: String
        public let confidence: Double

        public init(text: String, confidence: Double) {
            self.text = text
            self.confidence = confidence
        }
    }

    public static let lowOverall = 0.75
    public static let lowWord = 0.5

    public var overall: Double
    public var words: [Word]

    public init(overall: Double, words: [Word]) {
        self.overall = overall
        self.words = words
    }

    public var uncertainWords: [String] {
        words.filter { $0.confidence < Self.lowWord }.map(\.text)
    }

    public var isLow: Bool { overall < Self.lowOverall || !uncertainWords.isEmpty }
}

public struct TrainingClip: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case observing, unverified, confirmed, corrected, flagged, reviewed
    }

    public enum Flag: String, Codable, Sendable {
        case bigCorrection, lowConfidence, spotCheck
    }

    public let id: UUID
    public let date: Date
    public let duration: Double
    public var speaker: String
    public var language: String
    public let appBundleID: String?
    public let engine: String
    public let rawTranscript: String
    public let insertedText: String?
    public var label: String
    public var suggestion: String?
    public var status: Status
    public var flags: [Flag]
    public var confidence: Double?
    public var uncertainWords: [String]

    public init(id: UUID = UUID(), date: Date = Date(), duration: Double, speaker: String, language: String,
                appBundleID: String?, engine: String, rawTranscript: String, insertedText: String?,
                status: Status = .observing, confidence: RecognitionConfidence? = nil) {
        self.id = id
        self.date = date
        self.duration = duration
        self.speaker = speaker
        self.language = language
        self.appBundleID = appBundleID
        self.engine = engine
        self.rawTranscript = rawTranscript
        self.insertedText = insertedText
        self.label = LabelText.collapsed(rawTranscript)
        self.status = status
        self.flags = []
        self.confidence = confidence?.overall
        self.uncertainWords = confidence?.uncertainWords ?? []
        lowConfidence = confidence?.isLow ?? false
    }

    private var lowConfidence: Bool

    private enum CodingKeys: String, CodingKey {
        case id, date, duration, speaker, language, appBundleID, engine, rawTranscript, insertedText
        case label, suggestion, status, flags, confidence, uncertainWords, lowConfidence
    }

    public var source: String { status == .reviewed ? "reviewed" : "auto" }
    public var needsReview: Bool { status == .flagged }
    public var exportable: Bool {
        status != .flagged && status != .observing && !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    public var reviewText: String { suggestion ?? label }

    public mutating func finish(_ outcome: ObservationOutcome, spotCheck: Bool, rules: CorrectionRules = CorrectionRules()) {
        label = LabelText.collapsed(rawTranscript)
        suggestion = nil
        flags = []
        status = .unverified
        if case .edited(let corrected) = outcome, let insertedText {
            switch TrainingLabel.evaluate(raw: rawTranscript, inserted: insertedText, corrected: corrected, rules: rules) {
            case .unchanged: status = .confirmed
            case .accepted(let mapped): status = .corrected; label = mapped
            case .needsReview(let proposed): status = .flagged; suggestion = proposed; flags.append(.bigCorrection)
            case .rewrite: status = .unverified
            }
        }
        if lowConfidence, status == .unverified || status == .confirmed {
            status = .flagged
            flags.append(.lowConfidence)
        }
        if spotCheck, status != .flagged {
            status = .flagged
            flags.append(.spotCheck)
        }
    }

    public mutating func accept(_ text: String) {
        label = LabelText.collapsed(text)
        suggestion = nil
        status = .reviewed
    }
}

public struct TrainingShare: Equatable, Sendable {
    public let name: String
    public let seconds: Double

    public init(name: String, seconds: Double) {
        self.name = name
        self.seconds = seconds
    }

    public static func sorted(_ shares: [TrainingShare]) -> [TrainingShare] {
        shares.sorted { $0.seconds == $1.seconds ? $0.name < $1.name : $0.seconds > $1.seconds }
    }

    public static func line(_ shares: [TrainingShare], uppercased: Bool = false) -> String {
        shares.map { "\(uppercased ? $0.name.uppercased() : $0.name) \(TrainingDuration.text($0.seconds))" }.joined(separator: " · ")
    }
}

public struct TrainingSummary: Equatable, Sendable {
    public let seconds: Double
    public let clips: Int
    public let speakers: [TrainingShare]
    public let languages: [TrainingShare]
    public let exportableClips: Int
    public let exportableSeconds: Double
    public let waiting: Int

    public init(_ clips: [TrainingClip]) {
        func shares(_ key: (TrainingClip) -> String) -> [TrainingShare] {
            TrainingShare.sorted(Dictionary(grouping: clips, by: key)
                .map { TrainingShare(name: $0.key, seconds: $0.value.reduce(0) { $0 + $1.duration }) })
        }
        seconds = clips.reduce(0) { $0 + $1.duration }
        self.clips = clips.count
        speakers = shares(\.speaker)
        languages = shares { $0.language.lowercased() }
        let ready = clips.filter(\.exportable)
        exportableClips = ready.count
        exportableSeconds = ready.reduce(0) { $0 + $1.duration }
        waiting = clips.filter(\.needsReview).count
    }

    public var speakerLine: String { TrainingShare.line(speakers) }

    public var languageLine: String { TrainingShare.line(languages, uppercased: true) }
}

public enum TrainingDuration {
    public static func text(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        if total < 60 { return "\(total) s" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60) h " + String(format: "%02d", minutes % 60)
    }

    public static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }
}

public enum DatasetManifest {
    public static func line(for clip: TrainingClip, audioPath: String) -> String {
        let fields: [(String, String)] = [
            ("audio_filepath", string(audioPath)),
            ("duration", String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), clip.duration)),
            ("text", string(LabelText.collapsed(clip.label))),
            ("speaker", string(clip.speaker)),
            ("language", string(clip.language)),
            ("source", string(clip.source)),
        ]
        return "{" + fields.map { "\"\($0.0)\": \($0.1)" }.joined(separator: ", ") + "}"
    }

    static func string(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else { return "\"\"" }
        return text
    }
}
