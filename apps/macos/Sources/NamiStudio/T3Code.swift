import CryptoKit
import Foundation
import NamiCore
import Security

/// The parts of T3 Code the command center uses. Tests replace it with a fake.
public protocol T3CodeAccess: Sendable {
    func isConnected() async -> Bool
    func connect() async throws
    func disconnect() async throws
    /// Projects the user can start work in, excluding T3 Code's scratch space.
    func projects() async throws -> [CommandProject]
    /// The most recently updated threads across `projects`, newest first.
    func recentThreads(in projects: [CommandProject], limit: Int) async throws -> [CommandThread]
    /// Thread search over titles, branches, and messages, in one project or all. Project titles are left empty.
    func searchThreads(_ query: String, projectID: String?) async throws -> [CommandThread]
    /// Starts a thread. Without a message it waits idle for the user's first one.
    func launch(projectID: String, title: String, message: String?) async throws -> String
    /// Has T3 Code title the thread from its messages, replacing a provisional title.
    func regenerateTitle(_ threadID: String) async throws
    func send(_ message: String, to threadID: String) async throws
    func interrupt(_ threadID: String) async throws
    /// A link that shows the thread in the desktop app, with `prompt` in its message box.
    func link(to threadID: String, prompt: String?) async throws -> URL
}

public enum T3CodeError: Error, LocalizedError, Equatable {
    case notInstalled, notRunning, disconnected, unauthorized, sessionExpired
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled: "T3 Code's t3 command is missing. Open T3 Code once to install it."
        case .notRunning: "T3 Code isn't running. Open it and try again."
        case .disconnected: "Connect T3 Code in Settings › Shortcuts first."
        case .unauthorized: "T3 Code didn't accept Nami's access. Connect it again in Settings › Shortcuts."
        case .sessionExpired: "The T3 Code session ended. Try again."
        case .failed(let message): message
        }
    }
}

/// The access token T3 Code issued to Nami. It lives only in Keychain.
public struct T3CodeCredential: Codable, Sendable, Equatable {
    public var token: String
    public var expiresAt: Date
}

public struct T3CodeCredentialStore: Sendable {
    public var load: @Sendable () throws -> T3CodeCredential?
    public var save: @Sendable (T3CodeCredential) throws -> Void
    public var delete: @Sendable () throws -> Void

    public init(load: @escaping @Sendable () throws -> T3CodeCredential?, save: @escaping @Sendable (T3CodeCredential) throws -> Void,
                delete: @escaping @Sendable () throws -> Void) {
        self.load = load; self.save = save; self.delete = delete
    }

