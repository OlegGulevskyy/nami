import AppKit
import NamiCore
import KeyboardShortcuts
import SwiftUI
import UniformTypeIdentifiers

public struct StudioView: View {
    public static let windowID = "studio"
    @Bindable var session: StudioSession
    /// `dictate` is the main screen; every other page is a section of the Settings sheet over it.
    public enum Page: String, CaseIterable, Sendable {
        case dictate = "Dictate", model = "Models", vocabulary = "Vocabulary", snippets = "Snippets", actions = "Actions"
        case settings = "Settings", shortcuts = "Shortcuts", labs = "Labs"

        var symbol: String {
            switch self {
            case .dictate: "mic"
            case .model: "cpu"
            case .vocabulary: "character.book.closed"
            case .snippets: "curlybraces"
            case .actions: "bolt"
            case .settings: "gearshape"
            case .shortcuts: "keyboard"
            case .labs: "flask"
            }
        }

        /// On the rail above its divider; Settings sits below it.
        static let rail: [Page] = [.model, .vocabulary, .snippets, .actions]
        /// Listed down the left of the Settings sheet, ⌘1 to ⌘6 from the top.
        static let sheetSections: [Page] = [.settings, .model, .vocabulary, .snippets, .actions, .shortcuts]

        static func sheetSections(labs: Bool) -> [Page] { sheetSections + (labs ? [.labs] : []) }

        var shortcutNumber: Int? { Page.sheetSections(labs: true).firstIndex(of: self).map { $0 + 1 } }
        var shortcutLabel: String? { shortcutNumber.map { "⌘\($0)" } }

        static func section(forShortcut number: Int, labs: Bool = false) -> Page? {
            let sections = sheetSections(labs: labs)
            return sections.indices.contains(number - 1) ? sections[number - 1] : nil
        }

        var railTitle: String { settingsPage?.rawValue ?? rawValue }

        var settingsPage: StudioSettingsView.Page? {
            switch self {
            case .dictate, .model, .vocabulary, .snippets, .actions, .labs: nil
            case .settings: .general
            case .shortcuts: .shortcuts
            }
        }
    }

    @Binding private var page: Page
    @State private var stage = StageModel()
    @State private var searchVisible = false
    @State private var query = ""
    @State private var shortcut = KeyboardShortcuts.getShortcut(for: .toggleRecording)
    @FocusState private var searchFocused: Bool
    @State private var builtPages: Set<Page> = []
    @State private var runPendingDeletion: RecordingRun.ID?
    @State private var commandHeld = false
    /// Each section's ⌘ number, shown once ⌘ alone has been held for a moment.
    @State private var showKeys = false
    /// False while the window is closed. SwiftUI keeps a closed window's views and goes on
    /// updating them, and on macOS 27 selectable text created then draws upside down once the
    /// window reopens. History is built only while the window is open, so transcripts dictated
    /// into other apps in the meantime are laid out when it reopens.
    @State private var windowOpen = true
    @Environment(\.stageStill) private var snapshot

    public init(session: StudioSession, page: Binding<Page>) {
        self.session = session
        _page = page
    }

    public var body: some View {
        GeometryReader { geometry in
            studio(size: geometry.size)
        }
        .frame(minWidth: 760, minHeight: 600)
        .onAppear { windowOpen = true }
        .onDisappear { windowOpen = false }
        .onChange(of: session.settings.appearance, initial: true) { NSApp.appearance = session.settings.appearance.nsAppearance }
        .background(StudioWindowChrome()).ignoresSafeArea(.container, edges: .top)
    }

    private var sheetOpen: Bool { page != .dictate }
    private var labs: Bool { session.settings.labsEnabled }

