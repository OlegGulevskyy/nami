import Foundation

/// Local filler and self-correction removal that runs in Labs before the cleanup chosen in Settings.
public enum CleanupPrePass: String, Codable, CaseIterable, Sendable, Identifiable {
    case off, hex, spokenly, hexThenSpokenly

    public var id: String { rawValue }
    public var usesHex: Bool { self == .hex || self == .hexThenSpokenly }
    public var usesSpokenly: Bool { self == .spokenly || self == .hexThenSpokenly }

    public var title: String {
        switch self {
        case .off: "None"
        case .hex: "Hex"
        case .spokenly: "Spokenly"
        case .hexThenSpokenly: "Hex → Spokenly"
        }
    }

    /// The whole chain, such as "Spokenly → Groq"; `cleanup` is nil when cleanup is off in Settings.
    public func title(then cleanup: String?) -> String {
        guard self != .off else { return cleanup ?? "No cleanup" }
        return cleanup.map { "\(title) → \($0)" } ?? title
    }

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        switch value {
        case "hexThenStandard": self = .hex
        default: self = Self(rawValue: value) ?? .off
        }
    }
}

/// One cleanup kept for comparing engines: what went in, what came out and how long it took.
public struct CleanupLogEntry: Codable, Equatable, Sendable, Identifiable {
    public struct Stage: Codable, Equatable, Sendable {
        public var provider: String
        public var text: String
        public var outcome: String
        public var seconds: Double

        public init(provider: String, text: String, outcome: String, seconds: Double) {
            self.provider = provider; self.text = text; self.outcome = outcome; self.seconds = seconds
        }
    }

    public enum Source: String, Codable, Sendable { case dictation, replay }

    public var id: UUID
    public var date: Date
    public var source: Source
    public var engine: String
    public var language: String
    public var raw: String
    public var cleaned: String
    public var outcome: String
    public var seconds: Double
    public var stages: [Stage]

    public init(id: UUID = UUID(), date: Date = Date(), source: Source, engine: String, language: String, raw: String,
                cleaned: String, outcome: String, seconds: Double, stages: [Stage] = []) {
        self.id = id; self.date = date; self.source = source; self.engine = engine; self.language = language
        self.raw = raw; self.cleaned = cleaned; self.outcome = outcome; self.seconds = seconds; self.stages = stages
    }
}

public struct CleanupLogSummary: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var engine: String
        public var runs: Int
        public var changed: Int
        public var medianSeconds: Double
    }

    public var rows: [Row]

    public init(_ entries: [CleanupLogEntry]) {
        let groups = Dictionary(grouping: entries.filter { $0.source == .dictation }, by: \.engine)
        rows = groups.map { engine, entries in
            let seconds = entries.map(\.seconds).sorted()
            let middle = seconds.count / 2
            let median = seconds.isEmpty ? 0 : seconds.count % 2 == 1 ? seconds[middle] : (seconds[middle - 1] + seconds[middle]) / 2
            return Row(engine: engine, runs: entries.count, changed: entries.filter { $0.cleaned != $0.raw }.count, medianSeconds: median)
        }.sorted { $0.runs == $1.runs ? $0.engine < $1.engine : $0.runs > $1.runs }
    }
}
