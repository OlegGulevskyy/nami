import Foundation

public enum LabsSyncTime {
    public static func string(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle())
    }

    public static func precise(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    public static func date(_ text: String) -> Date? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle()) { return date }
        return try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

public enum LabsSyncFingerprint {
    public static func of(text: String, status: String, source: String, speaker: String, language: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in [text, status, source, speaker, language].joined(separator: "\u{1F}").utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}

public struct LabsClipMeta: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable { case auto, observed, reviewed }
    public enum Status: String, Codable, Sendable {
        case ready
        case needsReview = "needs_review"
        case discarded
    }

    public var clipId: String
    public var createdAt: String
    public var durationSec: Double
    public var speaker: String
    public var language: String
    public var app: String
    public var text: String
    public var source: Source
    public var status: Status
    public var device: String
    public var naniVersion: String

    public init(clipId: String, createdAt: String, durationSec: Double, speaker: String, language: String, app: String,
                text: String, source: Source, status: Status, device: String, naniVersion: String) {
        self.clipId = clipId
        self.createdAt = createdAt
        self.durationSec = durationSec
        self.speaker = speaker
        self.language = language
        self.app = app
        self.text = text
        self.source = source
        self.status = status
        self.device = device
        self.naniVersion = naniVersion
    }

    public init?(clip: TrainingClip, device: String, version: String, discarded: Bool = false) {
        guard clip.status != .observing else { return nil }
        let waiting = clip.status == .flagged || clip.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let source: Source = switch clip.status {
        case .reviewed: .reviewed
        case .confirmed, .corrected: .observed
        case .flagged where clip.flags.contains(.bigCorrection): .observed
        default: .auto
        }
        self.init(clipId: Self.serverID(clip.id), createdAt: LabsSyncTime.string(clip.date),
                  durationSec: (clip.duration * 1_000).rounded() / 1_000, speaker: clip.speaker, language: clip.language,
                  app: clip.appBundleID ?? "", text: LabelText.collapsed(waiting ? clip.reviewText : clip.label),
                  source: source, status: discarded ? .discarded : waiting ? .needsReview : .ready,
                  device: device, naniVersion: version)
    }

    public static func serverID(_ id: UUID) -> String { id.uuidString.lowercased() }

    public var fingerprint: String {
        LabsSyncFingerprint.of(text: text, status: status.rawValue, source: source.rawValue, speaker: speaker, language: language)
    }
}

public struct LabsRemoteClip: Decodable, Equatable, Sendable {
    public var clipId: String
    public var text: String?
    public var status: String?
    public var source: String?
    public var speaker: String?
    public var language: String?
    public var device: String?
    public var deleted: Bool
    public var hasAudio: Bool

    public init(clipId: String, text: String? = nil, status: String? = nil, source: String? = nil, speaker: String? = nil,
                language: String? = nil, device: String? = nil, deleted: Bool = false, hasAudio: Bool = true) {
        self.clipId = clipId
        self.text = text
        self.status = status
        self.source = source
        self.speaker = speaker
        self.language = language
        self.device = device
        self.deleted = deleted
        self.hasAudio = hasAudio
    }

    private enum CodingKeys: String, CodingKey {
        case clipId, id, text, status, source, speaker, language, device, deleted, hasAudio, audio
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = (try? values.decodeIfPresent(String.self, forKey: .clipId)) ?? (try? values.decodeIfPresent(String.self, forKey: .id)) else {
            throw DecodingError.dataCorruptedError(forKey: .clipId, in: values, debugDescription: "Missing clipId")
        }
        clipId = id
        text = try? values.decodeIfPresent(String.self, forKey: .text)
        status = try? values.decodeIfPresent(String.self, forKey: .status)
        source = try? values.decodeIfPresent(String.self, forKey: .source)
        speaker = try? values.decodeIfPresent(String.self, forKey: .speaker)
        language = try? values.decodeIfPresent(String.self, forKey: .language)
        device = try? values.decodeIfPresent(String.self, forKey: .device)
        deleted = (try? values.decodeIfPresent(Bool.self, forKey: .deleted)) ?? false
        hasAudio = (try? values.decodeIfPresent(Bool.self, forKey: .hasAudio)) ?? (try? values.decodeIfPresent(Bool.self, forKey: .audio)) ?? true
    }