    private func studio(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            main(size: size)
                .disabled(sheetOpen)
                .accessibilityHidden(sheetOpen)
            GhostRail(page: $page, showKeys: showKeys && !sheetOpen, labs: labs)
                .padding(.leading, 12)
                .frame(maxHeight: .infinity)
                .accessibilityHidden(sheetOpen)
            SettingsSheet(page: $page, showKeys: showKeys && sheetOpen, labs: labs) { sheetPages }
                .allowsHitTesting(sheetOpen)
                .accessibilityHidden(!sheetOpen)
                .zIndex(2)
            StudioKeys(spaceRecords: !sheetOpen && !session.permissions.needsSetup && stage.menu == nil,
                       sheetOpen: sheetOpen, labs: labs, record: session.toggleRecording, escape: escape,
                       open: { page = $0 }, commandHeld: { commandHeld = $0 })
                .frame(width: 0, height: 0)
        }
        .frame(width: size.width, height: size.height)
        .font(.geist(14)).foregroundStyle(StudioStyle.ink)
        .background(StudioStyle.paper).tint(StudioStyle.accent)
        .onChange(of: page, initial: true) { builtPages.insert(page) }
        .onChange(of: labs) { if !labs && page == .labs { page = .settings } }
        // A hidden page must not keep typing focus.
        .onChange(of: page) { NSApp.keyWindow?.makeFirstResponder(nil) }
        .onChange(of: session.runs.first?.id) { old, new in landed(old: old, new: new) }
        .task {
            // Build the sheet's pages one at a time while idle, so even a first visit is instant.
            for item in Page.sheetSections(labs: labs) {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                builtPages.insert(item)
            }
        }
        .task {
            recheckPermissions()
            // Keep the gate current even when System Settings stays in front.
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                let neededSetup = session.permissions.needsSetup
                session.refreshPermissions()
                session.refreshSnippetsIfChanged()
                session.refreshActionsIfChanged()
                if neededSetup && !session.permissions.needsSetup { session.modifierShortcut.refresh() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            shortcut = KeyboardShortcuts.getShortcut(for: .toggleRecording)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            session.refreshInput()
            recheckPermissions()
            shortcut = KeyboardShortcuts.getShortcut(for: .toggleRecording)
        }
        .onExitCommand(perform: escape)
        .task(id: commandHeld) {
            guard commandHeld else { showKeys = false; return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            showKeys = true
        }
    }

    private func escape() {
        if stage.menu != nil { stage.menu = nil }
        else if sheetOpen { page = .dictate }
        else if searchVisible { closeSearch() }
        else { session.cancel() }
    }

    /// Pages stay built and are only hidden, so switching sections does
    /// not rebuild and re-measure a whole page each time.
    private var sheetPages: some View {
        ZStack {
            ForEach(Page.sheetSections(labs: labs).filter { $0 == page || builtPages.contains($0) }, id: \.self) { item in
                let visible = item == page
                pageContent(item)
                    .opacity(visible ? 1 : 0)
                    .allowsHitTesting(visible)
                    .accessibilityHidden(!visible)
                    // Also turns off a hidden page's keyboard shortcuts and focus.
                    .disabled(!visible)
                    .environment(\.studioPageVisible, visible)
                    .zIndex(visible ? 1 : 0)
            }
        }
    }

    @ViewBuilder private func pageContent(_ item: Page) -> some View {
        switch item {
        case .model: ModelsView(session: session)
        case .vocabulary: VocabularyView(session: session)
        case .snippets: SnippetsView(session: session)
        case .actions: ActionsView(session: session)
        case .settings, .shortcuts: StudioSettingsView(session: session, page: item.settingsPage ?? .general)
        case .labs: LabsView(session: session)
        case .dictate: EmptyView()
        }
    }

    @ViewBuilder private func main(size: CGSize) -> some View {
        if windowOpen {
            ZStack(alignment: .topLeading) {
                history(size: size)
                DictateStage(session: session, stage: stage, size: size, shortcut: shortcutLabel,
                             paused: sheetOpen || session.permissions.needsSetup) { notices }
            }
            .disabled(session.permissions.needsSetup)
            .allowsHitTesting(!session.permissions.needsSetup)
            .accessibilityHidden(session.permissions.needsSetup)
            .overlay {
                if session.permissions.needsSetup {
                    ZStack {
                        StudioStyle.paper.opacity(0.9).contentShape(Rectangle()).onTapGesture {}
                        PermissionSetupView(permissions: session.permissions, recheck: recheckPermissions)
                    }
                }
            }
        }
    }

    private func recheckPermissions() {
        session.refreshPermissions()
        session.modifierShortcut.refresh()
    }

    /// What the pill's key box shows.
    private var shortcutLabel: String? {
        session.modifierShortcut.enabled ? "⌥⌘ ×2" : shortcut?.description
    }

    /// A new transcript scrolls the history up under the header and flashes in.
    private func landed(old: RecordingRun.ID?, new: RecordingRun.ID?) {
        guard let new, new != old, let run = session.runs.first, Date().timeIntervalSince(run.date) < 600,
              old.map { old in session.runs.dropFirst().first?.id == old } ?? (session.runs.count == 1) else { return }
        stage.fresh = new
        let range = stage.historyScroll.map { Double($0.frame.height) - StageLayout.peek - StageLayout.compact } ?? 0
        if !searchVisible && stage.offset < range + 400 { stage.scroll(to: .history) }
    }

    @ViewBuilder private var notices: some View {
        VStack(spacing: 10) {
            if let error = session.errorMessage {
                ErrorLine(message: error) {
                    Button(action: session.dismissError) { Image(systemName: "xmark") }
                        .buttonStyle(.studioIcon).accessibilityLabel("Dismiss error").help("Dismiss")
                }
            }
            if session.modifierShortcut.enabled && !session.modifierShortcut.isListening && !snapshot {
                ErrorLine(message: "Keyboard recording needs Input Monitoring. If Nami is already enabled there, switch it off and back on, then quit and reopen Nami.") {
                    Button("Open Settings…", action: session.modifierShortcut.requestPermission)
                        .buttonStyle(.studioSecondary)
                        .accessibilityLabel("Open Input Monitoring settings")
                }
            }
            if let prompt = session.selectedPrompt {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Reading prompt · \(prompt.id)")
                        .font(.geistMono(11, .medium)).textCase(.uppercase).foregroundStyle(StudioStyle.quiet)
                    Text(prompt.reference).font(.geist(15)).textSelection(.enabled)
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(StudioStyle.soft, in: RoundedRectangle(cornerRadius: StudioStyle.cardRadius))
                .overlay(RoundedRectangle(cornerRadius: StudioStyle.cardRadius).strokeBorder(StudioStyle.line))
            }
        }
        .background(StudioStyle.paper)
    }

    /// Searches the entire history; the timeline pages only what it lays out.
    private var filteredRuns: [RecordingRun] {
        query.isEmpty ? session.runs : session.runs.filter { $0.transcript.localizedStandardContains(query) }
    }

    private func history(size: CGSize) -> some View {
        let filteredRuns = filteredRuns
        let fresh = stage.fresh
        return RecordingHistoryTimeline(runs: filteredRuns, size: size, stage: stage) {
            historyHeader(empty: filteredRuns.isEmpty, count: filteredRuns.count)
        } row: { run in
            RecordingHistoryRow(session: session, run: run, fresh: fresh == run.id, pendingDeletion: $runPendingDeletion)
        }
        // One dialog for the history: a dialog per row was re-resolved for every row
        // whenever the page updated, including on every scrolled frame.
        .confirmationDialog("Delete this recording?", isPresented: Binding(
            get: { runPendingDeletion != nil }, set: { if !$0 { runPendingDeletion = nil } }
        ), titleVisibility: .visible, presenting: runPendingDeletion) { id in
            Button("Delete", role: .destructive) { session.deleteRun(id) }
        } message: { _ in
            Text("The transcript and its audio will be removed from history. This can’t be undone.")
        }
        .background {
            Button("", action: openSearch).keyboardShortcut("f", modifiers: .command).opacity(0)
            Button("", action: importAudio).keyboardShortcut("o", modifiers: .command).opacity(0)
                .disabled(session.phase.busy || session.permissions.needsSetup)
        }
    }

    /// Search and import sit on the history's first line; search opens a field in their place.
    @ViewBuilder private func historyHeader(empty: Bool, count: Int) -> some View {
        if searchVisible {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(StageStyle.muted)
                TextField("Search your words", text: $query)
                    .textFieldStyle(.plain).font(.geist(14)).focused($searchFocused).accessibilityLabel("Search transcripts")
                if !query.isEmpty {
                    Text("\(count)").font(.geistMono(12)).foregroundStyle(StageStyle.muted)
                        .accessibilityLabel("\(count) results")
                }
                Button(action: closeSearch) { Image(systemName: "xmark") }
                    .buttonStyle(.studioIcon).help("Close search (Esc)").accessibilityLabel("Close search")
            }
            .padding(.leading, 10).padding(.trailing, 2).frame(height: 34)
            .background(StageStyle.chip, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(StageStyle.chipBorder))
            .padding(.top, 18)
        } else {
            Color.clear.frame(height: 0)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 2) {
                        HistoryTool(symbol: "magnifyingglass", label: "Search transcripts", key: "⌘F", action: openSearch)
                        HistoryTool(symbol: "square.and.arrow.down", label: "Import audio", key: "⌘O", action: importAudio)
                            .disabled(session.phase.busy || session.permissions.needsSetup)
                    }
                    .padding(.top, 17)
                }
                .zIndex(1)
        }
        if empty {
            VStack(spacing: 10) {
                Text(query.isEmpty ? "No recordings yet" : "No matching transcripts")
                    .font(.geist(14)).foregroundStyle(StageStyle.muted)
                if !query.isEmpty {
                    Button("Clear search") { query = "" }.buttonStyle(.studioSecondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity).padding(.top, 56)
        }
    }

    private func openSearch() {
        if page != .dictate { page = .dictate }
        searchVisible = true
        stage.scroll(to: .history)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            searchFocused = true
        }
    }

    private func closeSearch() {
        query = ""
        searchVisible = false
    }

    private func importAudio() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]; panel.allowsMultipleSelection = false
        panel.message = "Choose a recording to transcribe."
        if panel.runModal() == .OK, let url = panel.url { session.transcribeFile(url) }
    }
}

