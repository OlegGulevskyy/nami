import Foundation
import NamiCore
import Observation

public struct LabsSyncTransport: Sendable {
    public var send: @Sendable (URLRequest) async throws -> (Data, Int)

    public init(send: @escaping @Sendable (URLRequest) async throws -> (Data, Int)) {
        self.send = send
    }

    public static func session(_ configuration: URLSessionConfiguration) -> Self {
        let session = URLSession(configuration: configuration)
        return Self { request in
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }

    public static var live: Self {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 180
        configuration.waitsForConnectivity = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return .session(configuration)
    }
}

public struct LabsSyncEnvironment: Sendable {
    public var transport: LabsSyncTransport?
    public var device: String
    public var version: String
    public var now: @Sendable () -> Date
    public var jitter: @Sendable () -> Double
    public var sleep: @Sendable (Duration) async throws -> Void

    public init(transport: LabsSyncTransport?, device: String = "Mac", version: String = "dev",
                now: @escaping @Sendable () -> Date = { Date() },
                jitter: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.transport = transport
        self.device = device
        self.version = version
        self.now = now
        self.jitter = jitter
        self.sleep = sleep
    }

    public static var unavailable: Self { LabsSyncEnvironment(transport: nil) }
}

enum LabsSyncRequests {
    static let clipsPath = "api/nami/labs/clips"
    static let summaryPath = "api/nami/labs/summary"

    static func baseURL(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty, url.query == nil else { return nil }
        return url
    }

    static func clipURL(_ base: URL, id: UUID) -> URL {
        base.appendingPathComponent(clipsPath).appendingPathComponent(LabsClipMeta.serverID(id))
    }

    static func listingURL(_ base: URL, since: Date?) -> URL {
        var components = URLComponents(url: base.appendingPathComponent(clipsPath), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "since", value: LabsSyncTime.string(since ?? Date(timeIntervalSince1970: 0)))]
        return components?.url ?? base.appendingPathComponent(clipsPath)
    }

    static func metaJSON(_ meta: LabsClipMeta) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(meta)) ?? Data("{}".utf8)
    }

    static func multipart(meta: LabsClipMeta, audio: Data, boundary: String) -> Data {
        var body = Data()
        func line(_ text: String) { body.append(Data((text + "\r\n").utf8)) }
        line("--" + boundary)
        line("Content-Disposition: form-data; name=\"meta\"")
        line("Content-Type: application/json")
        line("")
        body.append(metaJSON(meta))
        line("")
        line("--" + boundary)
        line("Content-Disposition: form-data; name=\"audio\"; filename=\"\(meta.clipId).wav\"")
        line("Content-Type: audio/wav")
        line("")
        body.append(audio)
        line("")
        line("--" + boundary + "--")
        return body
    }

    static func outcome(status: Int, kind: LabsSyncItem.Kind) -> LabsSyncOutcome {
        switch status {
        case 200..<300: return .done
        case 404 where kind == .put, 405, 501: return .unavailable("Ember isn’t taking Labs clips yet")
        case 404: return .missing
        case 408, 425, 429: return .unavailable("Ember is busy")
        case 500..<600: return .unavailable("Ember had a problem (\(status))")
        default: return .rejected("Ember refused a clip (\(status))")
        }
    }
}

@MainActor @Observable
public final class LabsSync {
    public static let unreachable = "Can’t reach Ember"

    public private(set) var state: LabsSyncState
    public private(set) var active = false
    public private(set) var syncing = false
    public private(set) var problem: String?
    private(set) var retryDelay: Double?

    @ObservationIgnored let stateURL: URL
    @ObservationIgnored let audioDirectory: URL
    @ObservationIgnored let environment: LabsSyncEnvironment
    @ObservationIgnored private var base: URL?
    @ObservationIgnored private var known: [UUID: LabsClipMeta] = [:]
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var runID = UUID()
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var retryAt: Date?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var needsReconcile = true
    @ObservationIgnored private var needsSummary = true
    @ObservationIgnored private var writer: Task<Void, Never>?

