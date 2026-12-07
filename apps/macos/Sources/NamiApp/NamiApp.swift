import AppKit
import NamiAudio
import NamiCore
import NamiStudio
import SwiftUI

@main
struct NamiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var session: StudioSession
    @State private var recordingIndicator: RecordingIndicatorController?
    @State private var translationPanel: TranslationPanelController?
    @State private var page: StudioView.Page = .history

    init() {
        let args = CommandLine.arguments
        var project = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        if let index = args.firstIndex(of: "--project"), args.indices.contains(index + 1) {
            project = URL(fileURLWithPath: args[index + 1], isDirectory: true)
        } else if let url = Bundle.main.url(forResource: "workspace", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let values = try? JSONDecoder().decode([String: String].self, from: data),
                  let path = values["project"] {
            project = URL(fileURLWithPath: path, isDirectory: true)
        } else if Bundle.main.bundleURL.pathExtension == "app" {
            // Distributed apps must never depend on the developer's checkout or
            // Finder's working directory. Keep writable settings outside the app.
            project = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Nami", isDirectory: true)
        }
        let snapshot = args.contains("--snapshot")
        let previewPermissions = args.contains("--snapshot")
            ? StudioPermissions(microphoneStatus: { .authorized }, inputMonitoringStatus: { true },
                                accessibilityStatus: { false }, requestAccessibility: { false },
                                requestMicrophone: { false }, requestInputMonitoring: { false }, openSettings: { _ in false })
            : nil
        // Screenshot fixtures must never enter the user's permanent history.
        let previewHistory = args.contains("--snapshot")
            ? FileManager.default.temporaryDirectory.appendingPathComponent("nami-preview-" + UUID().uuidString)
            : nil
        let session = StudioSession(project: project, historyDirectory: previewHistory,
                                    permissions: previewPermissions, pastePreparer: StudioSession.systemPastePreparer,
                                    destinationPinner: StudioSession.systemDestinationPinner,
                                    selectionReading: snapshot ? .unavailable : .system(),
                                    screenContextReading: snapshot ? .unavailable : .system(),
                                    captureBuilder: StudioSession.systemCapture,
                                    inputVolumeControl: snapshot ? InputVolumeControl(read: { _ in 0.6 }, write: { _, _ in }) : .system,
                                    actionRunner: { step in if !snapshot { try await StudioSession.systemActionRunner(step) } },
                                    commandServices: snapshot ? .unavailable : .system(),
                                    clipboardWriter: { snapshot || StudioSession.systemClipboardWriter($0) })
        _session = State(initialValue: session)
        session.updates = AppUpdates(disabled: args.contains("--snapshot"), isBusy: { [weak session] in
            session?.busyForUpdate ?? false
        })
        // Visual checks must not register shortcuts or change the user's clipboard.
        if !args.contains("--snapshot") {
            _recordingIndicator = State(initialValue: RecordingIndicatorController(session: session))
            _translationPanel = State(initialValue: TranslationPanelController(session: session))
            RecordingShortcuts.install(for: session)
            // Groq text cleanup is the default once a Groq key is saved, unless a mode was chosen.
            session.applyCleanupDefault()
            session.prepareForRecording()
        }
    }

    var body: some Scene {
        Window("Nami · Recording history", id: "studio") {
            StudioView(session: session, page: $page)
                // Dictation belongs to the app and keeps running without a window.
                .onDisappear { session.stopPlayback() }
                .task { await runVisualCheckIfRequested() }
        }
        .defaultSize(width: 1080, height: 850)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("Check for Updates…") { session.updates?.checkForUpdates() }
                    .disabled(session.updates?.canCheckForUpdates != true || session.busyForUpdate)
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { page = .settings }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }

    /// Explicit developer-only visual check. Uses a provided audio file, never the
    /// microphone, and renders only our own view (not the user's desktop).
    @MainActor private func runVisualCheckIfRequested() async {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--snapshot"), args.indices.contains(index + 1) else { return }
        let output = URL(fileURLWithPath: args[index + 1], isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try await Task.sleep(for: .milliseconds(300))
            try render(to: output.appendingPathComponent("idle.png"))
            for size in [NSSize(width: 1080, height: 850), NSSize(width: 760, height: 600)] {
                try renderView(AnyView(StudioView(session: session, page: .constant(.vocabulary))),
                               size: size, to: output.appendingPathComponent("vocabulary-\(Int(size.width)).png"))
            }
            let permissionSession = StudioSession(project: session.project, historyDirectory: session.historyDirectory,
                permissions: StudioPermissions(microphoneStatus: { .notDetermined }, inputMonitoringStatus: { false },
                    accessibilityStatus: { false }, requestAccessibility: { false },
                    requestMicrophone: { false }, requestInputMonitoring: { false }, openSettings: { _ in false }),
                pastePreparer: { { _, _ in .targetUnavailable } }, captureBuilder: StudioSession.systemCapture,
                clipboardWriter: { _ in true })
            try renderView(AnyView(StudioView(session: permissionSession, page: .constant(.history))),
                           size: NSSize(width: 760, height: 600), to: output.appendingPathComponent("permissions.png"))
            try render(to: output.appendingPathComponent("shortcuts.png"), shortcuts: true)
            try render(to: output.appendingPathComponent("shortcuts-compact.png"), shortcuts: true,
                       size: NSSize(width: 760, height: 600))
            try render(to: output.appendingPathComponent("shortcuts-full.png"), shortcuts: true,
                       size: NSSize(width: 1080, height: 1600))
            for phase in [StudioPhase.preparing, .recording, .processing] {
                let levels = (0..<20).map { 0.15 + abs(sin(Double($0) * 0.65)) * 0.75 }
                try renderView(AnyView(RecordingIndicatorView(phase: phase, levels: levels, elapsed: 12)),
                               size: RecordingIndicatorView.windowSize,
                               to: output.appendingPathComponent("indicator-\(phase.rawValue).png"))
            }
            let levels = (0..<20).map { 0.15 + abs(sin(Double($0) * 0.65)) * 0.75 }
            try renderView(AnyView(RecordingIndicatorView(phase: .recording, levels: levels, elapsed: 12, finishHovered: true)),
                           size: RecordingIndicatorView.windowSize, to: output.appendingPathComponent("indicator-recording-hover.png"))
            try renderView(AnyView(RecordingIndicatorView(phase: .recording, levels: levels, elapsed: 4, command: true)),
                           size: RecordingIndicatorView.windowSize, to: output.appendingPathComponent("indicator-command.png"))
            try renderView(AnyView(RecordingIndicatorView(phase: .processing, activity: "Reading “Fix Upside-Down Text”…")),
                           size: RecordingIndicatorView.windowSize, to: output.appendingPathComponent("indicator-command-working.png"))
            let cards = [
                ("started", CommandCard(tone: .done, title: "Started in nami", detail: "Fix Microphone Disconnect Crash",
                                        buttons: [.open(threadID: "t"), .stop(threadID: "t")])),
                ("progress", CommandCard(tone: .info, title: "Finished · Fix Upside-Down Text on First Render",
                                         detail: "The fix is committed and pushed to master. It stops building history pages while the window is closed, and the view tests pass. Nothing is needed from you.",
                                         buttons: [.open(threadID: "t")])),
                ("problem", CommandCard(tone: .problem, title: "That didn't work.", detail: "T3 Code isn't running. Open it and try again.")),
            ]
            for (name, card) in cards {
                try renderView(AnyView(RecordingIndicatorView(phase: .idle, card: card)), size: RecordingIndicatorView.size(card: card),
                               to: output.appendingPathComponent("indicator-card-\(name).png"))
            }
            var translation = TranslationState()
            let ticket = translation.begin(original: "мам привет, мы завтра приедем около шести", source: "ru", target: "fr")
            try renderView(AnyView(TranslationPanelView(state: translation)),
                           size: TranslationPanelView.size(text: translation.text ?? "", failure: nil),
                           to: output.appendingPathComponent("translation-thinking.png"))
            translation.receive("Coucou maman, on arrive demain vers six heures.", for: ticket)
            try renderView(AnyView(TranslationPanelView(state: translation)),
                           size: TranslationPanelView.size(text: translation.text ?? "", failure: nil),
                           to: output.appendingPathComponent("translation-result.png"))
            let microphones = [AudioInputDevice(id: "built-in", name: "MacBook Pro Microphone"),
                               AudioInputDevice(id: "usb", name: "USB Audio Interface")]
            try renderView(AnyView(RecordingIndicatorView(phase: .choosingMicrophone, microphones: microphones,
                                                          offersSystemDefault: true, microphoneIssue: "Your microphone isn’t connected.")),
                           size: RecordingIndicatorView.size(phase: .choosingMicrophone, microphoneChoices: 3),
                           to: output.appendingPathComponent("indicator-choosing-microphone.png"))
            try render(to: output.appendingPathComponent("local-model.png"), settingsPage: .model)
            try render(to: output.appendingPathComponent("cloud-models.png"), settingsPage: .model,
                       size: NSSize(width: 1080, height: 2000))
            try render(to: output.appendingPathComponent("cloud-models-compact.png"), settingsPage: .model,
                       size: NSSize(width: 760, height: 1400))
            try render(to: output.appendingPathComponent("settings.png"), settingsPage: .general)
            try render(to: output.appendingPathComponent("settings-compact.png"), settingsPage: .general,
                       size: NSSize(width: 760, height: 600))
            try renderView(AnyView(StudioView(session: permissionSession, page: .constant(.settings))),
                           size: NSSize(width: 1080, height: 2200), to: output.appendingPathComponent("settings-permissions-missing.png"))
            if let frame = NSApplication.shared.windows.first(where: { $0.title.contains("Recording history") })?.contentView?.superview {
                try cacheView(frame, to: output.appendingPathComponent("window.png"))
            }
            #if DEBUG
            if args.contains("--design-preview") {
                session.loadDesignPreviewHistory()
                try render(to: output.appendingPathComponent("history.png"))
                try render(to: output.appendingPathComponent("history-compact.png"), size: NSSize(width: 760, height: 600))
                try render(to: output.appendingPathComponent("settings-compact.png"), settingsPage: .general, size: NSSize(width: 800, height: 720))
                try render(to: output.appendingPathComponent("settings-wide.png"), settingsPage: .general,
                           size: NSSize(width: 1440, height: 1000))
                try render(to: output.appendingPathComponent("settings-full.png"), settingsPage: .general,
                           size: NSSize(width: 1080, height: 2400))
                session.loadDesignPreviewHistory(includeIssues: true)
                try render(to: output.appendingPathComponent("history-issues.png"), size: NSSize(width: 1080, height: 1200))
                try render(to: output.appendingPathComponent("history-issues-compact.png"), size: NSSize(width: 760, height: 850))
            }
            #endif
            if let fileIndex = args.firstIndex(of: "--audio"), args.indices.contains(fileIndex + 1) {
                let previousRunIDs = Set(session.runs.map(\.id))
                session.transcribeFile(URL(fileURLWithPath: args[fileIndex + 1]))
                let deadline = ContinuousClock.now.advanced(by: .seconds(120))
                while session.phase.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
                guard session.phase == .idle, let run = session.runs.first, !previousRunIDs.contains(run.id) else {
                    throw NSError(domain: "NamiVisualCheck", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: session.errorMessage ?? "Transcription timed out"])
                }
                try render(to: output.appendingPathComponent("transcript.png"))
                let result: [String: Any] = ["transcript": run.transcript, "audioSeconds": run.audioSeconds,
                    "latencySeconds": run.latency, "modelLoaded": session.modelLoaded]
                try JSONSerialization.data(withJSONObject: result, options: .prettyPrinted)
                    .write(to: output.appendingPathComponent("result.json"))
            }
            NSApplication.shared.terminate(nil)
        } catch {
            try? Data(error.localizedDescription.utf8).write(to: output.appendingPathComponent("error.txt"))
            NSApplication.shared.terminate(nil)
        }
    }

    @MainActor private func render(to url: URL, shortcuts: Bool = false, settingsPage: StudioSettingsView.Page? = nil, size requestedSize: NSSize? = nil) throws {
        let isSettings = shortcuts || settingsPage != nil
        let size = requestedSize ?? (isSettings ? NSSize(width: 880, height: 830) : NSSize(width: 1080, height: 850))
        let selectedPage: StudioView.Page = switch settingsPage {
        case .general: .settings
        case .shortcuts: .shortcuts
        case .model: .model
        case nil: shortcuts ? .shortcuts : .history
        }
        let content = AnyView(StudioView(session: session, page: .constant(selectedPage)))
        try renderView(content, size: size, to: url)
    }

    @MainActor private func renderView(_ content: AnyView, size: NSSize, to url: URL) throws {
        let view = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
        view.appearance = switch session.settings.appearance {
        case .dark: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        case .system: NSApp.effectiveAppearance
        }
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        try cacheView(view, to: url)
    }

    @MainActor private func cacheView(_ view: NSView, to url: URL) throws {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
        try data.write(to: url)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    // Keep global recording shortcuts available after ⌘W or the close button.
    // The standard Quit command (⌘Q) still terminates the app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
