import AppKit
import NamiCore
import KeyboardShortcuts
import SwiftUI
import UniformTypeIdentifiers

public struct StudioView: View {
    @Bindable var session: StudioSession
    public enum Page: String, CaseIterable, Sendable {
        case dictate = "Dictate", model = "Models", vocabulary = "Vocabulary", snippets = "Snippets", actions = "Actions"
        case settings = "Settings", shortcuts = "Shortcuts"

        var symbol: String {
            switch self {
            case .dictate: "mic"
            case .model: "cpu"
            case .vocabulary: "character.book.closed"
            case .snippets: "curlybraces"
            case .actions: "bolt"
            case .settings: "gearshape"
            case .shortcuts: "keyboard"
            }
        }

        /// The main destinations, at the top of the sidebar.
        static let primary: [Page] = [.dictate, .model, .vocabulary, .snippets, .actions]
        /// Pinned to the bottom of the sidebar.
        static let secondary: [Page] = [.settings]
        /// Sections of Settings, switched in its header.
        static let settingsTabs: [Page] = [.settings, .shortcuts]

        /// Pressed with Command to switch pages from anywhere in the window.
        /// Settings opens with the app menu's ⌘, instead.
        var shortcutKey: Character? {
            switch self {
            case .dictate: "1"
            case .model: "2"
            case .vocabulary: "3"
            case .snippets: "4"
            case .actions: "5"
            case .settings, .shortcuts: nil
            }
        }

        var shortcutLabel: String? {
            if self == .settings { return "⌘," }
            return shortcutKey.map { "⌘\($0)" }
        }

        /// The sidebar entry that stays selected while this page shows.
        var sidebarPage: Page { settingsPage == nil ? self : .settings }

        var settingsPage: StudioSettingsView.Page? {
            switch self {
            case .dictate, .model, .vocabulary, .snippets, .actions: nil
            case .settings: .general
            case .shortcuts: .shortcuts
            }
        }
    }

    @Binding private var page: Page
    @State private var searchVisible = false
    @State private var query = ""
    @State private var shortcut = KeyboardShortcuts.getShortcut(for: .toggleRecording)
    @AppStorage("studio.sidebar.width") private var savedSidebarWidth = StudioSidebarLayout.defaultWidth
    @AppStorage("studio.sidebar.collapsed") private var savedSidebarCollapsed = false
    @State private var draggedSidebarWidth: Double?
    @State private var resizingSidebar = false
    @FocusState private var searchFocused: Bool
    @State private var builtPages: Set<Page> = []
    @State private var hoveredSidebarItem: Page?
    @State private var runPendingDeletion: RecordingRun.ID?
    /// Settings reopens on the tab last shown.
    @State private var lastSettingsTab: Page = .settings
    /// False while the window is closed. SwiftUI keeps a closed window's views and goes on
    /// updating them, and on macOS 27 selectable text created then draws upside down once the
    /// window reopens. History is built only while the window is open, so transcripts dictated
    /// into other apps in the meantime are laid out when it reopens.
    @State private var windowOpen = true

    public init(session: StudioSession, page: Binding<Page>) {
        self.session = session
        _page = page
    }

    public var body: some View {
        GeometryReader { geometry in
            studio(availableWidth: geometry.size.width)
        }
        .frame(minWidth: 760, minHeight: 600)
        .onAppear { windowOpen = true }
        .onDisappear { windowOpen = false }
        .onChange(of: session.settings.appearance, initial: true) { NSApp.appearance = session.settings.appearance.nsAppearance }
        .background(StudioWindowChrome()).ignoresSafeArea(.container, edges: .top)
    }