    init(directory: URL, audioDirectory: URL, environment: LabsSyncEnvironment) {
        stateURL = directory.appendingPathComponent("sync.json")
        self.audioDirectory = audioDirectory
        self.environment = environment
        state = Self.read(stateURL) ?? LabsSyncState(server: "")
    }

    public var server: URL? { base }

    public func statusLine(now: Date) -> String? {
        guard active || problem != nil else { return nil }
        return LabsSyncStatusText.line(syncing: syncing, problem: problem, pending: state.pending, syncedAt: state.syncedAt,
                                       serverClips: state.summary?.clips, now: now)
    }

    @discardableResult
    func configure(active wanted: Bool, server: String) -> Bool {
        let url = LabsSyncRequests.baseURL(server)
        var moved = false
        if let url, url.absoluteString != state.server {
            moved = !state.server.isEmpty
            stop()
            state = moved ? LabsSyncState(server: url.absoluteString) : { var kept = state; kept.server = url.absoluteString; return kept }()
            needsReconcile = true
            needsSummary = true
            failures = 0
            if moved || wanted { persist() }
        }
        base = url
        let enabled = wanted && url != nil && environment.transport != nil
        problem = wanted && url == nil && environment.transport != nil ? "Check the Ember address" : nil
        guard enabled != active else { return enabled && moved }
        active = enabled
        if enabled {
            needsReconcile = true
            needsSummary = true
            failures = 0
        } else {
            stop()
        }
        return enabled
    }

    func begin(_ clips: [TrainingClip]) {
        for clip in clips {
            if let meta = meta(clip) { known[clip.id] = meta }
        }
        guard active else { return }
        for clip in clips {
            if let meta = known[clip.id] { state.record(meta, id: clip.id) }
        }
        persist()
        kick()
    }

    func record(_ clip: TrainingClip) {
        guard let meta = meta(clip) else { return }
        known[clip.id] = meta
        guard active else { return }
        state.record(meta, id: clip.id)
        persist()
        kick()
    }

    func discard(_ clip: TrainingClip) {
        known[clip.id] = nil
        if let meta = meta(clip, discarded: true) { state.discard(meta, id: clip.id) } else { state.remove(clip.id) }
        persist()
        kick()
    }

    func deleteAll() {
        known = [:]
        state.removeAll()
        persist()
        kick()
    }

    func refresh() {
        needsSummary = true
        retryNow()
    }

    func retryNow() {
        retry?.cancel()
        retry = nil
        retryAt = nil
        kick()
    }

    func settle() async {
        while let runner { await runner.value }
        await writer?.value
    }

    private func meta(_ clip: TrainingClip, discarded: Bool = false) -> LabsClipMeta? {
        LabsClipMeta(clip: clip, device: environment.device, version: environment.version, discarded: discarded)
    }

    private func stop() {
        runner?.cancel()
        runner = nil
        retry?.cancel()
        retry = nil
        retryAt = nil
        retryDelay = nil
        syncing = false
        state.inFlight = nil
    }

    private func kick() {
        guard active, runner == nil else { return }
        if let retryAt, environment.now() < retryAt { return }
        retry?.cancel()
        retry = nil
        retryAt = nil
        let id = UUID()
        runID = id
        runner = Task { [weak self] in
            await self?.run()
            guard let self, self.runID == id else { return }
            self.runner = nil
            if self.state.next(at: self.environment.now()) != nil { self.kick() }
        }
    }

    private func run() async {
        guard let base, let transport = environment.transport else { return }
        syncing = true
        defer { syncing = false }
        if needsReconcile {
            if let failure = await reconcile(base, transport) { return fail(failure) }
            needsReconcile = false
        }
        var sent = false
        while active, !Task.isCancelled, base == self.base, let item = state.next(at: environment.now()) {
            state.inFlight = item.id
            let outcome = await send(item, base: base, transport: transport)
            guard active, !Task.isCancelled, base == self.base else { return }
            state.complete(item, outcome, at: environment.now(), jitter: environment.jitter())
            persist()
            if case .unavailable(let message) = outcome { return fail(message) }
            sent = true
        }
        guard active, !Task.isCancelled else { return }
        if sent || needsSummary { await fetchSummary(base, transport) }
        failures = 0
        problem = nil
        retryDelay = nil
        state.syncedAt = environment.now()
        persist()
        if let next = state.nextRetry { schedule(after: max(1, next.timeIntervalSince(environment.now())), holding: false) }
    }

