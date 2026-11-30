import Foundation
import NamiCore
import NamiMLXCleanup

/// Developer checks for the command center against the real model and T3 Code.
/// Routing and search only read; nothing is started, sent, or opened.
public enum CommandLabCLI {
    public static let usage = """
    nami-lab command route "<command>"...   Route commands; thread intents also search T3 Code.
    nami-lab command eval <cases.json>      Route each case and compare with its "expect" object.

    Cases: [{"command": "…", "expect": {"intent": "start_task", "project": "nami", "send": false,
            "thread": "part of a title" or null, "topic": "keyword", "action": "open excel repo"}}]
    """

    public static func run(_ arguments: [String]) async throws -> String {
        guard let mode = arguments.first, ["route", "eval"].contains(mode), arguments.count > 1 else { return usage }
        let model = QwenTextProcessor(model: .qwen4)
        let t3 = T3CodeClient(credentials: .file(FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Nami/lab-t3-credential.json")))
        var context = CommandContext(actions: (try? ActionStore().load().actions) ?? [])
        var lines: [String] = []
        var started = ContinuousClock.now
        context.projects = try await t3.projects()
        context.threads = try await t3.recentThreads(in: context.projects, limit: 30)
        lines.append("context: \(context.projects.count) projects, \(context.threads.count) recent tasks, \(context.actions.count) actions in \(seconds(since: started))")
        started = .now
        try await model.warm(CommandRouter.messages(context, command: ""), cache: CommandRouter.cache)
        try await model.warm(CommandRouter.taskMessages(command: ""), cache: CommandRouter.taskCache)
        lines.append("load and read context: \(seconds(since: started))")

        let cases: [Case] = mode == "route"
            ? arguments.dropFirst().map { Case(command: $0, expect: nil) }
            : try JSONDecoder().decode([Case].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
        var failures = 0
        for (index, item) in cases.enumerated() {
            started = .now
            let intent = try? await CommandRouter.route(item.command, context: context, model: model)
            let routed = seconds(since: started)
            var resolved = "", thread = intent?.reference?.thread
            if let reference = intent?.reference, reference.thread == nil {
                thread = try await CommandSearch.find(topic: reference.topic, projectID: reference.project?.id,
                                                      recent: context.threads, search: { try await t3.searchThreads($0, projectID: $1) })
                resolved = " → found: \(thread?.title ?? "nothing")"
            }
            let problems = item.expect.map { check(intent, thread: thread, against: $0) } ?? []
            failures += problems.isEmpty ? 0 : 1
            lines.append(String(format: "[%2d] %@ %@ :: %@", index, problems.isEmpty ? "ok  " : "FAIL", routed, item.command))
            lines.append("      \(intent.map(describe) ?? "unreadable")\(resolved)")
            if !problems.isEmpty { lines.append("      problems: \(problems.joined(separator: "; "))") }
        }
        if mode == "eval" { lines.append("\(failures) of \(cases.count) failed") }
        return lines.joined(separator: "\n")
    }

    private struct Case: Decodable {
        var command: String
        var expect: Expect?
    }

    private struct Expect: Decodable {
        var intent: String
        var project: String??
        var send: Bool?
        var thread: String??
        var topic: String?
        var action: String?
    }

    /// `thread` is the one Nami would act on: the router's pick, else the search result.
    private static func check(_ intent: CommandIntent?, thread: CommandThread?, against expect: Expect) -> [String] {
        guard let intent else { return ["unreadable"] }
        var problems: [String] = []
        if intent.name != expect.intent { problems.append("intent \(intent.name)") }
        if case .startTask(let project, let send) = intent {
            if let wanted = expect.project, project?.title != wanted { problems.append("project \(project?.title ?? "nil")") }
            if let wanted = expect.send, send != wanted { problems.append("send \(send)") }
        }
        if let reference = intent.reference {
            switch expect.thread {
            case .some(.some(let part)) where thread?.title.localizedCaseInsensitiveContains(part) != true:
                problems.append("thread \(thread?.title ?? "nil")")
            case .some(.none) where thread != nil: problems.append("thread \(thread!.title), expected none")
            default: break
            }
            if let topic = expect.topic, !reference.topic.localizedCaseInsensitiveContains(topic) { problems.append("topic \(reference.topic)") }
        }
        if let wanted = expect.action, case .runAction(let action) = intent, action.title != wanted { problems.append("action \(action.title)") }
        return problems
    }

    private static func describe(_ intent: CommandIntent) -> String {
        switch intent {
        case .startTask(let project, let send): "start_task project=\(project?.title ?? "nil") send=\(send)"
        case .openThread(let reference): "open_thread \(describe(reference))"
        case .reply(let reference): "reply \(describe(reference))"
        case .stopThread(let reference): "stop_thread \(describe(reference))"
        case .runAction(let action): "run_action “\(action.title)”"
        case .unknown: "unknown"
        }
    }

    private static func describe(_ reference: ThreadReference) -> String {
        "thread=\(reference.thread.map { "“\($0.title)”" } ?? "nil") topic=“\(reference.topic)”"
            + (reference.project.map { " project=\($0.title)" } ?? "")
    }

    private static func seconds(since start: ContinuousClock.Instant) -> String {
        let duration = start.duration(to: .now).components
        return String(format: "%.2fs", Double(duration.seconds) + Double(duration.attoseconds) / 1e18)
    }
}

private extension CommandIntent {
    var name: String {
        switch self {
        case .startTask: "start_task"
        case .openThread: "open_thread"
        case .reply: "reply"
        case .stopThread: "stop_thread"
        case .runAction: "run_action"
        case .unknown: "unknown"
        }
    }

    var reference: ThreadReference? {
        switch self {
        case .openThread(let reference), .reply(let reference), .stopThread(let reference): reference
        default: nil
        }
    }
}

extension T3CodeCredentialStore {
    /// For developer tools, which must not share the app's Keychain item.
    static func file(_ url: URL) -> Self {
        Self(load: {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try JSONDecoder().decode(T3CodeCredential.self, from: data)
        }, save: { credential in
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(credential).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }, delete: { try? FileManager.default.removeItem(at: url) })
    }
}