private struct HistoryTool: View {
    let symbol: String
    let label: String
    let key: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13))
                .foregroundStyle(hovered && enabled ? StudioStyle.strong : StageStyle.muted)
                .frame(width: 28, height: 28)
                .background(hovered && enabled ? RailStyle.hover : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .onHover { hovered = $0 }
        .help("\(label) (\(key))")
        .accessibilityLabel(label)
    }
}

extension EnvironmentValues {
    /// False while StudioView keeps a visited page built but hidden.
    @Entry var studioPageVisible = true
}

extension View {
    /// `onAppear`/`onDisappear` for page content StudioView keeps alive while hidden:
    /// also runs when the page is shown or hidden again.
    func onStudioPageVisibility(appear: @escaping () -> Void, disappear: @escaping () -> Void = {}) -> some View {
        modifier(StudioPageVisibility(appear: appear, disappear: disappear))
    }
}

private struct StudioPageVisibility: ViewModifier {
    let appear: () -> Void
    let disappear: () -> Void
    @Environment(\.studioPageVisible) private var visible

    func body(content: Content) -> some View {
        content
            .onAppear { if visible { appear() } }
            .onDisappear { if visible { disappear() } }
            .onChange(of: visible) { _, visible in visible ? appear() : disappear() }
    }
}
