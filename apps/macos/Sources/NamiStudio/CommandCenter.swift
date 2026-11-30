import AppKit
import Foundation
import NamiCore
import Observation

/// Live integrations for the command center. Tests pass fakes; the defaults do nothing.
public struct CommandServices {
    public var t3: (any T3CodeAccess)?
    /// Replaces the local Qwen 3 4B model, for tests.
    public var model: (any ChatModel)?
    /// Off by default so tests never load a real model that happens to be installed.
    public var usesLocalModel: Bool
    public var openURL: @MainActor (URL) -> Void

    public init(t3: (any T3CodeAccess)?, model: (any ChatModel)? = nil, usesLocalModel: Bool = false,
                openURL: @escaping @MainActor (URL) -> Void) {
        self.t3 = t3; self.model = model; self.usesLocalModel = usesLocalModel; self.openURL = openURL
    }

    public static var unavailable: Self { Self(t3: nil, openURL: { _ in }) }
    public static func system() -> Self {
        Self(t3: T3CodeClient(), usesLocalModel: true, openURL: { NSWorkspace.shared.open($0) })
    }
}

/// What the indicator shows once a command has finished.
public struct CommandCard: Identifiable, Equatable, Sendable {
    public enum Tone: Sendable { case done, info, problem }
    public enum Button: Hashable, Sendable {
        case open(threadID: String), stop(threadID: String)
        public var title: String {
            switch self {
            case .open: "Open in T3 Code"
            case .stop: "Stop"
            }
        }
    }
    public let id = UUID()
    public var tone: Tone
    public var title: String
    public var detail: String = ""
    public var buttons: [Button] = []
    /// The card hides itself after this long.
    public var seconds: Double = 6

    public init(tone: Tone, title: String, detail: String = "", buttons: [Button] = [], seconds: Double = 6) {
        self.tone = tone; self.title = title; self.detail = detail; self.buttons = buttons; self.seconds = seconds
    }
}

/// Carries out spoken commands with the local model: starting, checking, opening, and
/// messaging T3 Code tasks, and running the user's actions.
@MainActor @Observable
public final class CommandCenter {
    /// Shown by the indicator while a command is being worked on.
    public private(set) var activity: String?
    public private(set) var card: CommandCard?
    public private(set) var t3Connected: Bool?
    public private(set) var t3Problem: String?
    public private(set) var connecting = false

    struct Prepared: Sendable {
        var context: CommandContext
        var t3Problem: String?
    }

    @ObservationIgnored private let services: CommandServices
    @ObservationIgnored private let localModel: @MainActor () -> (any ChatModel)?
    @ObservationIgnored private let runStep: ActionStepRunner
    @ObservationIgnored private var preparation: Task<Prepared, Never>?
    @ObservationIgnored private var cardTimer: Task<Void, Never>?

    init(services: CommandServices, localModel: @escaping @MainActor () -> (any ChatModel)?, runStep: @escaping ActionStepRunner) {
        self.services = services
        self.localModel = localModel
        self.runStep = runStep
    }

    var model: (any ChatModel)? { services.model ?? (services.usesLocalModel ? localModel() : nil) }
    var isAvailable: Bool { services.t3 != nil || services.model != nil || services.usesLocalModel }

    /// Runs while the command is spoken: fetches T3 Code's projects and recent tasks,
    /// then has the model read them, so only the command is left to read afterwards.
    func prepare(actions: [VoiceAction]) {
        dismissCard()
        preparation?.cancel()
        let t3 = services.t3, model = self.model
        preparation = Task {
            var prepared = Prepared(context: CommandContext(actions: actions.filter(\.isValid)))
            if let t3 {
                do {
                    prepared.context.projects = try await t3.projects()
                    prepared.context.threads = try await t3.recentThreads(in: prepared.context.projects, limit: 30)
                } catch { prepared.t3Problem = error.localizedDescription }
            }
            try? await model?.warm(CommandRouter.messages(prepared.context, command: ""), cache: CommandRouter.cache)
            try? await model?.warm(CommandRouter.taskMessages(command: ""), cache: CommandRouter.taskCache)
            return prepared
        }
    }

