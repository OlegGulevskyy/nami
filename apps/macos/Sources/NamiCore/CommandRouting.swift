import Foundation

/// A local language model that answers chat messages. Calls that share a `cache`
/// reuse their longest common prompt prefix, so a warmed context is not read twice.
public protocol ChatModel: Sendable {
    /// Reads `messages` ahead of time so a later reply that starts the same way is quick.
    func warm(_ messages: [ModelPromptMessage], cache: String) async throws
    /// `draft` is text the reply is likely to copy; it only speeds generation up.
    func reply(to messages: [ModelPromptMessage], copying draft: String, maxTokens: Int, cache: String) async throws -> String
}

/// A T3 Code project the command center can start work in.
public struct CommandProject: Sendable, Equatable, Hashable {
    public var id: String
    public var title: String
    public init(id: String, title: String) { self.id = id; self.title = title }
}

/// A T3 Code thread, which the user calls a task.
public struct CommandThread: Sendable, Equatable {
    public var id: String
    public var title: String
    public var projectID: String
    public var projectTitle: String
    /// T3 Code's run status, such as `running` or `completed`. Empty when unknown.
    public var status: String
    public init(id: String, title: String, projectID: String, projectTitle: String, status: String = "") {
        self.id = id; self.title = title; self.projectID = projectID; self.projectTitle = projectTitle; self.status = status
    }
}

/// Everything the router may refer to besides the command itself.
public struct CommandContext: Sendable, Equatable {
    public var projects: [CommandProject]
    /// Most recently updated first.
    public var threads: [CommandThread]
    public var actions: [VoiceAction]
    public init(projects: [CommandProject] = [], threads: [CommandThread] = [], actions: [VoiceAction] = []) {
        self.projects = projects; self.threads = threads; self.actions = actions
    }
}

/// An existing task the user referred to: a recent thread the router named, or keywords to search for.
public struct ThreadReference: Sendable, Equatable {
    public var thread: CommandThread?
    public var topic: String
    /// Narrows the search when the user named the task's project.
    public var project: CommandProject?
    public init(thread: CommandThread?, topic: String, project: CommandProject? = nil) {
        self.thread = thread; self.topic = topic; self.project = project
    }
}

/// Where a command goes. The model only chooses; the user's own words are what the agent receives.
public enum CommandIntent: Sendable, Equatable {
    case startTask(project: CommandProject?, send: Bool)
    case openThread(ThreadReference)
    case reply(ThreadReference)
    case stopThread(ThreadReference)
    case runAction(VoiceAction)
    case unknown
}

public enum CommandRoutingError: Error, LocalizedError, Equatable {
    case unreadable(String)
    public var errorDescription: String? { "The model's answer could not be read." }
}

/// Turns a spoken command into one intent with a single local model call. The model only
/// routes: it picks names from the context and never writes text for anyone to read.
/// The prompt keeps the context before the command so it can be read while the user speaks.
public enum CommandRouter {
    public static let cache = "command-router"
    public static let maxOutputTokens = 120

