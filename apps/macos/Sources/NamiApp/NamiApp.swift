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
    @State private var page: StudioView.Page = .dictate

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
                                    labsEnvironment: snapshot ? .unavailable : .system(),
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
            session.startLabs()
        }
    }

    var body: some Scene {
        Window("Nami", id: "studio") {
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
            LabsCommands(session: session)
        }
        Window("Nami Labs", id: LabsView.windowID) {
            LabsView(session: session)
        }
        .defaultSize(width: 760, height: 900)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commandsRemoved()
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
            try renderView(AnyView(StudioView(session: permissionSession, page: .constant(.dictate))),
                           size: NSSize(width: 760, height: 600), to: output.appendingPathComponent("permissions.png"))
            try render(to: output.appendingPathComponent("shortcuts.png"), page: .shortcuts)
            try render(to: output.appendingPathComponent("shortcuts-compact.png"), page: .shortcuts,
                       size: NSSize(width: 760, height: 600))
            try render(to: output.appendingPathComponent("shortcuts-full.png"), page: .shortcuts,
                       size: NSSize(width: 1080, height: 1600))
            let meter = WaveformMeter()
            for phase in [StudioPhase.preparing, .recording, .processing] {
                try renderView(AnyView(RecordingIndicatorView(phase: phase, meter: meter, elapsed: 12)),
                               size: RecordingIndicatorView.windowSize,
                               to: output.appendingPathComponent("indicator-\(phase.rawValue).png"))
            }
            try renderView(AnyView(RecordingIndicatorView(phase: .recording, meter: meter, elapsed: 12, finishHovered: true)),
                           size: RecordingIndicatorView.windowSize, to: output.appendingPathComponent("indicator-recording-hover.png"))
            let translateStates: [(String, StudioPhase, IndicatorTranslate)] = [
                ("off", .recording, IndicatorTranslate(on: false)), ("on", .recording, IndicatorTranslate(on: true)),
                ("on-thinking", .processing, IndicatorTranslate(on: true, enabled: false)),
                ("off-thinking", .processing, IndicatorTranslate(on: false, enabled: false)),
            ]
            for (name, phase, translate) in translateStates {
                try renderView(AnyView(RecordingIndicatorView(phase: phase, meter: meter, elapsed: 12, translate: translate)),
                               size: RecordingIndicatorView.windowSize,
                               to: output.appendingPathComponent("indicator-translate-\(name).png"))
            }
            try renderView(AnyView(RecordingIndicatorView(phase: .recording, meter: meter, elapsed: 4, command: true)),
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
            try render(to: output.appendingPathComponent("local-model.png"), page: .model)
            try render(to: output.appendingPathComponent("cloud-models.png"), page: .model,
                       size: NSSize(width: 1080, height: 2000))
            try render(to: output.appendingPathComponent("cloud-models-compact.png"), page: .model,
                       size: NSSize(width: 760, height: 1400))
            try render(to: output.appendingPathComponent("settings.png"), page: .settings)
            try render(to: output.appendingPathComponent("settings-compact.png"), page: .settings,
                       size: NSSize(width: 760, height: 600))
            try renderView(AnyView(StudioView(session: permissionSession, page: .constant(.settings))),
                           size: NSSize(width: 1080, height: 2200), to: output.appendingPathComponent("settings-permissions-missing.png"))
            if let frame = NSApplication.shared.windows.first(where: { $0.title == "Nami" })?.contentView?.superview {
                try cacheView(frame, to: output.appendingPathComponent("window.png"))
            }
            #if DEBUG
            if args.contains("--design-preview") {
                session.loadDesignPreviewHistory()
                let main = StudioSession(project: session.project,
                    historyDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("nami-preview-" + UUID().uuidString),
                    permissions: StudioPermissions(microphoneStatus: { .authorized }, inputMonitoringStatus: { true },
                        accessibilityStatus: { true }, requestAccessibility: { false },
                        requestMicrophone: { false }, requestInputMonitoring: { false }, openSettings: { _ in false }),
                    pastePreparer: { { _, _ in .targetUnavailable } }, captureBuilder: StudioSession.systemCapture,
                    inputDevicesProvider: { [AudioInputDevice(id: "preview", name: "MacBook Pro Microphone")] },
                    clipboardWriter: { _ in true })
                main.settings.microphoneUID = "preview"
                main.loadDesignPreviewHistory()
                func renderMain(to name: String, page: StudioView.Page = .dictate, state: StageSnapshot = .resting,
                                scroll: Double = 0, size: NSSize = NSSize(width: 1080, height: 850),
                                commandHeld: Bool = false) async throws {
                    try await self.renderMain(main, to: output.appendingPathComponent(name), page: page, state: state,
                                              scroll: scroll, size: size, commandHeld: commandHeld)
                }
                let range = 850 - 150 - 76.0
                try await renderMain(to: "main-start.png")
                try await renderMain(to: "main-scroll-30.png", scroll: range * 0.3)
                try await renderMain(to: "main-scroll-60.png", scroll: range * 0.6)
                try await renderMain(to: "main-scrolled.png", scroll: range)
                try await renderMain(to: "main-scrolled-more.png", scroll: range + 160)
                try await renderMain(to: "main-recording.png", state: .listening)
                try await renderMain(to: "main-recording-scrolled.png", state: .listening, scroll: range)
                try await renderMain(to: "main-thinking.png", state: .thinking)
                let translate = (main.settings.translateEnabled, main.settings.translationTarget)
                main.settings.translateEnabled = true
                main.settings.translationTarget = "fr"
                try await renderMain(to: "main-translate.png")
                try await renderMain(to: "main-translate-scrolled.png", scroll: range)
                (main.settings.translateEnabled, main.settings.translationTarget) = translate
                try await renderMain(to: "main-settings-sheet.png", page: .settings)
                try await renderMain(to: "main-models-sheet.png", page: .model)
                try await renderMain(to: "main-settings-keys.png", page: .settings, commandHeld: true)
                try await renderMain(to: "main-rail-keys.png", commandHeld: true)
                try await renderMain(to: "main-settings-tall.png", page: .settings, size: NSSize(width: 1080, height: 2700))
                main.settings.recordButton = .solid
                try await renderMain(to: "main-solid.png")
                try await renderMain(to: "main-solid-recording.png", state: .listening)
                try await renderMain(to: "main-solid-scrolled.png", scroll: range)
                main.settings.recordButton = .pill
                try await renderMain(to: "main-compact.png", size: NSSize(width: 760, height: 600))
                main.settings.translateEnabled = true
                try await renderMain(to: "main-compact-scrolled.png", scroll: 600 - 150 - 76, size: NSSize(width: 760, height: 600))
                main.settings.translateEnabled = false
                let appearance = main.settings.appearance
                main.settings.appearance = .light
                try await renderMain(to: "main-light.png")
                try await renderMain(to: "main-light-scrolled.png", scroll: range)
                main.settings.appearance = appearance
                try render(to: output.appendingPathComponent("history.png"))
                try render(to: output.appendingPathComponent("history-compact.png"), size: NSSize(width: 760, height: 600))
                try render(to: output.appendingPathComponent("settings-compact.png"), page: .settings, size: NSSize(width: 800, height: 720))
                try render(to: output.appendingPathComponent("settings-wide.png"), page: .settings,
                           size: NSSize(width: 1440, height: 1000))
                try render(to: output.appendingPathComponent("settings-full.png"), page: .settings,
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

    @MainActor private func render(to url: URL, page selectedPage: StudioView.Page = .dictate, size requestedSize: NSSize? = nil) throws {
        let size = requestedSize ?? (selectedPage == .dictate ? NSSize(width: 1080, height: 850) : NSSize(width: 880, height: 830))
        let content = AnyView(StudioView(session: session, page: .constant(selectedPage)))
        try renderView(content, size: size, to: url)
    }

    #if DEBUG
    /// The main screen as the window shows it, optionally scrolled through the history.
    @MainActor private func renderMain(_ session: StudioSession, to url: URL, page selectedPage: StudioView.Page, state: StageSnapshot,
                                       scroll: Double, size: NSSize, commandHeld: Bool) async throws {
        let content = StudioView(session: session, page: .constant(selectedPage)).stageSnapshot(state)
        let view = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
        view.appearance = NSAppearance(named: session.settings.appearance == .light ? .aqua : .darkAqua)
        view.frame = NSRect(origin: .zero, size: size)
        // In a window, so the scrolled history is drawn where the clip view puts it.
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        // Overlay scrollers, as with a trackpad, and none in the picture: they only flash while scrolling.
        func hideScrollers(_ view: NSView) {
            if let scrollView = view as? NSScrollView {
                scrollView.scrollerStyle = .overlay
                scrollView.verticalScroller?.alphaValue = 0
            }
            view.subviews.forEach(hideScrollers)
        }
        view.layoutSubtreeIfNeeded()
        hideScrollers(view)
        try await Task.sleep(for: .milliseconds(150))
        if scroll > 0, let scrollView = largestScrollView(in: view) {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: scroll))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        if commandHeld, let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .command, timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, characters: "",
                                                     charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55) {
            NSApp.sendEvent(event)
            try await Task.sleep(for: .milliseconds(450))
        }
        view.layoutSubtreeIfNeeded()
        hideScrollers(view)
        try cacheView(view, to: url)
    }

    @MainActor private func largestScrollView(in view: NSView) -> NSScrollView? {
        var best: NSScrollView?
        func visit(_ view: NSView) {
            if let scrollView = view as? NSScrollView, !scrollView.isHidden,
               scrollView.frame.width * scrollView.frame.height > (best.map { $0.frame.width * $0.frame.height } ?? 0) {
                best = scrollView
            }
            view.subviews.forEach(visit)
        }
        visit(view)
        return best
    }
    #endif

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
