import Foundation
import NamiCore
import Observation

/// The Labs cleanup log and side-by-side comparisons. The log stays on this Mac and is never synced.
@MainActor @Observable
final class LabsCleanupLab {
    struct Source: Identifiable, Equatable {
        let id: UUID
        let date: Date
        let text: String
        let language: String
        let origin: String
        let speechEngine: String
    }

    struct Result: Equatable {
        struct Step: Equatable {
            var title: String
            var seconds: Double
        }

        var text: String
        var seconds: Double
        var changed: Bool
        var reason: String?
        var steps: [Step] = []
    }

    nonisolated static let keptEntries = 2_000

    let logURL: URL
    private(set) var entries: [CleanupLogEntry] = [] {
        didSet { summary = CleanupLogSummary(entries) }
    }
    private(set) var summary = CleanupLogSummary([])
    private(set) var results: [CleanupPrePass: Result] = [:]
    private(set) var running: CleanupPrePass?
    private(set) var comparedSourceID: UUID?
    var errorMessage: String?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var writing: Task<Void, Never>?

    init(directory: URL) {
        logURL = directory.appendingPathComponent("cleanup-log.jsonl")
    }

    func loadLog() async {
        guard !loaded else { return }
        loaded = true
        let url = logURL
        let stored = await Task.detached { Self.read(url) }.value
        let recorded = Set(entries.map(\.id))
        entries = Array((stored.filter { !recorded.contains($0.id) } + entries).suffix(Self.keptEntries))
    }

    func record(_ entry: CleanupLogEntry) {
        entries.append(entry)
        if entries.count > Self.keptEntries { entries.removeFirst(entries.count - Self.keptEntries) }
        let url = logURL, previous = writing
        writing = Task.detached(priority: .utility) { [weak self] in
            await previous?.value
            do { try Self.append(entry, to: url) }
            catch { await MainActor.run { self?.errorMessage = "Could not save the cleanup log: \(error.localizedDescription)" } }
        }
    }

    func settle() async { await writing?.value }

    /// Raw transcripts to replay: history keeps the words as said when cleanup or a snippet changed them,
    /// and the transcript itself when nothing did.
    func sources(runs: [RecordingRun], clips: [TrainingClip], limit: Int = 60) -> [Source] {
        let fromHistory = runs.compactMap { run -> Source? in
            guard run.outcome == .completed, run.snippetName == nil, run.actionName == nil, run.commandSummary == nil,
                  run.translatedTo == nil else { return nil }
            let raw = (run.rawTranscript ?? (run.cleanupResult == nil ? run.transcript : ""))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            return Source(id: run.id, date: run.date, text: raw, language: "", origin: "History", speechEngine: run.engine)
        }
        let fromClips = clips.map {
            Source(id: $0.id, date: $0.date, text: $0.rawTranscript, language: $0.language == "und" ? "" : $0.language,
                   origin: "Labs clip", speechEngine: $0.engine)
        }
        var seen = Set<String>()
        return Array((fromHistory + fromClips).sorted { $0.date > $1.date }.filter { seen.insert($0.text).inserted }.prefix(limit))
    }

    func begin(_ source: Source) {
        if comparedSourceID != source.id { results = [:] }
        comparedSourceID = source.id
    }

    func setRunning(_ prePass: CleanupPrePass?) { running = prePass }

    func finish(_ prePass: CleanupPrePass, source: Source, result: Result) {
        guard comparedSourceID == source.id else { return }
        results[prePass] = result
    }

    nonisolated static func read(_ url: URL) -> [CleanupLogEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = LabsStore.decoder()
        let lines = data.split(separator: UInt8(ascii: "\n"))
        if lines.count > keptEntries * 2 {
            try? Data(lines.suffix(keptEntries).joined(separator: [UInt8(ascii: "\n")]) + [UInt8(ascii: "\n")]).write(to: url, options: .atomic)
        }
        return lines.suffix(keptEntries).compactMap { try? decoder.decode(CleanupLogEntry.self, from: Data($0)) }
    }

    nonisolated static func append(_ entry: CleanupLogEntry, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(entry)
        line.append(UInt8(ascii: "\n"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let handle = try? FileHandle(forWritingTo: url) else {
            try line.write(to: url, options: .atomic)
            return
        }
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }
}