    public var fingerprint: String {
        LabsSyncFingerprint.of(text: text ?? "", status: status ?? "", source: source ?? "", speaker: speaker ?? "", language: language ?? "")
    }
}

public struct LabsRemoteListing: Decodable, Sendable {
    public var clips: [LabsRemoteClip]
    public var serverTime: Date?

    private struct Lenient: Decodable {
        let clip: LabsRemoteClip?
        init(from decoder: Decoder) throws { clip = try? LabsRemoteClip(from: decoder) }
    }

    private enum CodingKeys: String, CodingKey { case clips, items, serverTime, now }

    public init(clips: [LabsRemoteClip], serverTime: Date? = nil) {
        self.clips = clips
        self.serverTime = serverTime
    }

    public init(from decoder: Decoder) throws {
        if let list = try? decoder.singleValueContainer().decode([Lenient].self) {
            clips = list.compactMap(\.clip)
            serverTime = nil
            return
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let list = (try? values.decode([Lenient].self, forKey: .clips)) ?? (try? values.decode([Lenient].self, forKey: .items))
        guard let list else {
            throw DecodingError.dataCorruptedError(forKey: .clips, in: values, debugDescription: "Missing clips")
        }
        clips = list.compactMap(\.clip)
        let time = (try? values.decodeIfPresent(String.self, forKey: .serverTime)) ?? (try? values.decodeIfPresent(String.self, forKey: .now))
        serverTime = time.flatMap(LabsSyncTime.date)
    }
}

public struct LabsServerSummary: Codable, Equatable, Sendable {
    public var totalSec: Double
    public var bySpeaker: [TrainingShare]
    public var byLanguage: [TrainingShare]
    public var clips: Int
    public var readyClips: Int
    public var lastSyncAt: Date?

    public init(totalSec: Double, bySpeaker: [TrainingShare], byLanguage: [TrainingShare], clips: Int, readyClips: Int,
                lastSyncAt: Date? = nil) {
        self.totalSec = totalSec
        self.bySpeaker = TrainingShare.sorted(bySpeaker)
        self.byLanguage = TrainingShare.sorted(byLanguage)
        self.clips = clips
        self.readyClips = readyClips
        self.lastSyncAt = lastSyncAt
    }

    private enum CodingKeys: String, CodingKey { case totalSec, bySpeaker, byLanguage, clips, readyClips, lastSyncAt }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private struct Seconds: Decodable {
        let value: Double
        init(from decoder: Decoder) throws {
            if let number = try? decoder.singleValueContainer().decode(Double.self) { value = number; return }
            let values = try decoder.container(keyedBy: AnyKey.self)
            for key in ["totalSec", "sec", "seconds", "durationSec", "duration"] {
                if let number = try? values.decode(Double.self, forKey: AnyKey(stringValue: key)) { value = number; return }
            }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No seconds"))
        }
    }

    private struct NamedShare: Decodable {
        let share: TrainingShare
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: AnyKey.self)
            var name: String?
            for key in ["name", "speaker", "language", "key"] where name == nil {
                name = try? values.decode(String.self, forKey: AnyKey(stringValue: key))
            }
            guard let name else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No name")) }
            share = TrainingShare(name: name, seconds: try Seconds(from: decoder).value)
        }
    }

    private static func shares(_ values: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [TrainingShare] {
        if let map = try? values.decode([String: Seconds].self, forKey: key) {
            return map.map { TrainingShare(name: $0.key, seconds: $0.value.value) }
        }
        return ((try? values.decode([NamedShare].self, forKey: key)) ?? []).map(\.share)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let speakers = Self.shares(values, .bySpeaker), languages = Self.shares(values, .byLanguage)
        let total = (try? values.decode(Double.self, forKey: .totalSec)) ?? speakers.reduce(0) { $0 + $1.seconds }
        let time = try? values.decodeIfPresent(String.self, forKey: .lastSyncAt)
        self.init(totalSec: total, bySpeaker: speakers, byLanguage: languages,
                  clips: (try? values.decode(Int.self, forKey: .clips)) ?? 0,
                  readyClips: (try? values.decode(Int.self, forKey: .readyClips)) ?? 0,
                  lastSyncAt: time.flatMap(LabsSyncTime.date))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(totalSec, forKey: .totalSec)
        try values.encode(Dictionary(bySpeaker.map { ($0.name, $0.seconds) }, uniquingKeysWith: +), forKey: .bySpeaker)
        try values.encode(Dictionary(byLanguage.map { ($0.name, $0.seconds) }, uniquingKeysWith: +), forKey: .byLanguage)
        try values.encode(clips, forKey: .clips)
        try values.encode(readyClips, forKey: .readyClips)
        try values.encodeIfPresent(lastSyncAt.map(LabsSyncTime.precise), forKey: .lastSyncAt)
    }

    public var speakerLine: String { TrainingShare.line(bySpeaker) }
    public var languageLine: String { TrainingShare.line(byLanguage, uppercased: true) }
}

