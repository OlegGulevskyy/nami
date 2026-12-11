import AVFoundation
import Foundation
import NaturalLanguage
import NamiCore
import Observation

public struct LabsSettings: Codable, Equatable, Sendable {
    public static let defaultSpeakers = ["Oleg", "Delphine"]
    public static let defaultServer = "https://ember-1.tail4eeac.ts.net"

    public var collect = false
    public var observeCorrections = true
    public var speaker = LabsSettings.defaultSpeakers[0]
    public var speakers = LabsSettings.defaultSpeakers
    public var sync = true
    public var server = LabsSettings.defaultServer
    public var cleanupPrePass = CleanupPrePass.off

    public init() {}

    private enum CodingKeys: String, CodingKey { case collect, observeCorrections, speaker, speakers, sync, server, cleanupPrePass, cleanupEngine }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        collect = try values.decodeIfPresent(Bool.self, forKey: .collect) ?? false
        observeCorrections = try values.decodeIfPresent(Bool.self, forKey: .observeCorrections) ?? true
        let names = (try values.decodeIfPresent([String].self, forKey: .speakers) ?? Self.defaultSpeakers)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        speakers = names.isEmpty ? Self.defaultSpeakers : names
        let chosen = (try values.decodeIfPresent(String.self, forKey: .speaker) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        speaker = chosen.isEmpty ? speakers[0] : chosen
        if !speakers.contains(speaker) { speakers.append(speaker) }
        sync = try values.decodeIfPresent(Bool.self, forKey: .sync) ?? true
        let address = (try values.decodeIfPresent(String.self, forKey: .server) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        server = address.isEmpty ? Self.defaultServer : address
        cleanupPrePass = try values.decodeIfPresent(CleanupPrePass.self, forKey: .cleanupPrePass)
            ?? values.decodeIfPresent(CleanupPrePass.self, forKey: .cleanupEngine) ?? .off
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(collect, forKey: .collect)
        try values.encode(observeCorrections, forKey: .observeCorrections)
        try values.encode(speaker, forKey: .speaker)
        try values.encode(speakers, forKey: .speakers)
        try values.encode(sync, forKey: .sync)
        try values.encode(server, forKey: .server)
        try values.encode(cleanupPrePass, forKey: .cleanupPrePass)
    }

    public mutating func addSpeaker(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let existing = speakers.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            speaker = existing
        } else {
            speakers.append(name)
            speaker = name
        }
    }
}

public protocol FieldProbing: Sendable {
    func read() -> FieldReading
}

public struct FocusedField: Sendable {
    public var bundleID: String?
    public var probe: (any FieldProbing)?
    public var secure: Bool

    public init(bundleID: String? = nil, probe: (any FieldProbing)? = nil, secure: Bool = false) {
        self.bundleID = bundleID
        self.probe = probe
        self.secure = secure
    }
}

public struct LabsEnvironment: Sendable {
    public var focusedField: @Sendable () -> FocusedField
    public var random: @Sendable () -> Double
    public var settleDelay: Duration
    public var pollInterval: Duration
    public var observationLimit: Duration
    public var sync: LabsSyncEnvironment

    public init(focusedField: @escaping @Sendable () -> FocusedField, random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
                settleDelay: Duration = .milliseconds(150), pollInterval: Duration = .milliseconds(750),
                observationLimit: Duration = .seconds(60), sync: LabsSyncEnvironment = .unavailable) {
        self.focusedField = focusedField
        self.random = random
        self.settleDelay = settleDelay
        self.pollInterval = pollInterval
        self.observationLimit = observationLimit
        self.sync = sync
    }

    public static var unavailable: Self { LabsEnvironment(focusedField: { FocusedField() }, random: { 1 }) }
}

struct TrainingCapture {
    var samples: [Float]
    var duration: Double
    var rawTranscript: String
    var insertedText: String?
    var language: String
    var speaker: String
    var engine: String
    var confidence: RecognitionConfidence?
    var observe: Bool
    var date = Date()
}

public struct DatasetExport: Equatable, Sendable {
    public let folder: URL
    public let clips: Int
    public let seconds: Double
    public let missingAudio: Int
}

@MainActor @Observable
public final class LabsLibrary {
    public static let spotCheckRate = 0.05

    public private(set) var clips: [TrainingClip] = [] {
        didSet { summary = TrainingSummary(clips) }
    }
    public private(set) var summary = TrainingSummary([])
    public private(set) var loaded = false
    public private(set) var playingID: UUID?
    public private(set) var busy = false
    public var errorMessage: String?

