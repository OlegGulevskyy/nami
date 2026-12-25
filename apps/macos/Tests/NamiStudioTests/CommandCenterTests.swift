import Foundation
import Testing
import NamiCore
@testable import NamiStudio

/// Records what the command center asked T3 Code to do. Nothing leaves the test.
actor FakeT3Code: T3CodeAccess {
    static let nami = CommandProject(id: "p-nami", title: "nami")
    static let upsideDown = CommandThread(id: "t-1", title: "Fix Upside-Down Text on First Render", projectID: "p-nami",
                                          projectTitle: "nami", status: "running")
    private(set) var launched: [(project: String, title: String, message: String?)] = []
    private(set) var sent: [(thread: String, message: String)] = []
    private(set) var interrupted: [String] = []
    private(set) var retitled: [String] = []

    func isConnected() async -> Bool { true }
    func connect() async throws {}
    func disconnect() async throws {}
    func projects() async throws -> [CommandProject] { [Self.nami] }
    func recentThreads(in projects: [CommandProject], limit: Int) async throws -> [CommandThread] { [Self.upsideDown] }
    func searchThreads(_ query: String, projectID: String?) async throws -> [CommandThread] { [] }
    func regenerateTitle(_ threadID: String) async throws { retitled.append(threadID) }
    func launch(projectID: String, title: String, message: String?) async throws -> String {
        launched.append((projectID, title, message))
        return "t-new"
    }
    func send(_ message: String, to threadID: String) async throws { sent.append((threadID, message)) }
    func interrupt(_ threadID: String) async throws { interrupted.append(threadID) }
    func link(to threadID: String, prompt: String?) async throws -> URL {
        try T3CodeClient.threadLink(environment: "env", thread: threadID, prompt: prompt)
    }
}

/// Answers with canned outputs in order, as the local model would.
actor FakeChatModel: ChatModel {
    private var answers: [String]
    private(set) var warmed: [[ModelPromptMessage]] = []
    private(set) var asked: [(messages: [ModelPromptMessage], draft: String, cache: String)] = []

    init(_ answers: [String]) { self.answers = answers }
    func warm(_ messages: [ModelPromptMessage], cache: String) async throws { warmed.append(messages) }
    func reply(to messages: [ModelPromptMessage], copying draft: String, maxTokens: Int, cache: String) async throws -> String {
        asked.append((messages, draft, cache))
        return answers.isEmpty ? "" : answers.removeFirst()
    }
}

@MainActor private func commandCenter(_ t3: FakeT3Code, _ model: FakeChatModel, opened: @escaping @MainActor (URL) -> Void = { _ in },
                                      ran: @escaping @MainActor (ActionStep) -> Void = { _ in }) -> CommandCenter {
    CommandCenter(services: CommandServices(t3: t3, model: model, openURL: opened), localModel: { nil }, runStep: { ran($0) })
}

@Test @MainActor func aTaskIsSentStraightAwayUnlessTheUserWillAddMore() async throws {
    let t3 = FakeT3Code()
    let model = FakeChatModel([
        #"{"intent": "start_task", "project": "nami", "send": true}"#,
        #"{"intent": "start_task", "project": "nami", "send": false}"#,
    ])
    var opened: [URL] = []
    let center = commandCenter(t3, model, opened: { opened.append($0) })

    center.prepare(actions: [])
    let spoken = "New task for nami: fix the crash when the mic disconnects."
    #expect(await center.run(spoken, actions: []) == "Started a task in nami")
    #expect(center.card?.buttons == [.open(threadID: "t-new"), .stop(threadID: "t-new")])
    // The context was read ahead with the same prompt.
    let prefix = await model.warmed.first?[1].content ?? "-"
    #expect(await model.asked[0].messages[1].content.hasPrefix(prefix))

    center.prepare(actions: [])
    let draft = "New task in nami: add a filter to history + search. Wait, I'll add screenshots."
    #expect(await center.run(draft, actions: []) == "Drafted a task in nami")
    // The agent gets exactly what was said; T3 Code titles the sent task itself.
    let launched = await t3.launched
    #expect(launched.map(\.message) == [spoken, nil])
    #expect(launched.map(\.title) == ["New task for nami: fix the crash when the mic disconnects", "New task in nami: add a filter to history + search"])
    try await Task.sleep(for: .milliseconds(20))
    #expect(await t3.retitled == ["t-new"])
    // A literal plus must survive T3 Code's form-style decoding.
    #expect(opened == [URL(string: "t3code://threads/env/t-new?prompt=New%20task%20in%20nami:%20add%20a%20filter%20to%20history%20%2B%20search.%20Wait,%20I'll%20add%20screenshots.")!])

    center.press(.stop(threadID: "t-new"))
    try await Task.sleep(for: .milliseconds(50))
    #expect(await t3.interrupted == ["t-new"])
}