    private func fail(_ message: String) {
        failures += 1
        problem = message
        let delay = LabsSyncBackoff.delay(attempt: failures, jitter: environment.jitter())
        retryDelay = delay
        schedule(after: delay, holding: true)
    }

    private func schedule(after seconds: Double, holding: Bool) {
        retry?.cancel()
        retryAt = holding ? environment.now().addingTimeInterval(seconds) : nil
        let sleep = environment.sleep
        retry = Task { [weak self] in
            do { try await sleep(.milliseconds(Int64(seconds * 1_000))) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.retry = nil
            self.retryAt = nil
            self.kick()
        }
    }

    private func reconcile(_ base: URL, _ transport: LabsSyncTransport) async -> String? {
        let since = state.reconciledAt, started = environment.now()
        var request = URLRequest(url: LabsSyncRequests.listingURL(base, since: since))
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        let data: Data, status: Int
        do { (data, status) = try await transport.send(request) } catch { return Self.unreachable }
        guard active, base == self.base else { return nil }
        switch LabsSyncRequests.outcome(status: status, kind: .patch) {
        case .done: break
        case .unavailable(let message): return message
        default: return nil
        }
        guard let listing = try? JSONDecoder().decode(LabsRemoteListing.self, from: data) else { return nil }
        state.reconcile(local: known, listing: listing.clips, full: since == nil)
        state.reconciledAt = (listing.serverTime ?? started).addingTimeInterval(-300)
        persist()
        return nil
    }

    private func fetchSummary(_ base: URL, _ transport: LabsSyncTransport) async {
        var request = URLRequest(url: base.appendingPathComponent(LabsSyncRequests.summaryPath))
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        guard let (data, status) = try? await transport.send(request), (200..<300).contains(status),
              let summary = try? JSONDecoder().decode(LabsServerSummary.self, from: data),
              active, base == self.base else { return }
        state.summary = summary
        needsSummary = false
    }

    private func send(_ item: LabsSyncItem, base: URL, transport: LabsSyncTransport) async -> LabsSyncOutcome {
        var request = URLRequest(url: LabsSyncRequests.clipURL(base, id: item.id))
        request.timeoutInterval = 60
        switch item.kind {
        case .put:
            guard let meta = item.meta else { return .abandon }
            let audio = audioDirectory.appendingPathComponent(item.id.uuidString + ".wav")
            let boundary = "nami-" + UUID().uuidString
            guard let body = await Task.detached(operation: { () -> Data? in
                guard let data = try? Data(contentsOf: audio) else { return nil }
                return LabsSyncRequests.multipart(meta: meta, audio: data, boundary: boundary)
            }).value else { return .abandon }
            request.httpMethod = "PUT"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        case .patch:
            guard let meta = item.meta else { return .abandon }
            request.httpMethod = "PATCH"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = LabsSyncRequests.metaJSON(meta)
        case .delete:
            request.httpMethod = "DELETE"
        }
        do {
            let (_, status) = try await transport.send(request)
            return LabsSyncRequests.outcome(status: status, kind: item.kind)
        } catch {
            return .unavailable(Self.unreachable)
        }
    }

    private func persist() {
        let snapshot = state, url = stateURL, previous = writer
        writer = Task.detached {
            await previous?.value
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? LabsStore.encoder().encode(snapshot).write(to: url, options: .atomic)
        }
    }

    private static func read(_ url: URL) -> LabsSyncState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? LabsStore.decoder().decode(LabsSyncState.self, from: data)
    }
}