    public let directory: URL
    public let sync: LabsSync
    var clipsDirectory: URL { directory.appendingPathComponent("Clips", isDirectory: true) }
    @ObservationIgnored let environment: LabsEnvironment
    @ObservationIgnored private var pending: [UUID: TrainingClip] = [:]
    @ObservationIgnored private var watches: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var writes: [Task<Void, Never>] = []
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var playback: Task<Void, Never>?

    init(directory: URL, environment: LabsEnvironment) {
        self.directory = directory
        self.environment = environment
        sync = LabsSync(directory: directory, audioDirectory: directory.appendingPathComponent("Clips", isDirectory: true),
                        environment: environment.sync)
    }

    func configureSync(active: Bool, server: String) {
        guard sync.configure(active: active, server: server) else { return }
        if loaded { sync.begin(clips) } else { Task { await load() } }
    }

    public var reviewQueue: [TrainingClip] { clips.filter(\.needsReview) }
    var observing: Int { pending.count }

    public func load() async {
        let directory = clipsDirectory
        let stored = await Task.detached { LabsStore.loadClips(in: directory) }.value
        var merged: [TrainingClip] = []
        for var clip in stored {
            if let current = pending[clip.id] { merged.append(current); continue }
            if clip.status == .observing {
                clip.finish(.notObserved, spotCheck: false)
                save(clip)
            }
            merged.append(clip)
        }
        let known = Set(merged.map(\.id))
        merged += pending.values.filter { !known.contains($0.id) }
        clips = merged.sorted { $0.date > $1.date }
        loaded = true
        sync.begin(clips)
    }

    func collect(_ capture: TrainingCapture) {
        let raw = capture.rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !capture.samples.isEmpty else { return }
        let environment = environment, directory = clipsDirectory
        let task = Task { [weak self] in
            let field = await Task.detached { environment.focusedField() }.value
            guard !field.secure, let self else { return }
            let clip = TrainingClip(date: capture.date, duration: capture.duration, speaker: capture.speaker,
                                    language: Self.language(capture.language, text: raw), appBundleID: field.bundleID,
                                    engine: capture.engine, rawTranscript: raw, insertedText: capture.insertedText,
                                    confidence: capture.confidence)
            let samples = capture.samples
            do { try await Task.detached { try LabsStore.write(clip, samples: samples, in: directory) }.value }
            catch {
                self.errorMessage = "Could not keep a training clip: \(error.localizedDescription)"
                return
            }
            self.pending[clip.id] = clip
            if self.loaded { self.clips.insert(clip, at: 0) }
            if capture.observe, capture.insertedText != nil, let probe = field.probe { self.watch(clip, probe: probe) }
            else { self.finish(clip.id, .notObserved) }
        }
        writes.removeAll { $0.isCancelled }
        writes.append(task)
    }

    func settle() async {
        let tasks = writes
        writes = []
        for task in tasks { await task.value }
        for task in watches.values { await task.value }
        await sync.settle()
    }

    private func watch(_ clip: TrainingClip, probe: any FieldProbing) {
        guard let inserted = clip.insertedText else { return }
        let environment = environment
        watches[clip.id] = Task { [weak self] in
            var watch = CorrectionWatch(inserted: inserted)
            let started = ContinuousClock.now
            var outcome: ObservationOutcome?
            try? await Task.sleep(for: environment.settleDelay)
            while outcome == nil, !Task.isCancelled {
                let reading = await Task.detached { probe.read() }.value
                guard !Task.isCancelled else { break }
                if let result = watch.observe(reading) { outcome = result; break }
                if started.duration(to: .now) >= environment.observationLimit { outcome = watch.timedOut(reading); break }
                try? await Task.sleep(for: environment.pollInterval)
            }
            guard !Task.isCancelled else { return }
            self?.finish(clip.id, outcome ?? .notObserved)
        }
    }

    func finish(_ id: UUID, _ outcome: ObservationOutcome) {
        watches[id] = nil
        guard var clip = pending.removeValue(forKey: id) else { return }
        clip.finish(outcome, spotCheck: environment.random() < Self.spotCheckRate)
        save(clip)
        replace(clip)
        sync.record(clip)
    }

    func stopObserving() {
        let ids = Array(watches.keys)
        for id in ids {
            watches[id]?.cancel()
            finish(id, .notObserved)
        }
    }

    public func accept(_ id: UUID, text: String) {
        guard let index = clips.firstIndex(where: { $0.id == id }),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if playingID == id { stopPlayback() }
        var clip = clips[index]
        clip.accept(text)
        save(clip)
        clips[index] = clip
        sync.record(clip)
    }

