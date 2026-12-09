import AppKit
import NamiCore
import SwiftUI

public struct LabsCommands: Commands {
    let session: StudioSession
    @Environment(\.openWindow) private var openWindow

    public init(session: StudioSession) {
        self.session = session
    }

    public var body: some Commands {
        CommandGroup(before: .windowList) {
            if session.settings.labsEnabled {
                Button("Labs") { openWindow(id: LabsView.windowID) }
                    .keyboardShortcut("l", modifiers: [.command, .option])
                Divider()
            }
        }
    }
}

public struct LabsView: View {
    public static let windowID = "labs"
    static let shortcutLabel = "⌥⌘L"
    static let help = (title: "Labs", lines: [
        "Labs collects your own dictations to fine-tune speech recognition on your voice. Nothing is collected until you turn on Collect training data.",
        "Each dictation keeps its audio (16 kHz mono) and Parakeet’s raw transcript, before cleanup, on this Mac.",
        "Sync to Ember sends the clips to your Ember server over Tailscale, so both Macs pool into one dataset. The totals then count every Mac. Clips wait on this Mac while Ember can’t be reached.",
        "Auto-observe reads the text field again when you leave it, or after a minute, through Accessibility. Small fixes become the transcript; bigger ones wait in Fix these. Password fields are never read.",
        "Fix these: listen (⌘L), correct the text to exactly what was said, then accept (⌘Return) or discard (⌘D). ⌘[ and ⌘] move between clips.",
        "Export writes WAV files and a NeMo manifest, manifest.jsonl, to a folder you choose. Delete all also removes the clips this Mac sent to Ember.",
    ])

    @Bindable var session: StudioSession
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var selectedID: UUID?
    @State private var draft = ""
    @State private var addingSpeaker = false
    @State private var newSpeaker = ""
    @State private var confirmingDelete = false
    @State private var exported: DatasetExport?
    @State private var showingServer = false
    @State private var serverDraft = ""
    @FocusState private var editorFocused: Bool
    @FocusState private var speakerFocused: Bool
    @FocusState private var serverFocused: Bool

    public init(session: StudioSession) {
        self.session = session
    }

