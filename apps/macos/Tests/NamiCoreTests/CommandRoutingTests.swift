import Foundation
import Testing
@testable import NamiCore

private let nami = CommandProject(id: "p-nami", title: "nami")
private let usersAPI = CommandProject(id: "p-users", title: "gpt-users-api")
private let upsideDown = CommandThread(id: "t-1", title: "Fix Upside-Down Text on First Render", projectID: "p-nami", projectTitle: "nami", status: "running")
private let voice = CommandThread(id: "t-2", title: "Launch T3 Code Tasks by Voice", projectID: "p-nami", projectTitle: "nami", status: "running")
private let training = CommandThread(id: "t-3", title: "Training a Voice Model from Recordings", projectID: "p-nami", projectTitle: "nami")
private let daily = VoiceAction(phrases: "open daily call, go to daily", steps: [ActionStep(kind: .openURL, target: "https://meet.example.com/daily")])
private let context = CommandContext(projects: [nami, usersAPI], threads: [voice, upsideDown, training], actions: [daily])

@Test func promptKeepsTheContextBeforeTheCommandSoItCanBeReadAhead() {
    let prefix = CommandRouter.messages(context, command: "")
    let full = CommandRouter.messages(context, command: "How's the upside down fix?")
    #expect(prefix[0] == full[0])
    #expect(full[1].content.hasPrefix(prefix[1].content))
    #expect(full[1].content.hasSuffix("COMMAND: How's the upside down fix?"))
    #expect(prefix[1].content.contains("PROJECTS: nami, gpt-users-api"))
    #expect(prefix[1].content.contains("- Fix Upside-Down Text on First Render [nami, running]"))
    #expect(prefix[1].content.contains("- open daily call (Open https://meet.example.com/daily)"))
}