    public static let systemPrompt = """
    You route spoken commands for Nami, a voice assistant on the user's Mac. The command comes from speech recognition, so names may be misheard or split, such as "Naomi" for nami or "excel add in" for gpt-for-excel-word. The user may speak English or Russian.

    T3 Code is the app where the user runs coding agents. Each agent conversation is a task, and each task belongs to a project.

    Answer with exactly one JSON object and nothing else. Choose one intent:

    - "start_task": new work for a coding agent in a project, however it is phrased ("create a task", "ask the agent in nami to…", "in the users API, add…"). Fields: "project", "send".
    - "open_thread": show an existing task, including asking how it is going, whether it finished, or what it found. Fields: "project", "thread", "topic".
    - "reply": tell an existing task something, such as an extra instruction or an answer. Only when the user names an existing task ("tell the upside down text task…", "ask the agent in the voice task to…"). Fields: "project", "thread", "topic".
    - "stop_thread": stop or cancel an existing task that is working. Fields: "project", "thread", "topic".
    - "run_action": do one of the ACTIONS. Fields: "action".
    - "unrelated": the command is not about tasks, projects, or ACTIONS at all, such as the weather or ordinary dictation. No fields.

    A command that mentions a task, thread, or agent is never "unrelated", even when no listed task or action matches.

    Fields:
    - "project": a name copied exactly from PROJECTS, the closest match to what was said, or null when no project was named.
    - "send": true, unless the user says they will add something first (screenshots, files, more details), asks to wait or hold off, or asks for a draft. Then false.
    - "thread": a title copied exactly from RECENT TASKS when that task is clearly the one meant, otherwise null. Most tasks are older and not listed; for them "thread" is null and "topic" finds them.
    - "topic": 1 to 4 English keywords naming the task's subject, as they would appear in its title. Never what to tell the task, and no filler words.
    - "action": a name copied exactly from ACTIONS.

    Examples, for a context where PROJECTS has nami and gpt-users-api, RECENT TASKS has "Fix Upside-Down Text on First Render [nami, running]", and ACTIONS has "open daily call":

    COMMAND: New task in the users API: log failed logins. I'll attach the stack trace.
    {"intent": "start_task", "project": "gpt-users-api", "send": false}

    COMMAND: Ask the agent in nami to make the history page load faster.
    {"intent": "start_task", "project": "nami", "send": true}

    COMMAND: Did the upside down text fix finish?
    {"intent": "open_thread", "project": null, "thread": "Fix Upside-Down Text on First Render", "topic": "upside down text"}

    COMMAND: How is the billing migration going?
    {"intent": "open_thread", "project": null, "thread": null, "topic": "billing migration"}

    COMMAND: Tell the upside down text task to add a test as well.
    {"intent": "reply", "project": null, "thread": "Fix Upside-Down Text on First Render", "topic": "upside down text"}

    COMMAND: Open the billing migration task.
    {"intent": "open_thread", "project": null, "thread": null, "topic": "billing migration"}

    COMMAND: Ask the agent in the billing migration task to skip the old invoices.
    {"intent": "reply", "project": null, "thread": null, "topic": "billing migration"}

    COMMAND: Stop the upside down text task.
    {"intent": "stop_thread", "project": null, "thread": "Fix Upside-Down Text on First Render", "topic": "upside down text"}

    COMMAND: Go to the daily.
    {"intent": "run_action", "action": "open daily call"}
    """

    /// Routes with one call, and a second, narrower one only when the model calls a command
    /// about a task unrelated: it does that for tasks it cannot find among the recent ones.
    public static func route(_ command: String, context: CommandContext, model: any ChatModel) async throws -> CommandIntent {
        let output = try await model.reply(to: messages(context, command: command), copying: command,
                                           maxTokens: maxOutputTokens, cache: cache)
        let intent = try decode(output, context: context)
        guard intent == .unknown, mentionsTask(command) else { return intent }
        let retry = try await model.reply(to: taskMessages(command: command), copying: command, maxTokens: 60, cache: taskCache)
        return (try? decode(retry, context: context)) ?? intent
    }

    public static let taskCache = "command-router-task"
    static let taskPrompt = """
    The user spoke a command about one of their existing coding-agent tasks in T3 Code. Answer with exactly one JSON object and nothing else:
    {"intent": "open_thread" or "reply" or "stop_thread", "topic": "1 to 4 English keywords naming the task's subject, as they would appear in its title"}

    - "reply": the user tells or asks the task to do something.
    - "stop_thread": the user wants the task stopped or cancelled.
    - "open_thread": anything else, such as showing the task or asking how it is going.

    COMMAND: Open the Notion export task.
    {"intent": "open_thread", "topic": "notion export"}

    COMMAND: Tell the billing migration task to skip the old invoices.
    {"intent": "reply", "topic": "billing migration"}
    """

    /// The narrower prompt. With an empty command it is the prefix to warm.
    public static func taskMessages(command: String) -> [ModelPromptMessage] {
        [ModelPromptMessage(role: "system", content: taskPrompt), ModelPromptMessage(role: "user", content: "COMMAND: " + command)]
    }

    /// Words for a task in English and Russian, such as "task", "thread", "агент", or "задачу".
    static func mentionsTask(_ command: String) -> Bool {
        command.lowercased().split { !$0.isLetter }.contains { word in
            ["task", "tasks", "thread", "threads", "agent", "agents"].contains(word)
                || ["задач", "таск", "тред", "агент"].contains { word.hasPrefix($0) }
        }
    }

