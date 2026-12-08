import AppKit
import KeyboardShortcuts
import ServiceManagement
import SwiftUI

public struct StudioSettingsView: View {
    public enum Page: String, CaseIterable {
        case general = "General", shortcuts = "Shortcuts"
    }

    @Bindable private var session: StudioSession
    @Bindable private var modifierShortcut: ModifierRecordingShortcut
    private let page: Page
    /// Read off the main thread: the status is a synchronous XPC call.
    @State private var loginStatus: SMAppService.Status?
    @Environment(\.studioPageVisible) private var visible
    @State private var loginError: String?
    /// The helpers folder holding the bundled command-line tools; nil when this build has none.
    @State private var skillTools: URL?
    @State private var skillStatuses: [String: AgentSkillStatus] = [:]
    @State private var skillConfirmation: SkillConfirmation?
    @State private var skillsError: String?
    @State private var storage: StorageUsage?
    @State private var setupExpanded = false
    @Environment(\.openWindow) private var openWindow

    public init(session: StudioSession, page: Page = .general) {
        self.session = session
        self.modifierShortcut = session.modifierShortcut
        self.page = page
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StudioStyle.sectionSpacing) {
                switch page {
                case .general: general
                case .shortcuts: shortcuts
                }
                if let error = session.errorMessage { ErrorLine(message: error) }
            }
            .studioPageColumn()
        }
        .onStudioPageVisibility(appear: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if visible { refresh() }
        }
    }

    @ViewBuilder private var general: some View {
        StudioSection("Recording") {
            StudioCard {
                StudioRow(icon: "mic", title: "Microphone") {
                    StudioMenu(value: session.inputName) {
                        Button("System default") { session.settings.microphoneUID = nil }
                        ForEach(session.inputDevices) { device in
                            Button {
                                session.settings.microphoneUID = device.id
                            } label: {
                                if session.settings.microphoneUID == device.id { Label(device.name, systemImage: "checkmark") }
                                else { Text(device.name) }
                            }
                        }
                        Divider()
                        Button("Refresh microphones") { session.refreshInput() }
                        Button("Change in Sound Settings…") { openSoundSettings() }
                    }
                    .frame(maxWidth: 260, alignment: .trailing)
                    .accessibilityLabel("Microphone: \(session.inputName)")
                }
                if let volume = session.inputVolume {
                    StudioRow(icon: "speaker.wave.2", title: "Input volume") {
                        Slider(value: Binding(get: { volume }, set: { session.setInputVolume($0) }), in: 0...1)
                            .controlSize(.small).frame(width: 160)
                            .accessibilityLabel("Input volume")
                        Text("\(Int((volume * 100).rounded()))%").font(.geistMono(12))
                            .foregroundStyle(StudioStyle.quiet).frame(width: 36, alignment: .trailing)
                    }
                }
            }
        }.disabled(session.phase.busy)
        StudioSection("History") {
            StudioCard {
                StudioRow(icon: "clock.arrow.circlepath", title: "Recording history") {
                    Button("Show folder") { NSWorkspace.shared.open(session.historyDirectory) }
                        .buttonStyle(.studioSecondary)
                }
                StudioToggleRow(icon: "square.and.arrow.down", title: "Save extra audio copies", isOn: $session.settings.saveAudio)
                if session.settings.saveAudio {
                    StudioRow(icon: "folder", title: "Save to") {
                        RowValue(text: (session.settings.audioDirectory as NSString).abbreviatingWithTildeInPath)
                            .frame(maxWidth: 260, alignment: .trailing)
                            .help(session.settings.audioDirectory)
                        Button("Choose…", action: chooseAudioFolder).buttonStyle(.studioSecondary)
                    }
                }
            }
        }.disabled(session.phase.busy)
        StudioSection("Appearance") {
            StudioCard {
                StudioRow(icon: "circle.lefthalf.filled", title: "Theme") {
                    StudioMenu(value: session.settings.appearance.title) {
                        ForEach(StudioAppearance.allCases, id: \.self) { appearance in
                            Button {
                                session.settings.appearance = appearance
                            } label: {
                                if session.settings.appearance == appearance { Label(appearance.title, systemImage: "checkmark") }
                                else { Text(appearance.title) }
                            }
                        }
                    }
                    .accessibilityLabel("Theme: \(session.settings.appearance.title)")
                }
                StudioRow(icon: "record.circle", title: "Record button") {
                    StudioSegmentedPicker(label: "Record button", selection: $session.settings.recordButton,
                                          options: RecordButtonStyle.allCases, title: \.title)
                        .frame(width: 160)
                }
                StudioRow(icon: "textformat", title: "Transcript font") {
                    StudioMenu(value: session.settings.transcriptFont.title) {
                        ForEach(TranscriptFont.allCases, id: \.self) { typeface in
                            Button {
                                session.settings.transcriptFont = typeface
                            } label: {
                                if session.settings.transcriptFont == typeface { Label(typeface.title, systemImage: "checkmark") }
                                else { Text(typeface.title) }
                            }
                        }
                    }
                    .accessibilityLabel("Transcript font: \(session.settings.transcriptFont.title)")
                }
                Text("A thought worth keeping. Let’s meet at 10:30, share a few ideas, and make something great together.")
                    .font(session.settings.transcriptFont.font).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(StudioStyle.rowPadding)
                    .cardRow()
            }
        }
        StudioSection("App") {
            StudioCard {
                StudioToggleRow(icon: "power", title: "Launch at login", isOn: Binding(
                    get: { loginStatus == .enabled },
                    set: { setLaunchAtLogin($0) }
                ))
                if loginStatus == .requiresApproval {
                    StudioRow(icon: "exclamationmark.circle", title: "Needs approval") {
                        Button("Allow in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                            .buttonStyle(.studioSecondary)
                    }
                }
                if let loginError { ErrorLine(message: loginError).rowFrame().cardRow() }
                updateSettings
            }
        }
        StudioSection("Storage") { StudioCard { storageRows } }
        StudioSection("Agent skills") {
            StudioCard {
                StudioRow(icon: "folder", title: "Install to") {
                    StudioMenu(value: skillsFolderTitle) {
                        Button("Claude Code") { session.settings.skillsFolder = "" }
                        Button("Other agents") { session.settings.skillsFolder = AgentSkillInstaller.agentsFolder.path }
                        Button("Choose folder…", action: chooseSkillsFolder)
                        Divider()
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([skillsFolder]) }
                            .disabled(!FileManager.default.fileExists(atPath: skillsFolder.path))
                    }
                    .help((skillsFolder.path as NSString).abbreviatingWithTildeInPath)
                    .accessibilityLabel("Install skills to \(skillsFolder.path)")
                }
                ForEach(AgentSkill.bundled) { skill in skillRow(skill) }
                if skillTools == nil {
                    Text("This build doesn’t include Nami’s command-line tools, so skills can’t be installed.")
                        .font(.geist(12)).foregroundStyle(StudioStyle.quiet)
                        .rowFrame().cardRow()
                }
                if let skillsError { ErrorLine(message: skillsError).rowFrame().cardRow() }
            }
        }
        .onChange(of: session.settings.skillsFolder) { refreshSkills() }
        .confirmationDialog(skillConfirmation?.title ?? "", isPresented: Binding(
            get: { skillConfirmation != nil }, set: { if !$0 { skillConfirmation = nil } }
        ), titleVisibility: .visible, presenting: skillConfirmation) { confirmation in
            switch confirmation {
            case .remove(let skill): Button("Remove", role: .destructive) { changeSkill(skill) { try $0.remove(skill) } }
            case .replace(let skill): Button("Replace", role: .destructive) { changeSkill(skill) { try $0.install(skill) } }
            }
        } message: { confirmation in
            Text(confirmation.message)
        }
        StudioSection("Labs") {
            StudioCard {
                StudioToggleRow(icon: "flask", title: "Labs", isOn: $session.settings.labsEnabled)
                if session.settings.labsEnabled {
                    StudioRow(icon: "macwindow", title: "Labs window") {
                        Button("Open") { openWindow(id: LabsView.windowID) }
                            .buttonStyle(.studioSecondary)
                            .help("Open Labs (\(LabsView.shortcutLabel))")
                    }
                }
            }
        }
        StudioSection("Setup") { permissions }
        StudioSection("About") {
            StudioCard {
                VersionRow(runs: session.runs) { text in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
        }
    }

    @ViewBuilder private var storageRows: some View {
        if let storage {
            ForEach(storage.items) { item in
                StudioRow(icon: storageSymbol(item.title), title: item.title) {
                    RowValue(text: ModelFiles.sizeLabel(item.bytes), tone: .mono)
                    Button { NSWorkspace.shared.activateFileViewerSelecting(item.folders) } label: { Image(systemName: "folder") }
                        .buttonStyle(.studioIcon)
                        .disabled(!item.folders.contains { FileManager.default.fileExists(atPath: $0.path) })
                        .help("\(item.detail). Show in Finder").accessibilityLabel("Show \(item.title) in Finder")
                }
            }
            StudioRow(title: "Total") {
                Text(ModelFiles.sizeLabel(storage.total)).font(.geistMono(12, .semibold)).foregroundStyle(StudioStyle.ink)
                    .padding(.trailing, 36)
            }
        } else {
            StudioRow(title: "Measuring…") { ProgressView().controlSize(.small) }
        }
    }

    private func storageSymbol(_ title: String) -> String {
        switch title {
        case "Models": "cpu"
        case "Recording history": "clock.arrow.circlepath"
        case "Caches": "archivebox"
        default: "doc"
        }
    }

    private func refreshStorage() {
        let history = session.historyDirectory
        Task { storage = await Task.detached(priority: .utility) { StorageUsage.measure(history: history) }.value }
    }

    private func skillRow(_ skill: AgentSkill) -> some View {
        let status = skillStatuses[skill.name] ?? .notInstalled
        return StudioRow(icon: "puzzlepiece.extension", title: skill.title) {
            if let detail = skillDetail(status, bundled: skill.version) {
                RowValue(text: detail).help(detail)
            }
            switch status {
            case .notInstalled:
                Button("Install") { changeSkill(skill) { try $0.install(skill) } }
                    .buttonStyle(.studioSecondary).accessibilityLabel("Install \(skill.name)")
            case .outdated:
                Button("Update") { changeSkill(skill) { try $0.install(skill) } }
                    .buttonStyle(.studioSecondary).accessibilityLabel("Update \(skill.name)")
            case .changed, .newer:
                Button("Reinstall") { skillConfirmation = .replace(skill) }
                    .buttonStyle(.studioSecondary).accessibilityLabel("Reinstall \(skill.name)")
            case .current:
                RowValue(text: "Installed", tone: .success)
            }
            if status != .notInstalled {
                Button { skillConfirmation = .remove(skill) } label: { Image(systemName: "trash") }
                    .buttonStyle(.studioIcon)
                    .help("Remove skill").accessibilityLabel("Remove \(skill.name)")
            }
        }
        .disabled(skillTools == nil)
    }

    private func skillDetail(_ status: AgentSkillStatus, bundled: Int) -> String? {
        switch status {
        case .notInstalled, .current: nil
        case .outdated: "Version \(bundled) available"
        case .changed: "Modified locally or installed from another location"
        case .newer(let installed): "Version \(installed) installed; this app includes version \(bundled)"
        }
    }

    private var skillsFolder: URL {
        session.settings.skillsFolder.isEmpty ? AgentSkillInstaller.claudeCodeFolder
            : URL(fileURLWithPath: (session.settings.skillsFolder as NSString).expandingTildeInPath, isDirectory: true)
    }

    private var skillsFolderTitle: String {
        switch skillsFolder.standardizedFileURL {
        case AgentSkillInstaller.claudeCodeFolder.standardizedFileURL: "Claude Code"
        case AgentSkillInstaller.agentsFolder.standardizedFileURL: "Other agents"
        default: "Custom folder"
        }
    }

    private func refreshSkills() {
        skillTools = AgentSkillInstaller.bundledTools
        guard let skillTools else { skillStatuses = [:]; return }
        let installer = AgentSkillInstaller(folder: skillsFolder, tools: skillTools)
        skillStatuses = Dictionary(uniqueKeysWithValues: AgentSkill.bundled.map { ($0.name, installer.status($0)) })
    }

    private func changeSkill(_ skill: AgentSkill, _ change: (AgentSkillInstaller) throws -> Void) {
        guard let skillTools else { return }
        do {
            try change(AgentSkillInstaller(folder: skillsFolder, tools: skillTools))
            skillsError = nil
        } catch {
            skillsError = "Could not change \(skill.name). \(error.localizedDescription)"
        }
        refreshSkills()
    }

    @ViewBuilder private var shortcuts: some View {
        StudioSection("Pin input") {
            StudioCard { shortcutRow("Pin / unpin input", name: .pinDestination) }
        }.disabled(session.phase.busy)
        StudioSection("Recording") {
            StudioCard {
                StudioToggleRow(title: "Option–Command taps", isOn: $modifierShortcut.enabled)
                if session.modifierShortcut.enabled {
                    StudioRow(title: "Start recording") { StudioKeycap(text: "⌥⌘ twice") }
                    StudioRow(title: "Stop & transcribe") { StudioKeycap(text: "⌥⌘ once") }
                    if !session.modifierShortcut.isListening {
                        ErrorLine(message: session.modifierShortcut.message) {
                            Button("Allow Input Monitoring…", action: session.modifierShortcut.requestPermission)
                                .buttonStyle(.studioSecondary)
                        }
                        .rowFrame().cardRow()
                    }
                }
                Group {
                    shortcutRow("Start / stop recording", name: .toggleRecording)
                    shortcutRow("Start recording", name: .startRecording)
                    shortcutRow("Stop & transcribe", name: .stopRecording)
                }.disabled(session.modifierShortcut.enabled)
            }
        }.disabled(session.phase.busy)
        StudioSection("Command center") {
            StudioCard {
                StudioToggleRow(title: "Right Command taps", isOn: $modifierShortcut.commandTapEnabled)
                if session.modifierShortcut.commandTapEnabled {
                    StudioRow(title: "Start command") { StudioKeycap(text: "Right ⌘ twice") }
                    StudioRow(title: "Run command") { StudioKeycap(text: "Right ⌘ once") }
                    if !session.modifierShortcut.isListening && !session.modifierShortcut.enabled {
                        StudioRow(title: "Input Monitoring") {
                            Button("Allow Input Monitoring…", action: session.modifierShortcut.requestPermission)
                                .buttonStyle(.studioSecondary)
                        }
                    }
                }
                shortcutRow("Start / stop command", name: .commandCenter)
                StudioRow(title: "T3 Code") { t3CodeControl }
                StudioRow(title: "Language model") { commandModelControl }
                if let problem = session.commandCenter.t3Problem {
                    ErrorLine(message: problem).rowFrame().cardRow()
                }
            }
        }
        StudioSection("Translate") {
            StudioCard {
                if session.modifierShortcut.enabled {
                    StudioRow(title: "Turn Translate on or off") { StudioKeycap(text: "⇧⌥⌘ twice") }
                }
                shortcutRow("Translate on / off", name: .toggleTranslate)
            }
        }
        StudioSection("In Nami") {
            StudioCard {
                ForEach(StudioView.Page.sheetSections, id: \.self) { section in
                    StudioRow(title: "Show \(section.railTitle)") { StudioKeycap(text: section.shortcutLabel ?? "") }
                }
                StudioRow(title: "Show these numbers") { StudioKeycap(text: "Hold ⌘") }
                StudioRow(title: "Open Settings") { StudioKeycap(text: "⌘,") }
                StudioRow(title: "Search transcripts") { StudioKeycap(text: "⌘F") }
                StudioRow(title: "Start / stop recording") { StudioKeycap(text: "⌘R") }
                StudioRow(title: "Import audio") { StudioKeycap(text: "⌘O") }
                StudioRow(title: "Close Settings / cancel") { StudioKeycap(text: "Esc") }
            }
        }
    }

    @ViewBuilder private var t3CodeControl: some View {
        let center = session.commandCenter
        if center.connecting {
            ProgressView().controlSize(.small)
        } else if center.t3Connected == true {
            RowValue(text: "Connected", tone: .success)
            Button("Disconnect", action: center.disconnectT3Code).buttonStyle(.studioSecondary)
        } else {
            Button("Connect", action: center.connectT3Code).buttonStyle(.studioSecondary)
        }
    }

    @ViewBuilder private var commandModelControl: some View {
        let cleanup = session.cleanupService
        if cleanup.downloadingEngine == .qwen4 {
            ProgressView().controlSize(.small)
            RowValue(text: "Downloading")
        } else if cleanup.isInstalled(.qwen4) {
            RowValue(text: "Qwen 3 4B ready", tone: .success)
        } else {
            Button("Download Qwen 3 4B") { cleanup.downloadQwen(.qwen4) }
                .buttonStyle(.studioSecondary).disabled(cleanup.managingModels)
                .help("About 2.3 GB")
        }
    }

    private func shortcutRow(_ title: String, name: KeyboardShortcuts.Name) -> some View {
        StudioRow(title: title) {
            KeyboardShortcuts.Recorder(for: name)
                .shortcutValidation { shortcut in
                    if RecordingShortcuts.assignable.contains(where: { $0 != name && KeyboardShortcuts.getShortcut(for: $0) == shortcut }) {
                        return .disallow(reason: "This shortcut is already assigned to another Nami action. Choose different keys, or clear the other shortcut first.")
                    }
                    return .allow
                }
                .fixedSize()
                .accessibilityLabel(title)
        }
    }

    @ViewBuilder private var permissions: some View {
        let fold = SetupFold(permissions: session.permissions, expanded: setupExpanded)
        StudioCard {
            if fold.showsSummary { setupSummary(expanded: fold.expanded) }
            if fold.showsPermissions {
                permissionRow(.microphone, granted: session.permissions.microphone == .authorized,
                              status: microphonePermissionStatus) {
                    Task { await session.permissions.resolveMicrophone() }
                }
                permissionRow(.inputMonitoring, granted: session.permissions.inputMonitoring) {
                    session.permissions.resolveInputMonitoring()
                }
                permissionRow(.accessibility, granted: session.permissions.accessibility) {
                    session.permissions.resolveAccessibility()
                }
            }
            if session.permissions.microphone == .restricted {
                ErrorLine(message: "Microphone access is restricted on this Mac. Contact your administrator to change it.")
                    .rowFrame().cardRow()
            }
            if let error = session.permissions.settingsError {
                ErrorLine(message: error).rowFrame().cardRow()
            }
        }
        .disabled(session.permissions.requestingMicrophone)
    }

    private func setupSummary(expanded: Bool) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { setupExpanded.toggle() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14)).foregroundStyle(StudioStyle.success)
                    .frame(width: 18)
                Text("Setup complete").font(.geist(14)).foregroundStyle(StudioStyle.ink)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(StudioStyle.quiet)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
            .rowFrame()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .cardRow()
        .accessibilityLabel("Setup complete")
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .accessibilityHint("Shows Microphone, Input Monitoring and Accessibility")
    }

    private var microphonePermissionStatus: String? {
        switch session.permissions.microphone {
        case .authorized, .notDetermined: nil
        case .restricted: "Restricted"
        default: "Not allowed"
        }
    }

    private func permissionRow(_ pane: StudioPermissions.Pane, granted: Bool, status: String? = nil,
                               allow: @escaping () -> Void) -> some View {
        let restricted = pane == .microphone && session.permissions.microphone == .restricted
        return HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 14))
                .foregroundStyle(granted ? StudioStyle.success : StudioStyle.quiet)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(pane.title).font(.geist(14)).foregroundStyle(StudioStyle.ink)
                .accessibilityValue(granted ? "Allowed" : status ?? "Not allowed")
            Spacer(minLength: 8)
            if let status { RowValue(text: status) }
            if granted || restricted {
                Button("Manage…") { session.permissions.showSettings(pane) }
                    .buttonStyle(.studioSecondary)
                    .accessibilityLabel("Manage \(pane.title) in System Settings")
            } else {
                Button(pane == .microphone && session.permissions.requestingMicrophone ? "Waiting…" : "Allow…", action: allow)
                    .buttonStyle(.studioPrimary)
                    .accessibilityLabel("Allow \(pane.title)")
            }
        }
        .rowFrame()
        .cardRow()
    }

    @ViewBuilder private var updateSettings: some View {
        if let updates = session.updates {
            StudioToggleRow(icon: "arrow.triangle.2.circlepath", title: "Check for updates automatically", isOn: Binding(
                get: { updates.automaticallyChecks }, set: { updates.setAutomaticallyChecks($0) }
            )).disabled(!updates.available)
            StudioRow(icon: "arrow.down.circle", title: "Software updates") {
                if let status = updates.status ?? (session.busyForUpdate ? "Available after the current task finishes." : nil) {
                    RowValue(text: status).help(status)
                }
                Button("Check for Updates…", action: updates.checkForUpdates)
                    .buttonStyle(.studioSecondary)
                    .disabled(!updates.canCheckForUpdates || session.busyForUpdate)
            }
        } else {
            StudioRow(icon: "arrow.down.circle", "Software updates", value: "Unavailable in this preview")
        }
    }

    private func chooseAudioFolder() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { session.settings.audioDirectory = url.path }
    }
    private func chooseSkillsFolder() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.showsHiddenFiles = true
        panel.directoryURL = skillsFolder
        panel.message = "Choose the skills folder your coding agent reads, such as ~/.claude/skills."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        session.settings.skillsFolder = url.standardizedFileURL == AgentSkillInstaller.claudeCodeFolder.standardizedFileURL ? "" : url.path
    }
    private func openSoundSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") { NSWorkspace.shared.open(url) }
    }
    /// Only what this page shows, so switching to it stays quick.
    private func refresh() {
        switch page {
        case .general:
            session.permissions.refresh()
            session.refreshInput()
            Task { loginStatus = await Task.detached { SMAppService.mainApp.status }.value }
            refreshSkills()
            refreshStorage()
        case .shortcuts:
            session.modifierShortcut.refresh()
            session.commandCenter.refreshConnection()
            session.cleanupService.refreshAvailability()
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch { loginError = "Could not update login settings. \(error.localizedDescription)" }
        loginStatus = SMAppService.mainApp.status
    }
}

/// Setup folds into one row once every permission is granted, and opens again when one is missing.
struct SetupFold: Equatable {
    let complete: Bool
    let expanded: Bool

    @MainActor init(permissions: StudioPermissions, expanded: Bool) {
        complete = !permissions.needsSetup
        self.expanded = expanded
    }

    var showsSummary: Bool { complete }
    var showsPermissions: Bool { !complete || expanded }
}

private enum SkillConfirmation {
    case remove(AgentSkill), replace(AgentSkill)

    var title: String {
        switch self {
        case .remove(let skill): "Remove the \(skill.name) skill?"
        case .replace(let skill): "Replace the \(skill.name) skill?"
        }
    }

    var message: String {
        switch self {
        case .remove: "Coding agents will no longer know how to use it. Its folder is moved to the Trash."
        case .replace: "The installed skill differs from this app’s version. Any edits to it will be lost."
        }
    }
}