    private func studio(availableWidth: Double) -> some View {
        let sidebarWidth = sidebarCollapsed ? StudioSidebarLayout.collapsedWidth
            : StudioSidebarLayout.expandedWidth(draggedSidebarWidth ?? savedSidebarWidth, availableWidth: availableWidth)
        return HStack(spacing: 0) {
            sidebar.frame(width: sidebarWidth)
                .overlay(alignment: .trailing) {
                    Rectangle().fill(StudioStyle.line).frame(width: 1)
                }
                .overlay(alignment: .trailing) {
                    StudioSidebarResizeHandle(width: sidebarWidth, onResize: { width in
                        resizingSidebar = true
                        draggedSidebarWidth = width
                    }, onEnd: {
                        finishSidebarResize(availableWidth: availableWidth)
                    })
                    .frame(width: 8)
                    .background(resizingSidebar ? StudioStyle.selection : .clear)
                    .help("Drag to resize the sidebar. Drag left to collapse to icons.")
                    .accessibilityElement()
                    .accessibilityLabel("Sidebar width")
                    .accessibilityValue(sidebarCollapsed ? "Collapsed" : "\(Int(sidebarWidth)) points")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment:
                            if sidebarCollapsed { savedSidebarCollapsed = false }
                            else { savedSidebarWidth = StudioSidebarLayout.expandedWidth(sidebarWidth + 20, availableWidth: availableWidth) }
                        case .decrement:
                            if sidebarWidth <= StudioSidebarLayout.minimumWidth { savedSidebarCollapsed = true }
                            else { savedSidebarWidth = sidebarWidth - 20 }
                        @unknown default: break
                        }
                    }
                }
            VStack(spacing: 0) {
                header
                StudioStyle.divider
                // Pages stay built and are only hidden, so switching pages does
                // not rebuild and re-measure a whole page each time.
                ZStack {
                    ForEach(Page.allCases.filter { $0 == page || builtPages.contains($0) }, id: \.self) { item in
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
                .onChange(of: page, initial: true) {
                    builtPages.insert(page)
                    if page.settingsPage != nil { lastSettingsTab = page }
                }
                // A hidden page must not keep typing focus.
                .onChange(of: page) { NSApp.keyWindow?.makeFirstResponder(nil) }
                .task {
                    // Build the other pages one at a time while idle, so even a first visit is instant.
                    for item in Page.allCases {
                        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                        builtPages.insert(item)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(.geist(14)).foregroundStyle(StudioStyle.ink)
        .background(StudioStyle.paper).tint(StudioStyle.accent)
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
        .onExitCommand {
            if page != .dictate { page = .dictate }
            else if searchVisible { query = ""; searchVisible = false }
            else { session.cancel() }
        }
    }

    @ViewBuilder private func pageContent(_ item: Page) -> some View {
        switch item {
        case .model: ModelsView(session: session)
        case .vocabulary: VocabularyView(session: session)
        case .snippets: SnippetsView(session: session)
        case .actions: ActionsView(session: session)
        case .settings, .shortcuts: StudioSettingsView(session: session, page: item.settingsPage ?? .general)
        case .dictate:
            if windowOpen {
                dictatePage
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
    }

    private func recheckPermissions() {
        session.refreshPermissions()
        session.modifierShortcut.refresh()
    }

    /// As on Nami for iOS: the waveform, one ring button, and the results (here the history).
    private var dictatePage: some View {
        VStack(alignment: .leading, spacing: 0) {
            dictateControls
                .padding(.top, 20).padding(.bottom, 16)
            if let error = session.errorMessage {
                ErrorLine(message: error) {
                    Button(action: session.dismissError) { Image(systemName: "xmark") }
                        .buttonStyle(.studioIcon).accessibilityLabel("Dismiss error").help("Dismiss")
                }
                .padding(.bottom, 12)
            }
            if session.modifierShortcut.enabled && !session.modifierShortcut.isListening {
                ErrorLine(message: "Keyboard recording needs Input Monitoring. If Nami is already enabled there, switch it off and back on, then quit and reopen Nami.") {
                    Button("Open Settings…", action: session.modifierShortcut.requestPermission)
                        .buttonStyle(.studioSecondary)
                        .accessibilityLabel("Open Input Monitoring settings")
                }
                .padding(.bottom, 12)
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
                .padding(.bottom, 16)
            }
            history.frame(maxHeight: .infinity)
        }
        .frame(maxWidth: 760)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity)
    }

    private var busy: Bool { session.phase.busy }
    private var recording: Bool { session.phase == .recording }

    private var dictateControls: some View {
        VStack(spacing: 14) {
            waveformSlot
            HStack(spacing: 0) {
                discardButton
                    .frame(width: 72)
                    .opacity(busy ? 1 : 0)
                    .allowsHitTesting(busy)
                    .accessibilityHidden(!busy)
                Spacer(minLength: 0)
                Button(action: session.toggleRecording) {
                    DictateRing(phase: recording ? .listening : busy ? .processing : .resting, level: session.level)
                        .frame(width: 96, height: 96)
                }
                .buttonStyle(RingButtonStyle())
                .disabled(busy && !recording)
                .keyboardShortcut("r", modifiers: .command)
                .accessibilityLabel(recording ? "Stop and transcribe" : busy ? recordingTitle : "Start recording")
                .help(recording ? "Stop and transcribe (⌘R)" : "Start recording (⌘R)")
                Spacer(minLength: 0)
                elapsed
                    .frame(width: 72)
                    .opacity(busy ? 1 : 0)
                    .accessibilityHidden(!busy)
            }
            .frame(width: 300)
            statusLine.frame(height: 24)
        }
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.2), value: busy)
    }

    /// The waveform's slot above the button.
    private var waveformSlot: some View {
        DotMatrixWaveform(.dictation(phase: session.phase, waitingForMicrophone: session.awaitingMicrophone,
                                     meter: session.waveformMeter), palette: .adaptive, pausesWhenInactive: true)
            .frame(width: 300)
            .frame(maxWidth: .infinity).frame(height: 44)
            .accessibilityElement()
            .accessibilityLabel(recording ? "Microphone level \(Int(session.level * 100)) percent" : "Waveform")
    }

    private var discardButton: some View {
        Button(action: session.cancel) {
            Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(StudioStyle.ink)
                .frame(width: 32, height: 32)
                .overlay(Circle().strokeBorder(StudioStyle.ink.opacity(0.4), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(RingButtonStyle())
        .disabled(session.phase == .cancelling)
        .help(recording ? "Discard recording (Esc)" : "Cancel (Esc)")
        .accessibilityLabel(recording ? "Discard recording" : "Cancel transcription")
    }

    private var elapsed: some View {
        Text(String(format: "%d:%02d", Int(session.elapsed) / 60, Int(session.elapsed) % 60))
            .font(.geistMono(13, .medium)).monospacedDigit()
            .foregroundStyle(StudioStyle.quiet)
            .accessibilityLabel("\(Int(session.elapsed)) seconds recorded")
    }

    @ViewBuilder private var statusLine: some View {
        if busy {
            Text(recordingTitle).font(.geist(12, .medium)).foregroundStyle(StudioStyle.quiet)
        } else {
            Button { page = .shortcuts } label: {
                HStack(spacing: 4) {
                    if session.modifierShortcut.enabled {
                        StudioKeycap(text: "⌥⌘")
                        StudioKeycap(text: "×2")
                    } else {
                        StudioKeycap(text: shortcut?.description ?? "Set shortcut")
                    }
                }
            }
            .buttonStyle(.plain).help("Change recording shortcut").accessibilityLabel("Change recording shortcut")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                if !sidebarCollapsed {
                    StudioLogo()
                        .foregroundStyle(StudioStyle.strong)
                        .frame(width: 34, height: 26)
                        .padding(.leading, 10)
                    Spacer(minLength: 0)
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { savedSidebarCollapsed.toggle() }
                } label: {
                    Image(systemName: sidebarCollapsed ? "chevron.right" : "chevron.left")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(StudioStyle.quiet)
                        .frame(width: 36, height: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(sidebarCollapsed ? "Expand sidebar" : "Collapse sidebar")
                .accessibilityLabel(sidebarCollapsed ? "Expand sidebar" : "Collapse sidebar")
            }
            .padding(.bottom, 14)
            ForEach(Page.primary, id: \.self) { navigationItem($0) }
            Spacer(minLength: 12)
            ForEach(Page.secondary, id: \.self) { navigationItem($0) }
        }
        .padding(.horizontal, 12).padding(.top, 56).padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(StudioStyle.sidebar)
    }

    private var sidebarCollapsed: Bool {
        if let draggedSidebarWidth { return draggedSidebarWidth < StudioSidebarLayout.collapseThreshold }
        return savedSidebarCollapsed
    }

    private func finishSidebarResize(availableWidth: Double) {
        if let draggedSidebarWidth {
            savedSidebarCollapsed = sidebarCollapsed
            if !savedSidebarCollapsed {
                savedSidebarWidth = StudioSidebarLayout.expandedWidth(draggedSidebarWidth, availableWidth: availableWidth)
            }
        }
        draggedSidebarWidth = nil
        resizingSidebar = false
    }

    private func navigationItem(_ item: Page) -> some View {
        let selected = page.sidebarPage == item
        let hovered = hoveredSidebarItem == item
        return Button { page = item == .settings ? lastSettingsTab : item } label: {
            HStack(spacing: 10) {
                Image(systemName: item.symbol).font(.system(size: 13)).frame(width: 18)
                if !sidebarCollapsed {
                    Text(item.rawValue).font(.geist(13, .medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    // Shown on hover only, so the list stays quiet.
                    if hovered, let shortcut = item.shortcutLabel {
                        Text(verbatim: shortcut).font(.geistMono(11))
                            .foregroundStyle(StudioStyle.quiet)
                            .accessibilityHidden(true)
                    }
                }
            }
            .foregroundStyle(selected ? StudioStyle.strong : hovered ? StudioStyle.ink : StudioStyle.quiet)
            .padding(.horizontal, sidebarCollapsed ? 0 : 10)
            .frame(maxWidth: .infinity).frame(height: 32)
            .background(selected ? StudioStyle.selection : hovered ? StudioStyle.soft : .clear,
                        in: RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
            .contentShape(RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { inside in
            if inside { hoveredSidebarItem = item } else if hovered { hoveredSidebarItem = nil }
        }
        .accessibilityLabel(item.rawValue)
        .help(item.shortcutLabel.map { "\(item.rawValue) (\($0))" } ?? item.rawValue)
        .keyboardShortcut(item.shortcutKey.map { KeyboardShortcut(KeyEquivalent($0), modifiers: .command) })
    }

    private var header: some View {
        HStack(spacing: 16) {
            Text(page.sidebarPage.rawValue).font(.geist(15, .semibold)).foregroundStyle(StudioStyle.strong)
                .accessibilityAddTraits(.isHeader)
            if page.settingsPage != nil {
                StudioSegmentedPicker(label: "Settings sections", selection: $page, options: Page.settingsTabs,
                                      title: { $0.settingsPage?.rawValue ?? $0.rawValue })
                    .frame(width: 200)
            }
            Spacer()
            if page == .dictate {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { searchVisible.toggle() }
                    searchFocused = searchVisible
                    if !searchVisible { query = "" }
                } label: { Image(systemName: searchVisible ? "xmark" : "magnifyingglass") }
                .buttonStyle(.studioIcon)
                .keyboardShortcut("f", modifiers: .command)
                .help(searchVisible ? "Close search" : "Search transcripts (⌘F)")
                .accessibilityLabel(searchVisible ? "Close search" : "Search transcripts")
                Button(action: importAudio) { Image(systemName: "doc.badge.plus") }
                    .buttonStyle(.studioIcon).disabled(session.phase.busy || session.permissions.needsSetup)
                    .keyboardShortcut("o", modifiers: .command)
                    .help("Import audio (⌘O)").accessibilityLabel("Import audio")
            } else if let help = page.help {
                StudioHelpButton(title: help.title, lines: help.lines)
            }
        }
        .padding(.horizontal, 24).frame(height: 52)
    }

    /// Searches the entire history; the timeline pages only what it lays out.
    private var filteredRuns: [RecordingRun] {
        query.isEmpty ? session.runs : session.runs.filter { $0.transcript.localizedStandardContains(query) }
    }

    private var history: some View {
        let filteredRuns = filteredRuns
        return VStack(alignment: .leading, spacing: 14) {
            if searchVisible {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(StudioStyle.quiet)
                    TextField("Search your words", text: $query)
                        .textFieldStyle(.plain).font(.geist(14)).focused($searchFocused).accessibilityLabel("Search transcripts")
                    if !query.isEmpty {
                        Text("\(filteredRuns.count)").font(.geistMono(12)).foregroundStyle(StudioStyle.quiet)
                            .accessibilityLabel("\(filteredRuns.count) results")
                    }
                }
                .padding(.horizontal, 10).frame(height: 32)
                .background(StudioStyle.paper, in: RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
                .overlay(RoundedRectangle(cornerRadius: StudioStyle.controlRadius).strokeBorder(StudioStyle.input))
            }
            if filteredRuns.isEmpty {
                emptyHistory.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                RecordingHistoryTimeline(runs: filteredRuns) { run in
                    RecordingHistoryRow(session: session, run: run, pendingDeletion: $runPendingDeletion)
                }
                .id(query)
            }
        }
        // One dialog for the page: a dialog per row was re-resolved for every row
        // whenever the page updated, including on every scrolled frame.
        .confirmationDialog("Delete this recording?", isPresented: Binding(
            get: { runPendingDeletion != nil }, set: { if !$0 { runPendingDeletion = nil } }
        ), titleVisibility: .visible, presenting: runPendingDeletion) { id in
            Button("Delete", role: .destructive) { session.deleteRun(id) }
        } message: { _ in
            Text("The transcript and its audio will be removed from history. This can’t be undone.")
        }
    }

    private var emptyHistory: some View {
        VStack(spacing: 10) {
            Text(query.isEmpty ? "No recordings yet" : "No matching transcripts")
                .font(.geist(14)).foregroundStyle(StudioStyle.quiet)
            if !query.isEmpty {
                Button("Clear search") { query = "" }.buttonStyle(.studioSecondary)
            }
        }.multilineTextAlignment(.center).padding(24)
    }

    private var recordingTitle: String {
        switch session.phase {
        case .idle: "Ready to record"
        case .recording: session.awaitingMicrophone ? "Waiting for the microphone" : "Listening"
        case .preparing: "Getting ready"
        case .processing: "Transcribing"
        case .cancelling: "Cancelling recording"
        case .choosingMicrophone: "Choose a microphone"
        case .failed: "Recording failed"
        }
    }

    private func importAudio() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]; panel.allowsMultipleSelection = false
        panel.message = "Choose a recording to transcribe."
        if panel.runModal() == .OK, let url = panel.url { session.transcribeFile(url) }
    }
}

private struct DictateRing: View {
    enum Phase { case resting, listening, processing }

    let phase: Phase
    let level: Double
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let voice = min(1, max(0, level * 2.5))
        let glow = scheme == .dark ? Color.white : Color(white: 0.5)
        ZStack {
            Circle().inset(by: 8)
                .stroke(glow.opacity(halo(voice)), lineWidth: 5)
                .blur(radius: 5)
            Circle().inset(by: 8)
                .stroke(StudioStyle.strong.opacity(line), lineWidth: 1.5)
            if phase == .processing {
                TimelineView(.animation) { context in
                    Circle().inset(by: 8)
                        .trim(from: 0, to: 0.2)
                        .stroke(StudioStyle.strong, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.radians(context.date.timeIntervalSinceReferenceDate * 2 * .pi / 1.2))
                }
            }
            Image(systemName: phase == .listening ? "stop.fill" : "mic.fill")
                .font(.system(size: phase == .listening ? 18 : 22, weight: .medium))
                .foregroundStyle(StudioStyle.ink)
                .opacity(phase == .processing ? 0 : 1)
        }
        .animation(.easeOut(duration: 0.12), value: level)
        .animation(.easeOut(duration: 0.3), value: phase)
        .contentShape(Circle())
    }

    private var line: Double {
        switch phase {
        case .resting: 0.55
        case .listening: 0.9
        case .processing: 0.3
        }
    }

    private func halo(_ voice: Double) -> Double {
        switch phase {
        case .resting: 0.12
        case .listening: 0.3 + 0.45 * voice
        case .processing: 0.06
        }
    }
}

private struct RingButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct RecordingHistoryRow: View {
    @Bindable var session: StudioSession
    let run: RecordingRun
    @Binding var pendingDeletion: RecordingRun.ID?
    @Environment(\.historyRowHovered) private var hovered
    @State private var copied = false
    @State private var showOriginal = false

    private var confirmDelete: Bool { pendingDeletion == run.id }

    private var needsAttention: Bool { run.historyNotice?.needsAttention == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                HStack(spacing: 6) {
                    Text(run.date.formatted(date: .omitted, time: .shortened)).font(.geistMono(12))
                    Text("·")
                    Text("\(Int(run.audioSeconds.rounded())) sec")
                    if run.engine == "fake" { MonoTag(text: "Demo") }
                }
                historyActions
                Spacer(minLength: 0)
            }
            .font(.geist(12)).foregroundStyle(StudioStyle.quiet)
            .frame(minHeight: 28)
            RecordingHistoryText(run: run, transcriptFont: session.settings.transcriptFont.font)
                .padding(.bottom, needsAttention ? 2 : 14)
            if let summary = run.commandSummary {
                Label("Command · \(summary)", systemImage: "command")
                    .font(.geist(12)).foregroundStyle(StudioStyle.quiet)
                    .help("This recording was a command, carried out instead of being pasted.")
            } else if let name = run.actionName {
                Label("Action · \(name)", systemImage: StudioView.Page.actions.symbol)
                    .font(.geist(12)).foregroundStyle(StudioStyle.quiet)
                    .help("This recording ran the action instead of being pasted.")
            } else if run.cleanupResult != nil || run.snippetName != nil || run.translatedTo != nil {
                HStack(spacing: 14) {
                    if let language = run.translatedTo {
                        Label("Translated · \(LanguageNames.english(language) ?? language)", systemImage: "translate")
                            .help("Groq translated what you said. The original is available below.")
                    } else if let name = run.snippetName {
                        Label("Snippet · \(name)", systemImage: StudioView.Page.snippets.symbol)
                            .help("Your words were replaced by this snippet. What you said is available below.")
                    } else if let result = run.cleanupResult, !result.succeeded {
                        Text("Original kept")
                            .help(result.reason ?? "Original transcript is available below.")
                    }
                    Spacer()
                    Button(showOriginal ? "Hide original" : "Show original") { showOriginal.toggle() }
                        .buttonStyle(StudioQuietButtonStyle())
                    Button("Copy original") { _ = session.copyOriginalTranscript(run) }
                        .buttonStyle(StudioQuietButtonStyle())
                }
                .font(.geist(12)).foregroundStyle(StudioStyle.quiet)
                .padding(.bottom, showOriginal ? 0 : 6)
                if showOriginal {
                    Text(run.rawTranscript ?? run.transcript).font(.geist(14)).lineSpacing(4)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(StudioStyle.soft, in: RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
                        .overlay(RoundedRectangle(cornerRadius: StudioStyle.controlRadius).strokeBorder(StudioStyle.line))
                        .padding(.bottom, 10)
                }
            }
            if !needsAttention { StudioStyle.divider }
        }
        .padding(.top, 10).padding(.bottom, needsAttention ? 12 : 3)
        .padding(.horizontal, needsAttention ? 12 : 0)
        .background(needsAttention ? StudioStyle.surface : .clear,
                    in: RoundedRectangle(cornerRadius: StudioStyle.cardRadius))
        .overlay {
            if needsAttention {
                RoundedRectangle(cornerRadius: StudioStyle.cardRadius).strokeBorder(StudioStyle.line, lineWidth: 1)
            }
        }
        .padding(.vertical, needsAttention ? 6 : 0)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy transcript") {
                if session.selectedRunID != run.id { session.stopPlayback() }
                session.selectedRunID = run.id; copied = session.copyTranscript()
            }.disabled(!run.hasTranscript)
            Button("Listen to recording") {
                session.stopPlayback(); session.selectedRunID = run.id; session.togglePlayback()
            }.disabled(session.phase.busy)
            Button("Re-transcribe recording") { session.retranscribeRun(run.id) }
                .disabled(session.busyForUpdate)
            if let url = run.savedURL {
                Button("Show audio in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Divider()
            Button("Delete recording…", role: .destructive) { pendingDeletion = run.id }
                .disabled(session.retranscribingRunID == run.id)
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }

    private var historyActions: some View {
        HStack(spacing: 2) {
            if session.playing && session.selectedRunID == run.id || hovered || needsAttention {
                Button {
                    if session.selectedRunID != run.id { session.stopPlayback(); session.selectedRunID = run.id }
                    session.togglePlayback()
                } label: {
                    Image(systemName: session.playing && session.selectedRunID == run.id ? "stop.circle" : "play.circle")
                }
                .buttonStyle(.studioIcon)
                .disabled(session.phase.busy)
                .accessibilityLabel(session.playing && session.selectedRunID == run.id ? "Stop playback" : "Listen to recording")
                .help(session.playing && session.selectedRunID == run.id ? "Stop" : "Play")
            }
            if session.retranscribingRunID == run.id {
                ProgressView().controlSize(.small).frame(width: 28, height: 28)
                    .accessibilityLabel("Re-transcribing recording")
                    .help("Re-transcribing…")
            } else if hovered || confirmDelete {
                Button { session.retranscribeRun(run.id) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.studioIcon)
                    .disabled(session.busyForUpdate)
                    .accessibilityLabel("Re-transcribe recording")
                    .help("Re-transcribe")
            }
            if hovered || confirmDelete {
                Button {
                    if session.selectedRunID != run.id { session.stopPlayback() }
                    session.selectedRunID = run.id
                    copied = session.copyTranscript()
                } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(.studioIcon)
                    .disabled(!run.hasTranscript)
                    .help(copied ? "Copied" : "Copy")
                    .accessibilityLabel(copied ? "Transcript copied" : "Copy transcript")
                Rectangle().fill(StudioStyle.line)
                    .frame(width: 1, height: 14)
                    .padding(.horizontal, 6)
                    .accessibilityHidden(true)
                Button { pendingDeletion = run.id } label: { Image(systemName: "trash") }
                    .buttonStyle(.studioIcon)
                    .disabled(session.retranscribingRunID == run.id)
                    .accessibilityLabel("Delete recording")
                    .help("Delete")
            }
        }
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