    /// The full prompt. With an empty command it is the prefix to warm while the user speaks.
    public static func messages(_ context: CommandContext, command: String) -> [ModelPromptMessage] {
        var lines = ["PROJECTS: " + context.projects.map(\.title).joined(separator: ", "), "", "RECENT TASKS:"]
        lines += context.threads.map { "- \($0.title) [\([$0.projectTitle, $0.status].filter { !$0.isEmpty }.joined(separator: ", "))]" }
        lines += ["", "ACTIONS:"]
        lines += context.actions.filter(\.isValid).map { action in
            "- \(action.title) (\(action.steps.map(\.summary).joined(separator: "; ")))"
        }
        lines += ["", "COMMAND: " + command]
        return [ModelPromptMessage(role: "system", content: systemPrompt),
                ModelPromptMessage(role: "user", content: lines.joined(separator: "\n"))]
    }

    /// Reads the first JSON object in `output` and checks every name against `context`.
    /// Names the model invented are dropped, so they can never reach T3 Code.
    public static func decode(_ output: String, context: CommandContext) throws -> CommandIntent {
        guard let object = firstJSONObject(in: output) else { throw CommandRoutingError.unreadable(output) }
        func text(_ key: String) -> String {
            switch object[key] {
            case let value as String: value.trimmingCharacters(in: .whitespacesAndNewlines)
            case let values as [Any]: values.compactMap { $0 as? String }.joined(separator: " ")
            default: ""
            }
        }
        let project = project(named: text("project"), in: context.projects)
        func reference() -> ThreadReference {
            let topic = text("topic"), named = text("thread")
            let thread = context.threads.first { $0.title.caseInsensitiveCompare(named) == .orderedSame }
            // A small model sometimes names an unrelated recent task when the real one is older.
            // Keep its choice only when the title shares a keyword with the topic and the project fits.
            let fits = thread.map {
                (topic.isEmpty || !CommandSearch.keywords($0.title).isDisjoint(with: CommandSearch.keywords(topic)))
                    && (project == nil || project?.id == $0.projectID)
            }
            return ThreadReference(thread: fits == true ? thread : nil, topic: topic.isEmpty ? named : topic, project: project)
        }
        switch text("intent") {
        case "start_task":
            let send: Bool = switch object["send"] {
            case let value as Bool: value
            case let value as String: value.lowercased() != "false"
            default: true
            }
            return .startTask(project: project, send: send)
        // Older prompts asked for progress separately; it now opens the task too.
        case "open_thread", "check_progress": return .openThread(reference())
        case "reply": return .reply(reference())
        case "stop_thread": return .stopThread(reference())
        case "run_action":
            let named = text("action")
            let action = context.actions.first { action in
                action.isValid && action.spokenPhrases.contains { $0.caseInsensitiveCompare(named) == .orderedSame }
            }
            return action.map(CommandIntent.runAction) ?? .unknown
        case "unrelated", "unknown": return .unknown
        default: throw CommandRoutingError.unreadable(output)
        }
    }

    /// A placeholder until T3 Code titles the thread: the first sentence, cut at a word.
    public static func provisionalTitle(_ command: String) -> String {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let sentence = text.split(whereSeparator: { ".!?\n".contains($0) }).first.map(String.init) ?? text
        guard sentence.count > 60 else { return sentence.isEmpty ? "New task" : sentence }
        let cut = sentence.prefix(60)
        return String(cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)]) + "…"
    }

    /// Exact, then case-insensitive, then ignoring punctuation and spaces ("gpt users api").
    static func project(named name: String, in projects: [CommandProject]) -> CommandProject? {
        guard !name.isEmpty else { return nil }
        func folded(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        return projects.first { $0.title == name }
            ?? projects.first { $0.title.caseInsensitiveCompare(name) == .orderedSame }
            ?? projects.first { folded($0.title) == folded(name) }
    }

    /// Skips reasoning or prose around the answer, and braces inside strings.
    static func firstJSONObject(in text: String) -> [String: Any]? {
        let characters = Array(text)
        var start = characters.firstIndex(of: "{")
        while let first = start {
            var depth = 0, inString = false, escaped = false
            for index in first..<characters.count {
                let character = characters[index]
                if inString {
                    if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                    continue
                }
                if character == "\"" { inString = true } else if character == "{" { depth += 1 } else if character == "}" {
                    depth -= 1
                    guard depth == 0 else { continue }
                    let candidate = String(characters[first...index])
                    if let object = try? JSONSerialization.jsonObject(with: Data(candidate.utf8)) as? [String: Any] { return object }
                    break
                }
            }
            start = characters[(first + 1)...].firstIndex(of: "{")
        }
        return nil
    }
}