public enum LabsSyncOutcome: Equatable, Sendable {
    case done
    case missing
    case rejected(String)
    case unavailable(String)
    case abandon
}

public enum LabsSyncBackoff {
    public static let base = 5.0
    public static let limit = 300.0

    public static func delay(attempt: Int, jitter: Double) -> Double {
        let exponent = Double(max(0, min(attempt - 1, 16)))
        return min(base * pow(2, exponent), limit) * (4 + 2 * min(max(jitter, 0), 1)) / 5
    }
}

public struct LabsSyncItem: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case put, patch, delete }

    public let id: UUID
    public var kind: Kind
    public var meta: LabsClipMeta?
    public var attempts: Int
    public var notBefore: Date?
    public var revision: Int

    public init(id: UUID, kind: Kind, meta: LabsClipMeta?, attempts: Int = 0, notBefore: Date? = nil, revision: Int = 0) {
        self.id = id
        self.kind = kind
        self.meta = meta
        self.attempts = attempts
        self.notBefore = notBefore
        self.revision = revision
    }
}

public struct LabsSyncState: Codable, Equatable, Sendable {
    public static let maximumAttempts = 5

    public var server: String
    public private(set) var items: [LabsSyncItem] = []
    public private(set) var remote: [String: String] = [:]
    public var reconciledAt: Date?
    public var syncedAt: Date?
    public var summary: LabsServerSummary?
    public var inFlight: UUID?

    private enum CodingKeys: String, CodingKey { case server, items, remote, reconciledAt, syncedAt, summary }

    public init(server: String) {
        self.server = server
    }

    public var pending: Int { items.count }
    public var sentClips: Int { remote.count }
    public var nextRetry: Date? { items.compactMap(\.notBefore).min() }

    public func knows(_ id: UUID) -> Bool { remote[id.uuidString] != nil }
    public func item(_ id: UUID) -> LabsSyncItem? { items.first { $0.id == id } }

    public func next(at date: Date) -> LabsSyncItem? {
        items.first { ($0.notBefore ?? .distantPast) <= date }
    }

    public mutating func record(_ meta: LabsClipMeta, id: UUID) {
        let key = id.uuidString
        if let index = items.firstIndex(where: { $0.id == id }) {
            var item = items[index]
            if item.kind == .delete || (item.kind == .patch && remote[key] == nil && inFlight != id) { item.kind = .put }
            guard item.meta != meta || item.kind != items[index].kind else { return }
            item.meta = meta
            item.revision += 1
            item.attempts = 0
            item.notBefore = nil
            items[index] = item
            return
        }
        if remote[key] == meta.fingerprint { return }
        items.append(LabsSyncItem(id: id, kind: remote[key] == nil && inFlight != id ? .put : .patch, meta: meta))
    }

    public mutating func discard(_ meta: LabsClipMeta, id: UUID) {
        if dropUnsent(id) { return }
        guard remote[id.uuidString] != nil || inFlight == id || item(id) != nil else { return }
        record(meta, id: id)
    }

