import Foundation
import os
import NamiCore
@testable import NamiStudio

final class EmberStub: @unchecked Sendable {
    struct Stored {
        var meta: LabsClipMeta
        var keys: Set<String>
        var audio: Data
        var contentType: String
        var updated: Date
        var audioHeaders = ""
    }

    struct Part {
        var headers: String
        var content: Data
    }

    enum Mode { case online, offline }

    private static let registry = OSAllocatedUnfairLock<[String: EmberStub]>(initialState: [:])

    let host: String
    let now: Date
    private let lock = NSLock()
    private var stored: [String: Stored] = [:]
    private var requests: [String] = []
    private var sinces: [String] = []
    private var failures: [Int] = []
    private var rejected: Set<String> = []
    private var currentMode = Mode.online
    private var holding = false
    private var held: [@Sendable () -> Void] = []

    init(host: String = "ember-\(UUID().uuidString.lowercased()).test", now: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.host = host
        self.now = now
        Self.registry.withLock { $0[host] = self }
    }

    deinit { Self.registry.withLock { $0[host] = nil } }

    static func find(_ host: String?) -> EmberStub? {
        guard let host else { return nil }
        return registry.withLock { $0[host] }
    }

    var base: String { "https://\(host)" }

    var transport: LabsSyncTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EmberProtocol.self]
        return .session(configuration)
    }

    func environment(device: String = "Test Mac") -> LabsSyncEnvironment {
        LabsSyncEnvironment(transport: transport, device: device, version: "9.9", jitter: { 0.5 },
                            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var mode: Mode {
        get { locked { currentMode } }
        set { locked { currentMode = newValue } }
    }

    var log: [String] { locked { requests } }
    var since: [String] { locked { sinces } }
    var clips: [String: Stored] { locked { stored } }
    var heldCount: Int { locked { held.count } }
    func clip(_ id: UUID) -> Stored? { locked { stored[LabsClipMeta.serverID(id)] } }
    func count(_ prefix: String) -> Int { log.filter { $0.hasPrefix(prefix) }.count }

    func fail(_ statuses: [Int]) { locked { failures += statuses } }
    func reject(_ id: UUID) { locked { _ = rejected.insert(LabsClipMeta.serverID(id)) } }
    func drop(_ id: UUID) { locked { stored[LabsClipMeta.serverID(id)] = nil } }

    func edit(_ id: UUID, text: String) {
        locked {
            stored[LabsClipMeta.serverID(id)]?.meta.text = text
            stored[LabsClipMeta.serverID(id)]?.updated = now
        }
    }

    func seed(_ meta: LabsClipMeta) {
        locked { stored[meta.clipId] = Stored(meta: meta, keys: [], audio: Data("RIFF".utf8), contentType: "", updated: now) }
    }

    func hold() { locked { holding = true } }

    func release() {
        let pending = locked {
            holding = false
            defer { held = [] }
            return held
        }
        for respond in pending { respond() }
    }

    func handle(_ request: URLRequest, body: Data, reply: @escaping @Sendable (Result<(Int, Data), URLError>) -> Void) {
        let work: @Sendable () -> Void = { [self] in reply(self.respond(request, body: body)) }
        let deferred = locked { () -> Bool in
            guard holding else { return false }
            held.append(work)
            return true
        }
        if !deferred { work() }
    }

    private func respond(_ request: URLRequest, body: Data) -> Result<(Int, Data), URLError> {
        locked {
            let method = request.httpMethod ?? "GET", url = request.url
            let path = url?.path ?? ""
            requests.append("\(method) \(path)")
            if currentMode == .offline { return .failure(URLError(.notConnectedToInternet)) }
            if !failures.isEmpty { return .success((failures.removeFirst(), Data("{}".utf8))) }
            let clipsPath = "/api/nami/labs/clips"
            if path == clipsPath, method == "GET" {
                let since = URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "since" }?.value ?? ""
                sinces.append(since)
                let after = LabsSyncTime.date(since) ?? .distantPast
                let list = stored.values.filter { $0.updated >= after }.map { item -> [String: Any] in
                    ["clipId": item.meta.clipId, "text": item.meta.text, "status": item.meta.status.rawValue,
                     "source": item.meta.source.rawValue, "speaker": item.meta.speaker, "language": item.meta.language,
                     "device": item.meta.device, "hasAudio": !item.audio.isEmpty]
                }
                return .success((200, json(["clips": list, "serverTime": LabsSyncTime.string(now)])))
            }
            if path == "/api/nami/labs/summary", method == "GET" { return .success((200, summary())) }
            guard path.hasPrefix(clipsPath + "/") else { return .success((404, Data())) }
            let id = String(path.dropFirst(clipsPath.count + 1))
            if rejected.contains(id) { return .success((422, Data(#"{"error":"bad clip"}"#.utf8))) }
            switch method {
            case "PUT":
                let contentType = request.value(forHTTPHeaderField: "Content-Type") ?? ""
                guard let boundary = contentType.components(separatedBy: "boundary=").last,
                      let part = Self.parts(body, boundary: boundary)["meta"] else {
                    return .success((400, Data(#"{"error":"meta is required"}"#.utf8)))
                }
                let headers = part.headers.lowercased()
                guard !headers.contains("content-type:"), !headers.contains("filename=") else {
                    return .success((400, Data(#"{"error":"meta: JSON text"}"#.utf8)))
                }
                let parts = Self.parts(body, boundary: boundary), metaData = part.content
                guard let meta = try? JSONDecoder().decode(LabsClipMeta.self, from: metaData), meta.clipId == id,
                      let audio = parts["audio"] else { return .success((400, Data())) }
                let keys = Set(((try? JSONSerialization.jsonObject(with: metaData)) as? [String: Any])?.keys.map { $0 } ?? [])
                stored[id] = Stored(meta: meta, keys: keys, audio: audio.content, contentType: contentType, updated: now,
                                    audioHeaders: audio.headers)
                return .success((200, Data(#"{"ok":true}"#.utf8)))
            case "PATCH":
                guard stored[id] != nil else { return .success((404, Data())) }
                guard let meta = try? JSONDecoder().decode(LabsClipMeta.self, from: body), meta.clipId == id else {
                    return .success((400, Data()))
                }
                stored[id]?.meta = meta
                stored[id]?.updated = now
                return .success((200, Data(#"{"ok":true}"#.utf8)))
            case "DELETE":
                guard stored.removeValue(forKey: id) != nil else { return .success((404, Data())) }
                return .success((200, Data(#"{"ok":true}"#.utf8)))
            default:
                return .success((405, Data()))
            }
        }
    }

    private func summary() -> Data {
        let live = stored.values.map(\.meta).filter { $0.status != .discarded }
        var speakers: [String: Double] = [:], languages: [String: Double] = [:], both: [String: [String: Double]] = [:]
        for meta in live {
            speakers[meta.speaker, default: 0] += meta.durationSec
            languages[meta.language, default: 0] += meta.durationSec
            both[meta.speaker, default: [:]][meta.language, default: 0] += meta.durationSec
        }
        return json(["totalSec": live.reduce(0) { $0 + $1.durationSec }, "bySpeaker": speakers, "byLanguage": languages,
                     "bySpeakerLanguage": both, "clips": live.count, "readyClips": live.filter { $0.status == .ready }.count,
                     "lastSyncAt": LabsSyncTime.string(now)])
    }

    private func json(_ value: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: value)) ?? Data()
    }

    static func parts(_ body: Data, boundary: String) -> [String: Part] {
        let delimiter = Data(("--" + boundary).utf8), separator = Data("\r\n\r\n".utf8), newline = Data("\r\n".utf8)
        var marks: [Range<Data.Index>] = []
        var search = body.startIndex..<body.endIndex
        while let found = body.range(of: delimiter, in: search) {
            marks.append(found)
            search = found.upperBound..<body.endIndex
        }
        var result: [String: Part] = [:]
        for (start, end) in zip(marks, marks.dropFirst()) {
            let part = body[start.upperBound..<end.lowerBound]
            guard let split = part.range(of: separator) else { continue }
            let headers = String(decoding: part[part.startIndex..<split.lowerBound], as: UTF8.self)
            var content = Data(part[split.upperBound..<part.endIndex])
            if content.suffix(2) == newline { content.removeLast(2) }
            guard let range = headers.range(of: #"name="[^"]+""#, options: .regularExpression) else { continue }
            result[String(headers[range].dropFirst(6).dropLast())] = Part(headers: headers, content: content)
        }
        return result
    }
}

final class EmberProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let stub = EmberStub.find(request.url?.host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let request = self.request
        stub.handle(request, body: request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()) { [self] result in
            switch result {
            case .failure(let error):
                client?.urlProtocol(self, didFailWithError: error)
            case .success(let (status, data)):
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
