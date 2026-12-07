import Foundation
import NamiCore
import Observation

/// The message on the translation panel, its versions and the Groq request on its way.
@MainActor @Observable
public final class TranslateController {
    public private(set) var state = TranslationState()
    public private(set) var notice: String?
    public private(set) var runID: UUID?
    @ObservationIgnored var translator = GroqTranslator()
    @ObservationIgnored var noticeDuration: Duration = .seconds(2.5)
    /// A first translation arrived: (translation, original, target, recording).
    @ObservationIgnored var onFirstTranslation: ((String, String, String, UUID?) -> Void)?
    @ObservationIgnored private let apiKey: @Sendable () async -> String?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    init(apiKey: @escaping @Sendable () async -> String?) {
        self.apiKey = apiKey
    }

    public var isOpen: Bool { state.session != nil }
    public var isTranslating: Bool { state.isTranslating }
    public var hasTranslation: Bool { state.session?.current != nil }
    var acceptsInstruction: Bool { hasTranslation && !state.isTranslating }

    func begin(original: String, source: String, target: String, runID: UUID) {
        notice = nil
        self.runID = runID
        send(state.begin(original: original, source: source, target: target))
    }

    public func adjust(_ request: TranslationRequest) {
        guard !state.isTranslating else { return }
        send(state.ask(request))
    }

    public func retry() {
        guard !state.isTranslating else { return }
        send(state.retry())
    }

    func retarget(_ language: String) {
        guard !state.isTranslating else { return }
        send(state.retarget(language))
    }

    func instruct(_ words: String) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isOpen, !state.isTranslating else { return }
        guard !words.isEmpty else { state.fail("Didn't catch that. Try again."); return }
        send(state.ask(.spoken(words)))
    }

    public func goBack() { state.goBack() }
    public func goForward() { state.goForward() }
    public func showOriginal(_ original: Bool) { state.showsOriginal = original }

    /// Esc: stops a rewrite on its way, otherwise lets the message go.
    public func dismiss() {
        if state.isTranslating && hasTranslation {
            work?.cancel()
            work = nil
            state.stop()
        } else {
            close()
        }
    }

    public func close() {
        work?.cancel()
        work = nil
        state.clear()
        runID = nil
    }

    func showNotice(_ text: String) {
        noticeTask?.cancel()
        notice = text
        let duration = noticeDuration
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    func warm() {
        let translator = translator, apiKey = apiKey
        Task.detached(priority: .utility) {
            guard let key = await apiKey() else { return }
            await translator.warm(apiKey: key)
        }
    }

    private func send(_ ticket: TranslationState.Ticket?) {
        guard let ticket else { return }
        work?.cancel()
        let translator = translator, apiKey = apiKey, runID = runID
        work = Task { [weak self] in
            do {
                guard let key = await apiKey() else { throw TranslationFailure.noKey }
                let result = try await translator.translate(ticket.session, ticket.request, apiKey: key)
                guard let self, !Task.isCancelled else { return }
                if self.state.receive(result.text, for: ticket), ticket.request == .first {
                    self.onFirstTranslation?(result.text, ticket.session.original, ticket.session.target, runID)
                }
            } catch {
                guard let self, !Task.isCancelled, !(error is CancellationError) else { return }
                self.state.fail(error.localizedDescription, for: ticket)
            }
        }
    }
}