    public static func keychain() -> Self {
        Self(load: {
            var request = keychainQuery
            request[kSecReturnData as String] = true
            request[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(request as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            try check(status)
            guard let data = result as? Data else { return nil }
            return try? JSONDecoder().decode(T3CodeCredential.self, from: data)
        }, save: { credential in
            let data = try JSONEncoder().encode(credential)
            let status = SecItemUpdate(keychainQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if status == errSecItemNotFound {
                var item = keychainQuery
                item[kSecValueData as String] = data
                item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                try check(SecItemAdd(item as CFDictionary, nil))
            } else { try check(status) }
        }, delete: {
            let status = SecItemDelete(keychainQuery as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
        })
    }

    private static var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.nami.t3code", kSecAttrAccount as String: "mcp"]
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw StudioError.message("Could not access Nami's T3 Code access in Keychain (\(status)).") }
    }
}

/// Talks to the T3 Code server on this Mac over its MCP endpoint, as an outside agent would.
///
/// Access is granted once, without a browser: the `t3` command creates a one-time,
/// five-minute pairing code, which approves Nami's sign-in through T3 Code's own OAuth
/// flow. The 30-day token can be revoked in T3 Code or with Disconnect in Settings.
public actor T3CodeClient: T3CodeAccess {
    public struct Installation: Sendable {
        public var home: URL
        public init(home: URL) { self.home = home }
        public static var standard: Self { Self(home: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3")) }
        var command: URL { home.appendingPathComponent("bin/t3") }
        var runtime: URL { home.appendingPathComponent("userdata/server-runtime.json") }
    }

    static let clientName = "Nami"
    private static let redirect = "http://127.0.0.1/nami/t3-callback"
    /// Disconnect is a choice to keep; only Connect undoes it.
    private static let disconnectedKey = "t3CodeDisconnected"

    private let installation: Installation
    private let credentials: T3CodeCredentialStore
    private var credential: T3CodeCredential?
    private var origin: URL?
    private var session: String?
    private var environmentID: String?
    private var requestID = 0
    /// Projects with their own default model, which T3 Code applies by itself.
    private var projectsWithDefaultModel: Set<String> = []
    /// The agent and model last used in each project, and anywhere.
    private var lastModels: [String: ModelSelection] = [:]
    private var latestModel: ModelSelection?

    public init(installation: Installation = .standard, credentials: T3CodeCredentialStore = .keychain()) {
        self.installation = installation
        self.credentials = credentials
    }

    // MARK: Access

    public func isConnected() async -> Bool {
        if credential == nil { credential = try? credentials.load() }
        return credential.map { $0.expiresAt > .now } ?? false
    }

    public func connect() async throws {
        let origin = try serverOrigin()
        let resource = origin.appendingPathComponent("mcp").absoluteString
        let registration = try await postJSON(origin.appendingPathComponent("oauth/mcp/register"), [
            "client_name": Self.clientName, "redirect_uris": [Self.redirect], "token_endpoint_auth_method": "none",
        ], as: Registration.self)
        let pairing = try JSONDecoder().decode(Pairing.self, from: try await runCommand([
            "auth", "pairing", "create", "--ttl", "5m", "--label", "Nami sign-in", "--json",
            "--scope", "orchestration:read", "--scope", "orchestration:operate",
            "--scope", "settings:write", "--scope", "source-control:write",
        ]))
        let verifier = Self.randomToken()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded
        let state = Self.randomToken()
        let authorization: [String: Any] = [
            "response_type": "code", "client_id": registration.client_id, "redirect_uri": Self.redirect,
            "code_challenge": challenge, "code_challenge_method": "S256", "state": state, "resource": resource,
        ]
        let approval = try await postJSON(origin.appendingPathComponent("oauth/mcp/decision"), [
            "authorization": authorization,
            "decision": ["_tag": "pairing-code", "access": "full-access", "code": pairing.credential],
        ], as: Approval.self)
        let items = URLComponents(string: approval.redirectTo)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value else {
            throw T3CodeError.failed(items.first { $0.name == "error_description" }?.value ?? "T3 Code did not approve Nami.")
        }
        var form = URLComponents()
        form.queryItems = [("grant_type", "authorization_code"), ("code", code), ("redirect_uri", Self.redirect),
                           ("client_id", registration.client_id), ("code_verifier", verifier), ("resource", resource)]
            .map { URLQueryItem(name: $0, value: $1) }
        var request = URLRequest(url: origin.appendingPathComponent("oauth/mcp/token"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let token = try JSONDecoder().decode(TokenResult.self, from: try await send(request))
        let credential = T3CodeCredential(token: token.access_token, expiresAt: .now.addingTimeInterval(token.expires_in))
        try credentials.save(credential)
        self.credential = credential
        session = nil
        UserDefaults.standard.set(false, forKey: Self.disconnectedKey)
    }

    public func disconnect() async throws {
        UserDefaults.standard.set(true, forKey: Self.disconnectedKey)
        credential = nil
        session = nil
        try credentials.delete()
        // Revoke every session T3 Code issued to Nami, including ones from earlier connections.
        guard let data = try? await runCommand(["auth", "session", "list", "--json"]),
              let json = try? JSONSerialization.jsonObject(with: data) else { return }
        let sessions = (json as? [[String: Any]]) ?? ((json as? [String: Any])?["sessions"] as? [[String: Any]]) ?? []
        for session in sessions where session["subject"] as? String == "mcp-client"
            && (session["client"] as? [String: Any])?["label"] as? String == Self.clientName {
            if let id = session["sessionId"] as? String { _ = try? await runCommand(["auth", "session", "revoke", id]) }
        }
    }

    // MARK: Tools

    public func projects() async throws -> [CommandProject] {
        var projects: [CommandProject] = []
        var cursor: Int? = 0
        while let current = cursor {
            let page = try await call("t3_project_list", ["limit": 100, "cursor": current], as: ProjectPage.self)
            let usable = page.projects.filter { $0.deletedAt == nil && !$0.workspaceRoot.hasSuffix("/.t3/scratch") }
            projects += usable.map { CommandProject(id: $0.id, title: $0.title) }
            projectsWithDefaultModel.formUnion(usable.filter { $0.defaultModelSelection != nil }.map(\.id))
            cursor = page.nextCursor
        }
        return projects
    }

    public func recentThreads(in projects: [CommandProject], limit: Int) async throws -> [CommandThread] {
        var threads: [(thread: CommandThread, updated: String, model: ModelSelection?)] = []
        for project in projects {
            let page = try await call("t3_thread_list", ["projectId": project.id, "limit": 6, "includeSubagents": false], as: ThreadPage.self)
            threads += page.threads.map {
                (CommandThread(id: $0.threadId, title: $0.title, projectID: project.id, projectTitle: project.title, status: $0.status ?? ""),
                 $0.updatedAt ?? "", $0.selection)
            }
            lastModels[project.id] = page.threads.lazy.compactMap(\.selection).first ?? lastModels[project.id]
        }
        // ISO 8601 times in one format sort as text.
        let sorted = threads.sorted { $0.updated > $1.updated }
        latestModel = sorted.lazy.compactMap(\.model).first ?? latestModel
        return Array(sorted.prefix(limit).map(\.thread))
    }

    public func searchThreads(_ query: String, projectID: String?) async throws -> [CommandThread] {
        var arguments: [String: Any] = ["query": query, "limit": 8]
        if let projectID { arguments["projectId"] = projectID }
        return try await call("t3_thread_search", arguments, as: SearchResult.self).matches.map {
            CommandThread(id: $0.threadId, title: $0.title, projectID: $0.projectId ?? "", projectTitle: "")
        }
    }

    public func launch(projectID: String, title: String, message: String?) async throws -> String {
        var arguments: [String: Any] = ["projectId": projectID, "title": title]
        if let message { arguments["message"] = message }
        if !projectsWithDefaultModel.contains(projectID) {
            // Outside a thread T3 Code has no model to inherit, so use the one last used in the project.
            let selection = try await modelSelection(for: projectID)
            arguments["modelSelection"] = ["instanceId": selection.instanceId, "model": selection.model]
        }
        return try await call("t3_thread_launch", arguments, as: Launched.self).threadId
    }

    private func modelSelection(for projectID: String) async throws -> ModelSelection {
        if let known = lastModels[projectID] { return known }
        let page = try await call("t3_thread_list", ["projectId": projectID, "limit": 5, "includeSubagents": false], as: ThreadPage.self)
        if let selection = page.threads.lazy.compactMap(\.selection).first ?? latestModel { return selection }
        throw T3CodeError.failed("Start one task in T3 Code yourself first, so Nami knows which agent to use.")
    }

    public func regenerateTitle(_ threadID: String) async throws {
        _ = try await call("t3_thread_update", ["threadId": threadID, "action": "regenerate_title"], as: Ignored.self)
    }

    public func send(_ message: String, to threadID: String) async throws {
        _ = try await call("t3_thread_send", ["threadId": threadID, "message": message, "mode": "auto"], as: Ignored.self)
    }

    public func interrupt(_ threadID: String) async throws {
        _ = try await call("t3_thread_interrupt", ["threadId": threadID], as: Ignored.self)
    }

    public func link(to threadID: String, prompt: String?) async throws -> URL {
        if environmentID == nil {
            environmentID = try await call("t3_environment_read", [:], as: Environment.self).environmentId
        }
        return try Self.threadLink(environment: environmentID!, thread: threadID, prompt: prompt)
    }

    /// `t3code://threads/<environment>/<thread>`. T3 Code reads `prompt` like a browser
    /// form, so a literal `+` must be escaped or it becomes a space.
    static func threadLink(environment: String, thread: String, prompt: String?) throws -> URL {
        var components = URLComponents()
        components.scheme = "t3code"
        components.host = "threads"
        components.path = "/\(environment)/\(thread)"
        if let prompt, !prompt.isEmpty {
            components.queryItems = [URLQueryItem(name: "prompt", value: prompt)]
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw T3CodeError.failed("Could not build a T3 Code link.") }
        return url
    }

    // MARK: MCP

    private func call<Result: Decodable>(_ tool: String, _ arguments: [String: Any], as type: Result.Type) async throws -> Result {
        var retried = false
        while true {
            do {
                try await openSession()
                return try await callOnce(tool, arguments, as: type)
            } catch T3CodeError.sessionExpired where !retried {
                session = nil
            } catch T3CodeError.unauthorized where !retried && !UserDefaults.standard.bool(forKey: Self.disconnectedKey) {
                // Expired or revoked: sign in again, as the user already allowed.
                session = nil
                try await connect()
            }
            retried = true
        }
    }

    private func openSession() async throws {
        guard session == nil else { return }
        if credential == nil { credential = try? credentials.load() }
        if credential.map({ $0.expiresAt < .now.addingTimeInterval(3600) }) ?? true {
            guard !UserDefaults.standard.bool(forKey: Self.disconnectedKey) else { throw T3CodeError.disconnected }
            try await connect()
        }
        origin = try serverOrigin()
        let (_, response) = try await rpc(["jsonrpc": "2.0", "id": nextID(), "method": "initialize", "params": [
            "protocolVersion": "2025-06-18", "capabilities": [String: Any](),
            "clientInfo": ["name": Self.clientName, "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"],
        ]])
        guard let id = response.value(forHTTPHeaderField: "Mcp-Session-Id") else { throw T3CodeError.failed("T3 Code did not start a session.") }
        session = id
        _ = try await rpc(["jsonrpc": "2.0", "method": "notifications/initialized"])
    }

    private func callOnce<Result: Decodable>(_ tool: String, _ arguments: [String: Any], as type: Result.Type) async throws -> Result {
        let (data, _) = try await rpc(["jsonrpc": "2.0", "id": nextID(), "method": "tools/call",
                                       "params": ["name": tool, "arguments": arguments]])
        let envelope = try JSONDecoder().decode(Envelope<Result>.self, from: Self.jsonBody(data))
        if let error = envelope.error { throw T3CodeError.failed(error.message) }
        guard let result = envelope.result else { throw T3CodeError.failed("T3 Code sent an empty answer to \(tool).") }
        if result.isError == true {
            let text = result.content?.compactMap(\.text).joined(separator: "\n") ?? ""
            let message = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["message"] as? String
            throw T3CodeError.failed(message ?? (text.isEmpty ? "\(tool) failed." : text))
        }
        guard let content = result.structuredContent ?? (Ignored() as? Result) else {
            throw T3CodeError.failed("T3 Code sent an unexpected answer to \(tool).")
        }
        return content
    }

    private func rpc(_ body: [String: Any]) async throws -> (Data, HTTPURLResponse) {
        guard let origin, let credential else { throw T3CodeError.disconnected }
        var request = URLRequest(url: origin.appendingPathComponent("mcp"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(credential.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("2025-06-18", forHTTPHeaderField: "MCP-Protocol-Version")
        if let session { request.setValue(session, forHTTPHeaderField: "Mcp-Session-Id") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await Self.transfer(request)
        switch response.statusCode {
        case 200..<300: return (data, response)
        case 401, 403: throw T3CodeError.unauthorized
        case 404 where session != nil: throw T3CodeError.sessionExpired
        default: throw T3CodeError.failed("T3 Code answered \(response.statusCode): \(String(decoding: data.prefix(300), as: UTF8.self))")
        }
    }

    /// Streamable HTTP may answer as server-sent events; the JSON is the last `data:` line.
    static func jsonBody(_ data: Data) -> Data {
        let text = String(decoding: data, as: UTF8.self)
        guard !text.trimmingCharacters(in: .whitespaces).hasPrefix("{"),
              let line = text.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("data:") }) else { return data }
        return Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)
    }

    private func postJSON<Result: Decodable>(_ url: URL, _ body: [String: Any], as type: Result.Type) async throws -> Result {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try JSONDecoder().decode(type, from: try await send(request))
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await Self.transfer(request)
        guard (200..<300).contains(response.statusCode) else {
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let message = json?["error_description"] as? String ?? json?["message"] as? String
            throw T3CodeError.failed(message ?? "T3 Code refused Nami's sign-in (\(response.statusCode)).")
        }
        return data
    }

    private static func transfer(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw T3CodeError.notRunning }
            return (data, http)
        } catch let error as URLError where [.cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .timedOut].contains(error.code) {
            throw T3CodeError.notRunning
        }
    }

    private func nextID() -> Int { requestID += 1; return requestID }

    /// T3 Code writes where it listens each time it starts.
    private func serverOrigin() throws -> URL {
        guard let data = try? Data(contentsOf: installation.runtime),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let origin = (json["origin"] as? String).flatMap(URL.init(string:)) else { throw T3CodeError.notRunning }
        return origin
    }

    private func runCommand(_ arguments: [String]) async throws -> Data {
        let command = installation.command
        guard FileManager.default.isExecutableFile(atPath: command.path) else { throw T3CodeError.notInstalled }
        return try await Task.detached {
            let process = Process()
            process.executableURL = command
            process.arguments = arguments
            // Errors go to a file so a chatty command can never block on a full pipe.
            let errorURL = FileManager.default.temporaryDirectory.appendingPathComponent("nami-t3-\(UUID().uuidString).log")
            FileManager.default.createFile(atPath: errorURL.path, contents: nil)
            defer { try? FileManager.default.removeItem(at: errorURL) }
            let errors = try FileHandle(forWritingTo: errorURL)
            defer { try? errors.close() }
            let output = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = errors
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let message = (try? String(contentsOf: errorURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw T3CodeError.failed(message.isEmpty ? "The t3 command failed (\(process.terminationStatus))." : message)
            }
            return data
        }.value
    }

    private static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URLEncoded
    }

    // MARK: Wire formats

    private struct Registration: Decodable { var client_id: String }
    private struct Pairing: Decodable { var credential: String }
    private struct Approval: Decodable { var redirectTo: String }
    private struct TokenResult: Decodable { var access_token: String; var expires_in: Double }
    private struct Envelope<Result: Decodable>: Decodable {
        struct ToolResult: Decodable {
            struct Content: Decodable { var text: String? }
            var structuredContent: Result?
            var isError: Bool?
            var content: [Content]?
        }
        struct RPCError: Decodable { var message: String }
        var result: ToolResult?
        var error: RPCError?
    }
    private struct Ignored: Decodable {}
    private struct Environment: Decodable { var environmentId: String }
    private struct Launched: Decodable { var threadId: String }
    private struct ModelSelection: Sendable { var instanceId: String; var model: String }
    /// Only its presence matters, so its shape is not decoded.
    private struct Present: Decodable {}
    private struct ProjectPage: Decodable {
        struct Project: Decodable {
            var id: String; var title: String; var workspaceRoot: String; var deletedAt: String?
            var defaultModelSelection: Present?
        }
        var projects: [Project]
        var nextCursor: Int?
    }
    private struct ThreadPage: Decodable {
        struct Thread: Decodable {
            var threadId: String; var title: String; var status: String?; var updatedAt: String?
            var providerInstanceId: String?; var model: String?
            var selection: ModelSelection? { providerInstanceId.flatMap { instance in model.map { ModelSelection(instanceId: instance, model: $0) } } }
        }
        var threads: [Thread]
    }
    private struct SearchResult: Decodable {
        struct Match: Decodable { var threadId: String; var projectId: String?; var title: String }
        var matches: [Match]
    }
}

private extension Data {
    var base64URLEncoded: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