    private var labs: LabsLibrary { session.labs }
    private var queue: [TrainingClip] { labs.reviewQueue }
    private var current: TrainingClip? {
        let queue = queue
        return queue.first { $0.id == selectedID } ?? queue.first
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StudioStyle.sectionSpacing) {
                header
                summary
                collection
                review
                dataset
                if let error = labs.errorMessage {
                    ErrorLine(message: error) {
                        Button { labs.errorMessage = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.studioIcon).help("Dismiss").accessibilityLabel("Dismiss error")
                    }
                }
            }
            .studioPageColumn()
        }
        .frame(minWidth: 560, minHeight: 600)
        .font(.geist(14)).foregroundStyle(StudioStyle.ink)
        .background(StudioStyle.paper).tint(StudioStyle.accent)
        .background(alignment: .top) { WindowDragArea().frame(height: 44) }
        .background(StudioWindowChrome()).ignoresSafeArea(.container, edges: .top)
        .task {
            await labs.load()
            labs.sync.refresh()
        }
        .onChange(of: session.settings.labsEnabled, initial: true) { _, enabled in
            guard !enabled else { return }
            labs.stopPlayback()
            dismissWindow(id: Self.windowID)
        }
        .onChange(of: current?.id, initial: true) { draft = current?.reviewText ?? "" }
        .onDisappear { labs.stopPlayback() }
        .confirmationDialog("Delete all training clips?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) {
                labs.deleteAll()
                exported = nil
            }
        } message: {
            Text(deleteMessage)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Labs")
                .font(.geist(22, .semibold)).tracking(-0.44)
                .foregroundStyle(StudioStyle.strong)
                .accessibilityAddTraits(.isHeader)
            StudioHelpButton(title: Self.help.title, lines: Self.help.lines)
            Spacer(minLength: 0)
        }
        .padding(.top, 26)
    }

    private var pooled: LabsServerSummary? {
        session.settings.syncsTrainingData && labs.sync.active ? labs.sync.state.summary : nil
    }

    private var summary: some View {
        let local = labs.summary, pooled = pooled
        let seconds = pooled?.totalSec ?? local.seconds, clips = pooled?.clips ?? local.clips
        return StudioCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(duration(seconds, clips: clips))
                        .font(.geist(30, .semibold)).monospacedDigit().tracking(-0.6)
                        .foregroundStyle(StudioStyle.strong)
                    if clips > 0 {
                        Text(pooled == nil ? clipCount(clips) : "on Ember")
                            .font(.geist(13)).foregroundStyle(StudioStyle.quiet)
                    }
                    Spacer(minLength: 8)
                    MonoTag(text: session.settings.collectsTrainingData ? "Collecting" : "Paused")
                }
                if let pooled, pooled.clips > 0 {
                    Text(pooled.speakerLine).font(.geist(14)).foregroundStyle(StudioStyle.ink)
                    Text(pooled.languageLine).font(.geistMono(12)).foregroundStyle(StudioStyle.quiet)
                } else if local.clips > 0 {
                    Text(local.speakerLine).font(.geist(14)).foregroundStyle(StudioStyle.ink)
                    Text(local.languageLine).font(.geistMono(12)).foregroundStyle(StudioStyle.quiet)
                } else {
                    Text("Nothing collected yet.").font(.geist(14)).foregroundStyle(StudioStyle.quiet)
                }
                if labs.sync.statusLine(now: Date()) != nil { syncLine(local: local, pooled: pooled != nil) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func syncLine(local: TrainingSummary, pooled: Bool) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 6) {
                Image(systemName: labs.sync.problem == nil ? "arrow.triangle.2.circlepath" : "exclamationmark.circle")
                    .font(.system(size: 11)).accessibilityHidden(true)
                Text(labs.sync.statusLine(now: context.date) ?? "").lineLimit(1)
                Spacer(minLength: 8)
                if pooled { Text("This Mac \(duration(local.seconds, clips: local.clips))").lineLimit(1) }
            }
            .font(.geist(12)).foregroundStyle(StudioStyle.quiet)
            .padding(.top, 10)
            .overlay(alignment: .top) { Rectangle().fill(StudioStyle.line).frame(height: 1).padding(.top, 2) }
        }
    }

    private var collection: some View {
        StudioSection("Collection") {
            StudioCard {
                StudioToggleRow(icon: "waveform", title: "Collect training data", isOn: $session.settings.labs.collect)
                StudioToggleRow(icon: "eye", title: "Auto-observe corrections", isOn: $session.settings.labs.observeCorrections)
                    .disabled(!session.settings.labs.collect)
                StudioToggleRow(icon: "arrow.triangle.2.circlepath", title: "Sync to Ember", isOn: $session.settings.labs.sync)
                StudioRow(icon: "person", title: "Speaker") {
                    StudioMenu(value: session.settings.labs.speaker) {
                        ForEach(session.settings.labs.speakers, id: \.self) { name in
                            Button {
                                session.settings.labs.speaker = name
                            } label: {
                                if session.settings.labs.speaker == name { Label(name, systemImage: "checkmark") } else { Text(name) }
                            }
                        }
                        Divider()
                        Button("Add name…") {
                            newSpeaker = ""
                            addingSpeaker = true
                            speakerFocused = true
                        }
                    }
                    .accessibilityLabel("Speaker: \(session.settings.labs.speaker)")
                }
                if addingSpeaker { speakerEditor }
            }
            serverDisclosure
        }
    }

    private var serverDisclosure: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                serverDraft = session.settings.labs.server
                showingServer.toggle()
                serverFocused = showingServer
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(showingServer ? 90 : 0))
                    Text("Ember server")
                    if !showingServer {
                        Text(labs.sync.server?.host ?? session.settings.labs.server).font(.geistMono(11)).lineLimit(1)
                    }
                }
            }
            .buttonStyle(StudioQuietButtonStyle())
            .accessibilityLabel(showingServer ? "Hide Ember server" : "Show Ember server")
            if showingServer {
                StudioCard {
                    HStack(spacing: 8) {
                        TextField(LabsSettings.defaultServer, text: $serverDraft)
                            .studioInput(mono: true)
                            .focused($serverFocused)
                            .onSubmit(saveServer)
                            .accessibilityLabel("Ember server address")
                        Button("Default") { serverDraft = LabsSettings.defaultServer; saveServer() }
                            .buttonStyle(.studioSecondary)
                            .disabled(session.settings.labs.server == LabsSettings.defaultServer)
                        Button("Save", action: saveServer)
                            .buttonStyle(.studioPrimary)
                            .disabled(serverDraft.trimmingCharacters(in: .whitespacesAndNewlines) == session.settings.labs.server)
                    }
                    .padding(StudioStyle.rowPadding)
                }
            }
        }
        .padding(.horizontal, showingServer ? 0 : 4)
    }

    private func saveServer() {
        let address = serverDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        session.settings.labs.server = address.isEmpty ? LabsSettings.defaultServer : address
        serverDraft = session.settings.labs.server
        labs.sync.refresh()
    }

    private var deleteMessage: String {
        let local = labs.summary.clips
        let mac = "\(clipCount(local)) and their audio will be removed from this Mac"
        guard labs.sync.state.sentClips > 0 || labs.sync.state.pending > 0 else { return mac + ". This can’t be undone." }
        let sent = labs.sync.state.sentClips
        let remote = sent > 0 ? "the \(clipCount(sent)) this Mac sent will be deleted from Ember" : "nothing more will be sent to Ember"
        return (local > 0 ? mac + ", and " : "") + remote + ". This can’t be undone."
    }

    private func duration(_ seconds: Double, clips: Int) -> String {
        clips == 0 ? "0 min" : TrainingDuration.text(seconds)
    }

    private var speakerEditor: some View {
        HStack(spacing: 8) {
            TextField("Name", text: $newSpeaker)
                .studioInput()
                .focused($speakerFocused)
                .onSubmit(addSpeaker)
                .accessibilityLabel("Speaker name")
            Button("Cancel") { addingSpeaker = false }
                .buttonStyle(.studioSecondary)
                .keyboardShortcut(.cancelAction)
            Button("Add", action: addSpeaker)
                .buttonStyle(.studioPrimary)
                .disabled(newSpeaker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(StudioStyle.rowPadding)
        .background(StudioStyle.paper)
        .cardRow()
    }

    private var review: some View {
        StudioSection(title: "Fix these") {
            if !queue.isEmpty {
                Text("\(queue.count)").font(.geistMono(12)).foregroundStyle(StudioStyle.quiet)
                    .accessibilityLabel("\(queue.count) to review")
            }
        } content: {
            StudioCard {
                if let clip = current {
                    reviewCard(clip, position: queue.firstIndex { $0.id == clip.id } ?? 0, count: queue.count)
                } else {
                    RowLabel(icon: "checkmark", title: "Nothing to review").rowFrame().cardRow()
                }
            }
        }
    }

    private func reviewCard(_ clip: TrainingClip, position: Int, count: Int) -> some View {
        let playing = labs.playingID == clip.id
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                Button { labs.togglePlayback(clip.id) } label: {
                    Image(systemName: playing ? "stop.fill" : "play.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(StudioStyle.primaryForeground)
                        .frame(width: 28, height: 28)
                        .background(StudioStyle.accentFill, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("l", modifiers: .command)
                .help(playing ? "Stop (⌘L)" : "Listen (⌘L)")
                .accessibilityLabel(playing ? "Stop" : "Listen")
                VStack(alignment: .leading, spacing: 2) {
                    Text(details(clip)).font(.geist(13, .medium)).foregroundStyle(StudioStyle.ink).lineLimit(1)
                    Text(reason(clip)).font(.geist(12)).foregroundStyle(StudioStyle.quiet).lineLimit(2)
                }
                Spacer(minLength: 8)
                MonoTag(text: tag(clip))
            }
            .padding(.horizontal, StudioStyle.rowPadding).padding(.vertical, 10)
            .cardRow()
            TextEditor(text: $draft)
                .studioEditor()
                .focused($editorFocused)
                .frame(height: 92)
                .accessibilityLabel("Transcript")
                .padding(StudioStyle.rowPadding)
                .background(StudioStyle.paper)
                .cardRow()
            HStack(spacing: 6) {
                Button { move(-1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.studioIcon)
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(position == 0)
                    .help("Previous (⌘[)").accessibilityLabel("Previous clip")
                Text("\(position + 1) of \(count)").font(.geistMono(12)).foregroundStyle(StudioStyle.quiet)
                    .monospacedDigit()
                Button { move(1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.studioIcon)
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(position >= count - 1)
                    .help("Next (⌘])").accessibilityLabel("Next clip")
                Spacer(minLength: 8)
                Button("Discard", role: .destructive) { discard(clip) }
                    .buttonStyle(.studioSecondary)
                    .keyboardShortcut("d", modifiers: .command)
                    .help("Discard this clip (⌘D)")
                Button("Accept") { accept(clip) }
                    .buttonStyle(.studioPrimary)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Accept (⌘Return)")
            }
            .padding(.horizontal, StudioStyle.rowPadding).padding(.vertical, 10)
            .cardRow()
        }
    }

    private var dataset: some View {
        let summary = labs.summary
        return StudioSection("Dataset") {
            StudioCard {
                StudioRow(icon: "shippingbox", "Ready to export",
                          value: summary.exportableClips == 0 ? "None"
                              : "\(clipCount(summary.exportableClips)) · \(TrainingDuration.text(summary.exportableSeconds))",
                          tone: summary.exportableClips == 0 ? .muted : .mono)
                StudioRow(icon: "square.and.arrow.up", title: "NeMo manifest and WAV") {
                    Button(labs.busy ? "Exporting…" : "Export…", action: export)
                        .buttonStyle(.studioSecondary)
                        .disabled(summary.exportableClips == 0 || labs.busy)
                }
                if let exported {
                    StudioRow(icon: "checkmark.circle", title: "Exported \(clipCount(exported.clips))") {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([exported.folder]) }
                            .buttonStyle(.studioSecondary)
                    }
                }
                StudioRow(icon: "folder", title: "Clips on this Mac") {
                    Button("Show folder") {
                        try? FileManager.default.createDirectory(at: labs.clipsDirectory, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(labs.clipsDirectory)
                    }
                    .buttonStyle(.studioSecondary)
                }
                StudioRow(icon: "trash", title: "Delete all clips") {
                    Button("Delete all…", role: .destructive) { confirmingDelete = true }
                        .buttonStyle(.studioSecondary)
                        .disabled(summary.clips == 0 && labs.sync.state.sentClips == 0)
                }
            }
        }
    }

    private func clipCount(_ count: Int) -> String {
        count == 1 ? "1 clip" : "\(count.formatted()) clips"
    }

    private func details(_ clip: TrainingClip) -> String {
        [clip.speaker, clip.language.uppercased(), TrainingDuration.clock(clip.duration),
         clip.date.formatted(.relative(presentation: .named))].joined(separator: " · ")
    }

    private func tag(_ clip: TrainingClip) -> String {
        if clip.flags.contains(.bigCorrection) { return "Big edit" }
        if clip.flags.contains(.lowConfidence) { return "Unsure" }
        return "Spot check"
    }

    private func reason(_ clip: TrainingClip) -> String {
        if clip.flags.contains(.bigCorrection) { return "You changed a lot of it after it was pasted." }
        if clip.flags.contains(.lowConfidence) {
            guard !clip.uncertainWords.isEmpty else { return "Parakeet wasn’t sure about it." }
            return "Parakeet wasn’t sure about " + clip.uncertainWords.prefix(4).map { "“\($0)”" }.joined(separator: ", ") + "."
        }
        return "A random check that the transcript is right."
    }

    private func move(_ step: Int) {
        let queue = queue
        guard let index = queue.firstIndex(where: { $0.id == current?.id }) else { return }
        selectedID = queue[max(0, min(queue.count - 1, index + step))].id
        editorFocused = true
    }

    private func accept(_ clip: TrainingClip) {
        let index = queue.firstIndex { $0.id == clip.id } ?? 0
        labs.accept(clip.id, text: draft)
        select(near: index)
    }

    private func discard(_ clip: TrainingClip) {
        let index = queue.firstIndex { $0.id == clip.id } ?? 0
        labs.discard(clip.id)
        select(near: index)
    }

    private func select(near index: Int) {
        let queue = queue
        selectedID = queue.isEmpty ? nil : queue[min(index, queue.count - 1)].id
        draft = current?.reviewText ?? ""
        editorFocused = current != nil
    }

    private func addSpeaker() {
        let name = newSpeaker.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        session.settings.labs.addSpeaker(name)
        addingSpeaker = false
    }

    private func export() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = "Choose where to write the dataset folder."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task {
            do { exported = try await labs.export(into: folder) }
            catch { labs.errorMessage = "Could not export the dataset: \(error.localizedDescription)" }
        }
    }
}