    public func discard(_ id: UUID) {
        if playingID == id { stopPlayback() }
        do {
            try LabsStore.delete(id, in: clipsDirectory)
            if let clip = clips.first(where: { $0.id == id }) { sync.discard(clip) }
            clips.removeAll { $0.id == id }
        } catch { errorMessage = "Could not discard the clip: \(error.localizedDescription)" }
    }

    public func deleteAll() {
        stopPlayback()
        for task in watches.values { task.cancel() }
        watches = [:]
        pending = [:]
        do {
            if FileManager.default.fileExists(atPath: clipsDirectory.path) {
                try FileManager.default.removeItem(at: clipsDirectory)
            }
            clips = []
            sync.deleteAll()
        } catch { errorMessage = "Could not delete the clips: \(error.localizedDescription)" }
    }

    public func export(into folder: URL) async throws -> DatasetExport {
        busy = true
        defer { busy = false }
        let ready = clips.filter(\.exportable), source = clipsDirectory, date = Date()
        return try await Task.detached { try LabsStore.export(ready, from: source, into: folder, date: date) }.value
    }

    public func togglePlayback(_ id: UUID) {
        if playingID == id { stopPlayback(); return }
        stopPlayback()
        do {
            let player = try AVAudioPlayer(contentsOf: clipsDirectory.appendingPathComponent(id.uuidString + ".wav"))
            guard player.play() else { throw StudioError.message("Audio playback could not start.") }
            self.player = player
            playingID = id
            playback = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled, let self else { return }
                    if self.player?.isPlaying != true { self.stopPlayback(); return }
                }
            }
        } catch { errorMessage = "Could not play the clip: \(error.localizedDescription)" }
    }

    public func stopPlayback() {
        playback?.cancel()
        playback = nil
        player?.stop()
        player = nil
        playingID = nil
    }

    private func save(_ clip: TrainingClip) {
        do { try LabsStore.save(clip, in: clipsDirectory) }
        catch { errorMessage = "Could not update a training clip: \(error.localizedDescription)" }
    }

    private func replace(_ clip: TrainingClip) {
        guard loaded, let index = clips.firstIndex(where: { $0.id == clip.id }) else { return }
        clips[index] = clip
    }

    nonisolated static func language(_ setting: String, text: String) -> String {
        if setting != "auto", !setting.isEmpty { return setting.lowercased() }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return "und" }
        return String(language.rawValue.prefix(while: { $0 != "-" })).lowercased()
    }
}

enum LabsStore {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func write(_ clip: TrainingClip, samples: [Float], in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try StudioSession.wavData(samples).write(to: directory.appendingPathComponent(clip.id.uuidString + ".wav"), options: .atomic)
        try save(clip, in: directory)
    }

    static func save(_ clip: TrainingClip, in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder().encode(clip).write(to: directory.appendingPathComponent(clip.id.uuidString + ".json"), options: .atomic)
    }

    static func delete(_ id: UUID, in directory: URL) throws {
        for ext in ["json", "wav"] {
            let url = directory.appendingPathComponent(id.uuidString + "." + ext)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
    }

    static func loadClips(in directory: URL) -> [TrainingClip] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        let decoder = decoder()
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url), let clip = try? decoder.decode(TrainingClip.self, from: data),
                  url.deletingPathExtension().lastPathComponent == clip.id.uuidString else { return nil }
            return clip
        }
    }

    static func export(_ clips: [TrainingClip], from source: URL, into parent: URL, date: Date) throws -> DatasetExport {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        var folder = parent.appendingPathComponent("nami-dataset-" + formatter.string(from: date), isDirectory: true)
        var suffix = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = parent.appendingPathComponent("nami-dataset-\(formatter.string(from: date))-\(suffix)", isDirectory: true)
            suffix += 1
        }
        let audio = folder.appendingPathComponent("audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        var lines: [String] = []
        var seconds = 0.0, missing = 0
        for clip in clips.sorted(by: { $0.date < $1.date }) {
            let name = clip.id.uuidString + ".wav"
            let from = source.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: from.path) else { missing += 1; continue }
            try FileManager.default.copyItem(at: from, to: audio.appendingPathComponent(name))
            lines.append(DatasetManifest.line(for: clip, audioPath: "audio/" + name))
            seconds += clip.duration
        }
        try Data((lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).utf8)
            .write(to: folder.appendingPathComponent("manifest.jsonl"), options: .atomic)
        return DatasetExport(folder: folder, clips: lines.count, seconds: seconds, missingAudio: missing)
    }
}