@Test @MainActor func askingHowATaskIsGoingOpensIt() async throws {
    let model = FakeChatModel([
        #"{"intent": "open_thread", "thread": "Fix Upside-Down Text on First Render", "topic": "upside down text"}"#,
        #"{"intent": "open_thread", "thread": null, "topic": "billing migration"}"#,
    ])
    var opened: [URL] = []
    let center = commandCenter(FakeT3Code(), model, opened: { opened.append($0) })
    center.prepare(actions: [])
    #expect(await center.run("Как там задача про перевернутый текст?", actions: []) == "Opened “Fix Upside-Down Text on First Render”")
    #expect(opened == [URL(string: "t3code://threads/env/t-1")!])
    // Only one model call: routing. Nothing is summarized.
    #expect(await model.asked.count == 1)
    center.prepare(actions: [])
    #expect(await center.run("How is the billing migration going?", actions: []) == "No task found about “billing migration”")
    #expect(center.card?.title == "No task found" && center.card?.detail.contains("billing migration") == true)
}

@Test @MainActor func repliesActionsAndUnknownCommandsNeverStartTasks() async throws {
    let t3 = FakeT3Code()
    let daily = VoiceAction(phrases: "open daily call", steps: [ActionStep(kind: .openURL, target: "meet.example.com/daily")])
    let model = FakeChatModel([
        #"{"intent": "reply", "thread": "Fix Upside-Down Text on First Render", "topic": "upside down"}"#,
        #"{"intent": "run_action", "action": "open daily call"}"#,
        #"{"intent": "unknown"}"#,
        "not json",
    ])
    var ran: [ActionStep] = []
    let center = commandCenter(t3, model, ran: { ran.append($0) })
    let commands = ["Tell the upside down task to add a regression test.", "Open the daily call.", "What's the weather?", "Hmm."]
    for command in commands {
        center.prepare(actions: [daily])
        _ = await center.run(command, actions: [daily])
        if command == "What's the weather?" { #expect(center.card?.detail == "Heard: “What's the weather?”") }
    }
    let sent = await t3.sent
    #expect(sent.map(\.thread) == ["t-1"] && sent.map(\.message) == [commands[0]])
    // Links are normalized as they are for spoken actions.
    #expect(ran.map(\.target) == ["https://meet.example.com/daily"])
    #expect(await t3.launched.isEmpty)
    #expect(center.card?.title == "Couldn't understand that command.")
}

@Test @MainActor func incompleteCommandsNeverStartATask() async throws {
    let center = CommandCenter(services: .unavailable, localModel: { nil }, runStep: { _ in })
    _ = await center.run("New task in nami: fix it.", actions: [])
    #expect(center.card?.tone == .problem)
    let t3 = FakeT3Code()
    let model = FakeChatModel([#"{"intent": "start_task", "project": null, "send": true}"#])
    let withModel = commandCenter(t3, model)
    withModel.prepare(actions: [])
    #expect(await withModel.run("New task: fix it.", actions: []) == "Asked which project")
    _ = await withModel.run("   ", actions: [])
    #expect(withModel.card?.tone == .info)
    #expect(await t3.launched.isEmpty)
}

@Test func cardsGrowWithTheirTextInsteadOfCuttingItOff() {
    let short = RecordingIndicatorView.size(card: CommandCard(tone: .done, title: "Opened “Fix crash”"))
    let long = RecordingIndicatorView.size(card: CommandCard(tone: .info, title: "No task found",
        detail: "Nothing matched “excel onboarding welcome emails for microsoft users” in gpt-for-excel-word. Try words from its title."))
    #expect(short.height < long.height)
    let twoDetailLines: CGFloat = 100
    #expect(long.height >= twoDetailLines)
}

@Test func threadLinksAndStreamedAnswersAreRead() throws {
    #expect(try T3CodeClient.threadLink(environment: "e", thread: "t", prompt: nil).absoluteString == "t3code://threads/e/t")
    let streamed = Data("event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":1}\n\n".utf8)
    #expect(String(decoding: T3CodeClient.jsonBody(streamed), as: UTF8.self) == #"{"jsonrpc":"2.0","id":1}"#)
    let plain = Data(#"{"jsonrpc":"2.0"}"#.utf8)
    #expect(T3CodeClient.jsonBody(plain) == plain)
}