    /// Routes and carries out one command. Returns a short line for the recording's history.
    func run(_ command: String, actions: [VoiceAction]) async -> String {
        defer { activity = nil }
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return show(CommandCard(tone: .info, title: "I didn't catch a command.", seconds: 4)) }
        guard let model else {
            return show(CommandCard(tone: .problem, title: "Commands need Qwen 3 4B.",
                                    detail: "Download it in Settings › Shortcuts › Command center.", seconds: 8))
        }
        activity = "Understanding…"
        if preparation == nil { prepare(actions: actions) }
        let prepared = await preparation!.value
        preparation = nil
        let intent: CommandIntent
        do {
            intent = try await CommandRouter.route(command, context: prepared.context, model: model)
        } catch {
            return show(CommandCard(tone: .problem, title: "Couldn't understand that command.", detail: error.localizedDescription, seconds: 8))
        }
        do {
            return try await perform(intent, command: command, prepared: prepared)
        } catch {
            return show(CommandCard(tone: .problem, title: "That didn't work.", detail: error.localizedDescription, seconds: 10),
                        history: "Failed: \(error.localizedDescription)")
        }
    }

    /// The agent always gets the user's own words; it understands them better than any rewrite.
    private func perform(_ intent: CommandIntent, command: String, prepared: Prepared) async throws -> String {
        switch intent {
        case .startTask(let project, let send):
            let t3 = try requireT3(prepared)
            guard let project else {
                return show(CommandCard(tone: .info, title: "Which project is this for?",
                                        detail: "Name it in the command, like “new task in nami: …”.", seconds: 8), history: "Asked which project")
            }
            let title = CommandRouter.provisionalTitle(command)
            if send {
                activity = "Starting in \(project.title)…"
                let id = try await t3.launch(projectID: project.id, title: title, message: command)
                // T3 Code writes a proper title from the message; the provisional one stays if it can't.
                Task { try? await t3.regenerateTitle(id) }
                return show(CommandCard(tone: .done, title: "Started in \(project.title)", detail: command,
                                        buttons: [.open(threadID: id), .stop(threadID: id)], seconds: 8),
                            history: "Started a task in \(project.title)")
            }
            activity = "Preparing a draft in \(project.title)…"
            let id = try await t3.launch(projectID: project.id, title: title, message: nil)
            let link = try await t3.link(to: id, prompt: command)
            // Give T3 Code's window a moment to learn about the new thread before showing it.
            try? await Task.sleep(for: .milliseconds(300))
            services.openURL(link)
            return show(CommandCard(tone: .done, title: "Draft ready in \(project.title)",
                                    detail: "Add what you wanted, then press Return in T3 Code.", seconds: 5),
                        history: "Drafted a task in \(project.title)")

        case .openThread(let reference):
            let t3 = try requireT3(prepared)
            guard let thread = try await resolve(reference, prepared: prepared, t3: t3) else { return notFound(reference) }
            services.openURL(try await t3.link(to: thread.id, prompt: nil))
            return show(CommandCard(tone: .done, title: "Opened “\(thread.title)”", seconds: 3), history: "Opened “\(thread.title)”")

        case .reply(let reference):
            let t3 = try requireT3(prepared)
            guard let thread = try await resolve(reference, prepared: prepared, t3: t3) else { return notFound(reference) }
            activity = "Sending to “\(thread.title)”…"
            try await t3.send(command, to: thread.id)
            return show(CommandCard(tone: .done, title: "Sent to “\(thread.title)”", detail: command,
                                    buttons: [.open(threadID: thread.id)], seconds: 8), history: "Sent to “\(thread.title)”")

        case .stopThread(let reference):
            let t3 = try requireT3(prepared)
            guard let thread = try await resolve(reference, prepared: prepared, t3: t3) else { return notFound(reference) }
            activity = "Stopping “\(thread.title)”…"
            try await t3.interrupt(thread.id)
            return show(CommandCard(tone: .done, title: "Stopped “\(thread.title)”", buttons: [.open(threadID: thread.id)], seconds: 6),
                        history: "Stopped “\(thread.title)”")

        case .runAction(let action):
            activity = "Running “\(action.title)”…"
            // Matching its own phrase fills placeholders and normalizes links, as dictation would.
            let steps = action.spokenPhrases.first.flatMap { ActionLibrary(actions: [action]).match($0)?.steps } ?? action.steps
            for step in steps { try await runStep(step) }
            return show(CommandCard(tone: .done, title: "Ran “\(action.title)”", seconds: 3), history: "Ran action “\(action.title)”")

        case .unknown:
            return show(CommandCard(tone: .info, title: "Not sure what to do with that.", detail: "Heard: “\(command)”", seconds: 8),
                        history: "Not a command")
        }
    }

    /// A recent task the router named, else the best T3 Code search match for its topic.
    private func resolve(_ reference: ThreadReference, prepared: Prepared, t3: any T3CodeAccess) async throws -> CommandThread? {
        if let thread = reference.thread { return thread }
        activity = "Looking for “\(reference.topic)”…"
        guard var thread = try await CommandSearch.find(topic: reference.topic, projectID: reference.project?.id,
                                                        recent: prepared.context.threads,
                                                        search: { try await t3.searchThreads($0, projectID: $1) }) else { return nil }
        thread.projectTitle = prepared.context.projects.first { $0.id == thread.projectID }?.title ?? ""
        return thread
    }

    private func notFound(_ reference: ThreadReference) -> String {
        show(CommandCard(tone: .info, title: "No task found",
                         detail: "Nothing matched “\(reference.topic)”\(reference.project.map { " in \($0.title)" } ?? ""). Try words from its title.",
                         seconds: 8), history: "No task found about “\(reference.topic)”")
    }

    private func requireT3(_ prepared: Prepared) throws -> any T3CodeAccess {
        guard let t3 = services.t3 else { throw StudioError.message("T3 Code is unavailable here.") }
        if let problem = prepared.t3Problem { throw StudioError.message(problem) }
        return t3
    }

    // MARK: Card

    @discardableResult
    private func show(_ card: CommandCard, history: String? = nil) -> String {
        self.card = card
        cardTimer?.cancel()
        let id = card.id
        cardTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(card.seconds))
            guard !Task.isCancelled, let self, self.card?.id == id else { return }
            self.card = nil
        }
        return history ?? card.title
    }

    public func dismissCard() {
        cardTimer?.cancel()
        card = nil
    }

    public func press(_ button: CommandCard.Button) {
        guard let t3 = services.t3 else { return }
        switch button {
        case .open(let id):
            dismissCard()
            Task {
                do { services.openURL(try await t3.link(to: id, prompt: nil)) }
                catch { show(CommandCard(tone: .problem, title: "Couldn't open the task.", detail: error.localizedDescription)) }
            }
        case .stop(let id):
            dismissCard()
            Task {
                do {
                    try await t3.interrupt(id)
                    show(CommandCard(tone: .info, title: "Stopped the task.", seconds: 3))
                } catch { show(CommandCard(tone: .problem, title: "Couldn't stop the task.", detail: error.localizedDescription)) }
            }
        }
    }

    // MARK: Connection

    public func refreshConnection() {
        guard let t3 = services.t3 else { t3Connected = nil; return }
        Task { t3Connected = await t3.isConnected() }
    }

    public func connectT3Code() { changeConnection { try await $0.connect() } }
    public func disconnectT3Code() { changeConnection { try await $0.disconnect() } }

    private func changeConnection(_ change: @escaping (any T3CodeAccess) async throws -> Void) {
        guard let t3 = services.t3, !connecting else { return }
        connecting = true
        t3Problem = nil
        Task {
            do { try await change(t3) } catch { t3Problem = error.localizedDescription }
            t3Connected = await t3.isConnected()
            connecting = false
        }
    }
}