    public mutating func remove(_ id: UUID) {
        if dropUnsent(id) { return }
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].kind = .delete
            items[index].meta = nil
            items[index].revision += 1
            items[index].attempts = 0
            items[index].notBefore = nil
        } else if remote[id.uuidString] != nil || inFlight == id {
            items.append(LabsSyncItem(id: id, kind: .delete, meta: nil))
        }
    }

    public mutating func removeAll() {
        var ids = items.map(\.id)
        ids += remote.keys.compactMap(UUID.init(uuidString:)).filter { !ids.contains($0) }
        if let inFlight, !ids.contains(inFlight) { ids.append(inFlight) }
        for id in ids { remove(id) }
    }

    public mutating func complete(_ sent: LabsSyncItem, _ outcome: LabsSyncOutcome, at date: Date, jitter: Double) {
        if inFlight == sent.id { inFlight = nil }
        let key = sent.id.uuidString
        let index = items.firstIndex { $0.id == sent.id }
        switch outcome {
        case .done:
            remote[key] = sent.kind == .delete ? nil : sent.meta?.fingerprint
            guard let index else { return }
            if items[index].revision == sent.revision { items.remove(at: index); return }
            if items[index].kind == .put, sent.kind == .put { items[index].kind = .patch }
            if items[index].kind == .patch, let meta = items[index].meta, remote[key] == meta.fingerprint { items.remove(at: index) }
        case .missing:
            remote[key] = nil
            guard let index else { return }
            switch items[index].kind {
            case .delete: items.remove(at: index)
            case .patch: items[index].kind = .put; items[index].attempts = 0; items[index].notBefore = nil
            case .put: reject(at: index, date: date, jitter: jitter)
            }
        case .rejected:
            guard let index else { return }
            reject(at: index, date: date, jitter: jitter)
        case .abandon:
            if let index { items.remove(at: index) }
        case .unavailable:
            break
        }
    }

    public mutating func reconcile(local: [UUID: LabsClipMeta], listing: [LabsRemoteClip], full: Bool) {
        var seen = Set<UUID>()
        for clip in listing {
            guard let id = UUID(uuidString: clip.clipId) else { continue }
            seen.insert(id)
            guard let meta = local[id], inFlight != id else { continue }
            let known = clip.deleted || !clip.hasAudio ? nil : clip.fingerprint
            remote[id.uuidString] = known
            if let known, let index = items.firstIndex(where: { $0.id == id }), items[index].kind == .put {
                if items[index].meta?.fingerprint == known { items.remove(at: index) } else { items[index].kind = .patch }
            }
            record(meta, id: id)
        }
        guard full else { return }
        for (id, meta) in local where !seen.contains(id) && inFlight != id {
            remote[id.uuidString] = nil
            record(meta, id: id)
        }
    }

    private mutating func dropUnsent(_ id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].kind == .put,
              remote[id.uuidString] == nil, inFlight != id else { return false }
        items.remove(at: index)
        return true
    }

    private mutating func reject(at index: Int, date: Date, jitter: Double) {
        var item = items.remove(at: index)
        item.attempts += 1
        guard item.attempts < Self.maximumAttempts else { return }
        item.notBefore = date.addingTimeInterval(LabsSyncBackoff.delay(attempt: item.attempts, jitter: jitter))
        items.append(item)
    }
}

public enum LabsSyncStatusText {
    public static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3_600)) h ago" }
        return "\(Int(seconds / 86_400)) d ago"
    }

    public static func clips(_ count: Int) -> String {
        count == 1 ? "1 clip" : "\(count.formatted()) clips"
    }

    public static func line(syncing: Bool, problem: String?, pending: Int, syncedAt: Date?, serverClips: Int?, now: Date) -> String {
        if let problem {
            return pending > 0 ? "\(problem) · \(pending.formatted()) waiting" : problem
        }
        if syncing, pending > 0 { return "Syncing · \(pending.formatted()) to send" }
        if let syncedAt {
            var parts = ["Synced \(ago(syncedAt, now: now))"]
            if let serverClips { parts.append(clips(serverClips)) }
            if pending > 0 { parts.append("\(pending.formatted()) waiting") }
            return parts.joined(separator: " · ")
        }
        return pending > 0 ? "Waiting to sync · \(pending.formatted()) to send" : "Not synced yet"
    }
}