@Test func startTaskResolvesMisspokenProjectsAndDraftRequests() throws {
    let intent = try CommandRouter.decode(#"{"intent": "start_task", "project": "GPT Users API", "send": "false"}"#, context: context)
    #expect(intent == .startTask(project: usersAPI, send: false))
    #expect(try CommandRouter.decode(#"{"intent": "start_task", "project": "nami"}"#, context: context) == .startTask(project: nami, send: true))
}

@Test func inventedProjectsNeverReachT3Code() throws {
    let intent = try CommandRouter.decode(#"{"intent": "start_task", "project": "billing", "send": true}"#, context: context)
    #expect(intent == .startTask(project: nil, send: true))
}

@Test func provisionalTitlesUseTheFirstSentenceCutAtAWord() {
    #expect(CommandRouter.provisionalTitle("New task for nami. Fix the crash.") == "New task for nami")
    #expect(CommandRouter.provisionalTitle("Let's make the history page show command center runs separately and add a filter")
            == "Let's make the history page show command center runs…")
    #expect(CommandRouter.provisionalTitle("  ") == "New task")
}

@Test func aNamedRecentThreadIsKeptOnlyWhenItFitsTheTopicAndProject() throws {
    let fitting = try CommandRouter.decode(#"{"intent": "open_thread", "thread": "fix upside-down text on first render", "topic": "upside down text"}"#, context: context)
    #expect(fitting == .openThread(ThreadReference(thread: upsideDown, topic: "upside down text")))
    // The small model sometimes names an unrelated recent task when the real one is older.
    let unrelated = try CommandRouter.decode(#"{"intent": "check_progress", "thread": "Fix Upside-Down Text on First Render", "topic": "excel welcome emails"}"#, context: context)
    #expect(unrelated == .openThread(ThreadReference(thread: nil, topic: "excel welcome emails")))
    let otherProject = try CommandRouter.decode(#"{"intent": "open_thread", "project": "gpt-users-api", "thread": "Fix Upside-Down Text on First Render", "topic": "upside down"}"#, context: context)
    #expect(otherProject == .openThread(ThreadReference(thread: nil, topic: "upside down", project: usersAPI)))
    let invented = try CommandRouter.decode(#"{"intent": "reply", "thread": "excel onboarding emails", "topic": ["excel", "onboarding"]}"#, context: context)
    #expect(invented == .reply(ThreadReference(thread: nil, topic: "excel onboarding")))
}

@Test func actionsAreMatchedByAnyOfTheirPhrases() throws {
    #expect(try CommandRouter.decode(#"{"intent": "run_action", "action": "Go to daily"}"#, context: context) == .runAction(daily))
    #expect(try CommandRouter.decode(#"{"intent": "run_action", "action": "open excel repo"}"#, context: context) == .unknown)
}

@Test func theAnswerIsFoundAroundProseAndBracesInStrings() throws {
    let output = """
        Sure! Here is the routing:
        ```json
        {"intent": "open_thread", "thread": null, "topic": "use {braces} and \\"quotes\\""}
        ```
        """
    #expect(try CommandRouter.decode(output, context: context) == .openThread(ThreadReference(thread: nil, topic: #"use {braces} and "quotes""#)))
    #expect(throws: CommandRoutingError.self) { try CommandRouter.decode("I am not sure.", context: context) }
    #expect(throws: CommandRoutingError.self) { try CommandRouter.decode(#"{"intent": "dance"}"#, context: context) }
}

@Test func keywordsIgnoreFillerAndWordForms() {
    #expect(CommandSearch.keywords("The Excel welcome emails task") == ["excel", "welcome", "email"])
    #expect(CommandSearch.keywords("Monitoring T3 code") == ["monitor", "t3", "code"])
    #expect(CommandSearch.queries(for: "excel welcome emails") == ["excel welcome email", "excel", "welcome", "email"])
    #expect(CommandSearch.queries(for: "the task") == [])
}

private actor SearchLog {
    var calls: [(String, String?)] = []
    func record(_ query: String, _ project: String?) { calls.append((query, project)) }
}

@Test func findPrefersRecentThreadsThatCoverTheWholeTopic() async throws {
    let log = SearchLog()
    let found = try await CommandSearch.find(topic: "voice", projectID: nil, recent: context.threads) { query, project in
        await log.record(query, project); return [training]
    }
    // Both recent voice threads match; the most recently updated one is meant.
    #expect(found == voice)
    #expect(await log.calls.isEmpty)
}

@Test func findSearchesTheNamedProjectThenEverywhere() async throws {
    let log = SearchLog()
    let welcome = CommandThread(id: "t-9", title: "Enable Excel Word Welcome Emails", projectID: "p-users", projectTitle: "")
    let found = try await CommandSearch.find(topic: "excel welcome emails", projectID: "p-nami", recent: context.threads) { query, project in
        await log.record(query, project)
        return project == nil && query == "excel welcome email" ? [welcome] : []
    }
    #expect(found == welcome)
    let calls = await log.calls
    #expect(calls.first! == ("excel welcome email", "p-nami"))
    #expect(calls.last! == ("excel welcome email", nil))
}

@Test func wordByWordMatchesNeedTheTopicInTheTitle() {
    let stray = CommandThread(id: "t-7", title: "Explore User Prompt Library Feature", projectID: "p", projectTitle: "")
    let bounce = CommandThread(id: "t-8", title: "Monitor Brevo Email Bounce Rates", projectID: "p", projectTitle: "")
    #expect(CommandSearch.best(topic: "onboarding emails", results: ["onboard email": [], "onboard": [], "email": [stray]]) == nil)
    #expect(CommandSearch.best(topic: "brevo bounce monitoring", results: ["brevo bounce monitor": [], "brevo": [stray, bounce], "bounce": [bounce]]) == bounce)
}

private actor ScriptedModel: ChatModel {
    private var answers: [String]
    private(set) var caches: [String] = []
    init(_ answers: [String]) { self.answers = answers }
    func warm(_ messages: [ModelPromptMessage], cache: String) async throws {}
    func reply(to messages: [ModelPromptMessage], copying draft: String, maxTokens: Int, cache: String) async throws -> String {
        caches.append(cache)
        return answers.removeFirst()
    }
}

@Test func aTaskTheModelCannotPlaceIsAskedAboutAgainNarrowly() async throws {
    // The small model calls tasks it cannot find among the recent ones unrelated.
    let model = ScriptedModel([#"{"intent": "unrelated"}"#, #"{"intent": "open_thread", "topic": "brevo"}"#])
    let intent = try await CommandRouter.route("Open the Brevo task.", context: context, model: model)
    #expect(intent == .openThread(ThreadReference(thread: nil, topic: "brevo")))
    #expect(await model.caches == [CommandRouter.cache, CommandRouter.taskCache])

    let russian = ScriptedModel([#"{"intent": "unrelated"}"#, #"{"intent": "stop_thread", "topic": "brevo"}"#])
    #expect(try await CommandRouter.route("Останови задачу про Brevo", context: context, model: russian)
            == .stopThread(ThreadReference(thread: nil, topic: "brevo")))

    let weather = ScriptedModel([#"{"intent": "unrelated"}"#])
    #expect(try await CommandRouter.route("What's the weather like?", context: context, model: weather) == .unknown)
    #expect(await weather.caches == [CommandRouter.cache])
}