/// T3 Code's thread search needs every word to match, so a spoken topic is
/// searched as a whole first and then word by word.
public enum CommandSearch {
    private static let ignored: Set<String> = ["the", "a", "an", "and", "or", "of", "for", "to", "in", "on", "about", "with",
                                               "task", "tasks", "thread", "threads", "thing", "work", "fix", "add"]

    /// Lowercased stems of the words that identify a task, so "Emails" matches "email"
    /// and "monitoring" matches "Monitor". Short and common words are left out.
    public static func keywords(_ text: String) -> Set<String> {
        Set(stems(text))
    }

    /// The queries to try, most specific first. T3 Code matches parts of words, so stems find both forms.
    public static func queries(for topic: String) -> [String] {
        var seen = Set<String>()
        let words = stems(topic).filter { seen.insert($0).inserted }
        let whole = words.joined(separator: " ")
        return whole.isEmpty ? [] : [whole] + (words.count > 1 ? words : [])
    }

    private static func stems(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).compactMap { word in
            guard word.count >= 3 || word.allSatisfy(\.isNumber) || word == "t3", !ignored.contains(word) else { return nil }
            if word.count > 5 && word.hasSuffix("ing") { return String(word.dropLast(3)) }
            if word.count > 4 && word.hasSuffix("ed") { return String(word.dropLast(2)) }
            if word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") { return String(word.dropLast()) }
            return word
        }
    }

    /// A recent thread whose title has every keyword of the topic wins, newest first, since
    /// people mostly ask about what they are working on. Otherwise T3 Code is searched in the
    /// named project, then everywhere, as people misremember where a task lives.
    /// `search` takes a query and an optional project ID.
    public static func find(topic: String, projectID: String?, recent: [CommandThread],
                            search: @Sendable (String, String?) async throws -> [CommandThread]) async throws -> CommandThread? {
        let wanted = keywords(topic)
        guard !wanted.isEmpty else { return nil }
        if let thread = recent.first(where: { (projectID == nil || $0.projectID == projectID) && wanted.isSubset(of: keywords($0.title)) }) {
            return thread
        }
        let queries = queries(for: topic)
        guard let whole = queries.first else { return nil }
        // A match only in some message, even in the named project, loses to a title match anywhere.
        var mentioned: CommandThread?
        for scope in projectID == nil ? [nil] : [projectID, nil] {
            var results = [whole: try await search(whole, scope)]
            if results[whole]!.isEmpty {
                for query in queries.dropFirst() { results[query] = try await search(query, scope) }
            }
            if let thread = best(topic: topic, results: results) { return thread }
            mentioned = mentioned ?? results[whole]?.first
        }
        return mentioned
    }

    /// The first match for the whole topic whose title shares a keyword with it, in T3 Code's
    /// order. Otherwise the thread found by the most single words, again only with a fitting
    /// title; one common word somewhere in a conversation is not enough.
    public static func best(topic: String, results: [String: [CommandThread]]) -> CommandThread? {
        let queries = queries(for: topic)
        let wanted = keywords(topic)
        if let whole = queries.first,
           let titled = results[whole]?.first(where: { !keywords($0.title).isDisjoint(with: wanted) }) { return titled }
        var scores: [String: (thread: CommandThread, score: Int, order: Int)] = [:]
        var order = 0
        for query in queries.dropFirst() {
            for thread in results[query] ?? [] {
                // At least half the topic, so one shared word like "excel" is not enough.
                let overlap = keywords(thread.title).intersection(wanted).count
                guard overlap > 0, overlap * 2 >= wanted.count else { continue }
                order += 1
                scores[thread.id] = (thread, (scores[thread.id]?.score ?? overlap) + 1, scores[thread.id]?.order ?? order)
            }
        }
        return scores.values.max { $0.score == $1.score ? $0.order > $1.order : $0.score < $1.score }?.thread
    }
}
