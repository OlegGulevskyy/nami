import AppKit
import NamiAudio
import NamiCore
import Observation
import SwiftUI

/// Owned by the app, independently of the studio window and its focus.
@MainActor public final class RecordingIndicatorController {
    private let session: StudioSession
    private(set) var panel: NSPanel?
    private var size = RecordingIndicatorView.windowSize
    private var pointerTracking: Task<Void, Never>?

    public init(session: StudioSession) {
        self.session = session
        observeState()
    }

    private func observeState() {
        let (visible, interactive, size) = withObservationTracking {
            let card = session.phase.busy ? nil : session.commandCenter.card
            return (session.phase.busy || session.pinnedDestination != nil || session.pinNotice != nil || card != nil,
                    session.phase.cancellableFromIndicator || card != nil,
                    card.map(RecordingIndicatorView.size(card:))
                        ?? RecordingIndicatorView.size(phase: session.phase, microphoneChoices: session.microphoneChoiceCount))
        } onChange: { [weak self] in
            // Observation fires before the write. Read the committed state on
            // the next main-actor turn, then subscribe for the next transition.
            Task { @MainActor [weak self] in self?.observeState() }
        }
        self.size = size
        if visible { show(interactive: interactive) }
        else {
            pointerTracking?.cancel(); pointerTracking = nil
            panel?.orderOut(nil)
        }
    }

    private func show(interactive: Bool) {
        if panel == nil {
            let panel = RecordingIndicatorPanel(
                contentRect: NSRect(origin: .zero, size: RecordingIndicatorView.windowSize),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "Nami recording status"
            panel.level = .floating
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.canHide = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.isReleasedWhenClosed = false
            let content = IndicatorHostingView(rootView: SessionRecordingIndicator(session: session))
            // The controller sizes the panel for each state; SwiftUI must not resize it.
            content.sizingOptions = []
            panel.contentView = content
            self.panel = panel
        }
        guard let panel else { return }
        // Only the close button and microphone choices take clicks; otherwise
        // the indicator never gets in the way of the app underneath.
        panel.ignoresMouseEvents = !interactive
        followPointer()
        guard !panel.isVisible else { return }
        panel.orderFrontRegardless()
        // Polling needs no extra permission, unlike a global mouse monitor.
        pointerTracking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                self?.followPointer()
            }
        }
    }

    /// Keeps the indicator on the display with the pointer; visibleFrame clears the Dock.
    private func followPointer() {
        let pointer = NSEvent.mouseLocation
        guard let panel, let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? NSScreen.main
        else { return }
        let frame = NSRect(origin: Self.origin(in: screen.visibleFrame, size: size), size: size)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    static func origin(in visibleFrame: NSRect, size: NSSize = RecordingIndicatorView.windowSize) -> NSPoint {
        NSPoint(x: visibleFrame.midX - size.width / 2, y: visibleFrame.minY + 16)
    }
}

private final class RecordingIndicatorPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The panel never becomes key, so clicks must act without a focusing click first.
private final class IndicatorHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// SwiftUI wraps a menu section in separators; the language menu starts with its title instead.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = super.menu(for: event) else { return nil }
        while menu.items.first?.isSeparatorItem == true { menu.removeItem(at: 0) }
        while menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
        return menu
    }
}

extension StudioSession {
    var microphoneChoiceCount: Int { inputDevices.count + (offersSystemDefaultMicrophone ? 1 : 0) }

    var listeningLabel: String? {
        switch recordingMode {
        case .instruction: "Change it"
        case .dictation, .command, .translation: nil
        }
    }

    /// Dictation and translation takes show the Translate switch. Once a take stops,
    /// it shows what that take will do and no longer takes clicks.
    var indicatorTranslate: IndicatorTranslate? {
        guard recordingMode == .dictation || recordingMode == .translation,
              phase == .preparing || phase == .recording || phase == .processing else { return nil }
        return IndicatorTranslate(on: recordingMode == .translation, target: settings.translationTarget,
                                  enabled: phase == .recording)
    }
}

/// The indicator's Translate switch: the app's own Translate setting and target language.
public struct IndicatorTranslate: Equatable, Sendable {
    public var on: Bool
    public var target: String
    public var enabled: Bool

    public init(on: Bool, target: String = TranslationLanguages.defaultTarget, enabled: Bool = true) {
        self.on = on
        self.target = target
        self.enabled = enabled
    }

    var label: String { "→ " + TranslationLanguages.code(target) }
    /// How much the switch grows to name the language. Every target is a two-letter code.
    static let labelWidth = ceil(PillMetrics.text("→ FR", Geist.nsFont(.mono, size: 11, weight: .medium))) + 9
}

private struct SessionRecordingIndicator: View {
    var session: StudioSession
    var body: some View {
        RecordingIndicatorView(phase: session.phase, meter: session.waveformMeter, elapsed: session.elapsed,
                               cleaning: session.isCleaningUp, pasting: session.isPasting, destination: session.pinnedDestination?.appName,
                               notice: session.pinNotice, waitingForMicrophone: session.awaitingMicrophone,
                               microphones: session.inputDevices,
                               selectedMicrophone: session.settings.microphoneUID,
                               offersSystemDefault: session.offersSystemDefaultMicrophone,
                               microphoneIssue: session.microphoneIssue,
                               command: session.recordingMode == .command, label: session.listeningLabel,
                               translate: session.indicatorTranslate,
                               activity: session.commandCenter.activity,
                               card: session.phase.busy ? nil : session.commandCenter.card,
                               onChooseMicrophone: { session.chooseMicrophone($0) },
                               onFinish: { session.stopRecording() }, onCancel: { session.cancel() },
                               onToggleTranslate: { session.toggleTranslate(announce: false) },
                               onTranslateTarget: { session.translate(into: $0) },
                               onCardButton: { session.commandCenter.press($0) }, onDismissCard: { session.commandCenter.dismissCard() })
    }
}

/// Also used by the developer snapshot command without opening the microphone.
public struct RecordingIndicatorView: View {
    /// Wide enough for the capsule to grow when Translate shows its language.
    public static let windowSize = NSSize(width: 392, height: 72)
    static let capsuleWidth: CGFloat = 336
    static let microphoneRowHeight: CGFloat = 26
    let phase: StudioPhase
    let meter: WaveformMeter?
    let elapsed: Double
    let cleaning: Bool
    let pasting: Bool
    let destination: String?
    let notice: String?
    let waitingForMicrophone: Bool
    let microphones: [AudioInputDevice]
    let selectedMicrophone: String?
    let offersSystemDefault: Bool
    let microphoneIssue: String?
    /// Recording a command for the command center rather than dictation.
    let command: Bool
    /// Replaces "Listening", such as for an instruction to change a translation.
    let label: String?
    let translate: IndicatorTranslate?
    /// What the command center is doing, shown while it works.
    let activity: String?
    let card: CommandCard?
    let onChooseMicrophone: (String?) -> Void
    /// Stops the recording and transcribes it, like pressing the shortcut again.
    let onFinish: () -> Void
    let onCancel: () -> Void
    let onToggleTranslate: () -> Void
    let onTranslateTarget: (String) -> Void
    let onCardButton: (CommandCard.Button) -> Void
    let onDismissCard: () -> Void
    /// Snapshot only: draws the finish button as if the pointer were over it.
    let finishHovered: Bool

    public init(phase: StudioPhase, meter: WaveformMeter? = nil, elapsed: Double = 0, cleaning: Bool = false,
                pasting: Bool = false, destination: String? = nil, notice: String? = nil, waitingForMicrophone: Bool = false,
                microphones: [AudioInputDevice] = [], selectedMicrophone: String? = nil, offersSystemDefault: Bool = false,
                microphoneIssue: String? = nil, command: Bool = false, label: String? = nil,
                translate: IndicatorTranslate? = nil, activity: String? = nil, card: CommandCard? = nil,
                onChooseMicrophone: @escaping (String?) -> Void = { _ in }, onFinish: @escaping () -> Void = {},
                onCancel: @escaping () -> Void = {}, onToggleTranslate: @escaping () -> Void = {},
                onTranslateTarget: @escaping (String) -> Void = { _ in },
                onCardButton: @escaping (CommandCard.Button) -> Void = { _ in }, onDismissCard: @escaping () -> Void = {},
                finishHovered: Bool = false) {
        self.phase = phase
        self.meter = meter
        self.elapsed = elapsed
        self.cleaning = cleaning
        self.pasting = pasting
        self.destination = destination
        self.notice = notice
        self.waitingForMicrophone = waitingForMicrophone
        self.microphones = microphones
        self.selectedMicrophone = selectedMicrophone
        self.offersSystemDefault = offersSystemDefault
        self.microphoneIssue = microphoneIssue
        self.command = command
        self.label = label
        self.translate = translate
        self.activity = activity
        self.card = card
        self.onChooseMicrophone = onChooseMicrophone
        self.onFinish = onFinish
        self.onCancel = onCancel
        self.onToggleTranslate = onToggleTranslate
        self.onTranslateTarget = onTranslateTarget
        self.onCardButton = onCardButton
        self.onDismissCard = onDismissCard
        self.finishHovered = finishHovered
    }

    /// The microphone list grows with the choices, scrolling beyond five.
    public static func size(phase: StudioPhase, microphoneChoices: Int) -> NSSize {
        guard phase == .choosingMicrophone else { return windowSize }
        let rows = CGFloat(min(max(microphoneChoices, 1), 5))
        return NSSize(width: 316, height: 80 + rows * (microphoneRowHeight + 4))
    }

    static let cardTitleFont = Geist.nsFont(size: 13, weight: .semibold)
    static let cardDetailFont = Geist.nsFont(size: 12)

    /// Measures the card's text so nothing is cut off: up to three lines of title and six of detail.
    public static func size(card: CommandCard) -> NSSize {
        // Inside the 8 pt margins and 14 pt padding: the title sits between the icon and the close
        // button; the detail is indented past the icon.
        let title = textHeight(card.title, font: cardTitleFont, width: 302, maxLines: 3)
        let detail = textHeight(card.detail, font: cardDetailFont, width: 331, maxLines: 6)
        let height = 16 + 28 + max(20, title) + (detail > 0 ? 6 + detail : 0) + (card.buttons.isEmpty ? 0 : 36)
        return NSSize(width: 400, height: ceil(height))
    }

    static func textHeight(_ text: String, font: NSFont, width: CGFloat, maxLines: Int) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let line = ceil(font.ascender - font.descender + font.leading) + 1
        let measured = (text as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height
        let lines = min(maxLines, max(1, Int((measured / (line - 1)).rounded(.up))))
        return line * CGFloat(lines)
    }

    public var body: some View {
        if let card { commandCard(card) } else if phase == .choosingMicrophone { microphonePicker } else { capsule }
    }

    private var capsule: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) { capsuleContent }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(notice.map { "Nami: \($0)" }
                    ?? (phase == .recording && !waitingForMicrophone
                        ? (command ? "Nami is listening for a command" : "Nami is recording" + (destination.map { " for \($0)" } ?? ""))
                        : "Nami: \(status)"))
            if trailingControls {
                // Finish in green, discard in grey at the far edge: the colour and icon
                // say which one keeps the take.
                HStack(spacing: Self.controlSpacing) {
                    if let translate = shownTranslate {
                        TranslateSwitch(state: translate, toggle: onToggleTranslate, choose: onTranslateTarget)
                    }
                    if recordingControls {
                        FinishButton(label: command ? "Run command" : "Finish and transcribe",
                                     hovering: finishHovered, action: onFinish)
                        discardButton
                    }
                }
            }
        }
        .foregroundStyle(StudioStyle.Indicator.foreground)
        .padding(.leading, 18)
        .padding(.trailing, trailingControls ? Self.controlsTrailing : 18)
        .frame(width: Self.capsuleWidth + (shownTranslate?.on == true ? IndicatorTranslate.labelWidth : 0), height: 52)
        .background(StudioStyle.Indicator.background, in: Capsule())
        .overlay(Capsule().strokeBorder(StudioStyle.Indicator.line))
        .animation(StageStyle.morph, value: shownTranslate?.on)
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var capsuleContent: some View {
        if let notice {
            Image(systemName: "pin").foregroundStyle(StudioStyle.Indicator.quiet)
            Text(notice).font(.geist(12, .medium)).lineLimit(2).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        } else if !phase.busy, let destination {
            Image(systemName: "pin.fill").foregroundStyle(StudioStyle.Indicator.quiet)
            Text("Next transcript → \(destination)").font(.geist(13, .medium)).lineLimit(1)
            Spacer(minLength: 0)
        } else {
            // One waveform across phases, so it flows from listening into thinking.
            if live {
                Circle().fill(StudioStyle.Indicator.foreground).frame(width: 6, height: 6)
                if let destination {
                    Label(destination, systemImage: "pin.fill").font(.geist(13, .medium))
                        .lineLimit(1).truncationMode(.tail).layoutPriority(1)
                } else {
                    Text(label ?? (command ? "Command" : "Listening")).font(.geist(13, .medium)).lineLimit(1)
                }
            } else {
                if phase != .processing { ProgressView().controlSize(.small).colorScheme(.dark) }
                Text(status).font(.geist(13, .medium)).lineLimit(1)
            }
            DotMatrixWaveform(.dictation(phase: phase, waitingForMicrophone: waitingForMicrophone, meter: meter))
                .frame(minWidth: 40, maxWidth: .infinity).accessibilityHidden(true)
            if live {
                Text(String(format: "%d:%02d", Int(elapsed) / 60, Int(elapsed) % 60))
                    .font(.geistMono(12, .medium)).monospacedDigit()
                    .foregroundStyle(StudioStyle.Indicator.quiet).fixedSize()
            }
        }
    }

    private var live: Bool { phase == .recording && !waitingForMicrophone }

    private var microphonePicker: some View {
        let size = Self.size(phase: phase, microphoneChoices: microphones.count + (offersSystemDefault ? 1 : 0))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "mic.slash").font(.system(size: 14, weight: .medium))
                    .foregroundStyle(StudioStyle.Indicator.quiet)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Choose a microphone").font(.geist(13, .semibold))
                    Text(microphoneIssue ?? "Recording starts once you pick one.")
                        .font(.geist(11)).foregroundStyle(StudioStyle.Indicator.quiet)
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                closeButton(label: "Cancel recording")
            }
            .frame(height: 36)
            if microphones.isEmpty {
                Text("No microphones found. Plug one in to continue.")
                    .font(.geist(12)).lineLimit(2).foregroundStyle(StudioStyle.Indicator.quiet)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        if offersSystemDefault { microphoneRow("System default", uid: nil) }
                        ForEach(microphones) { microphoneRow($0.name, uid: $0.id) }
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .foregroundStyle(StudioStyle.Indicator.foreground)
        .padding(12)
        .frame(width: size.width - 16, height: size.height - 16)
        .background(StudioStyle.Indicator.background, in: RoundedRectangle(cornerRadius: StudioStyle.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: StudioStyle.cardRadius).strokeBorder(StudioStyle.Indicator.line))
        .frame(width: size.width, height: size.height)
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Nami needs a microphone")
    }

    private func microphoneRow(_ name: String, uid: String?) -> some View {
        Button { onChooseMicrophone(uid) } label: {
            HStack(spacing: 8) {
                Image(systemName: uid == nil ? "mic" : "mic.fill").font(.system(size: 11))
                    .foregroundStyle(StudioStyle.Indicator.quiet).frame(width: 14)
                Text(name).font(.geist(12, .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if uid != nil && uid == selectedMicrophone {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(StudioStyle.Indicator.foreground)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Self.microphoneRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(IndicatorRowButtonStyle())
        .accessibilityLabel("Record with \(name)")
    }

    private var recordingControls: Bool { notice == nil && phase == .recording }
    private var shownTranslate: IndicatorTranslate? { notice == nil ? translate : nil }
    private var trailingControls: Bool { recordingControls || shownTranslate != nil }

    static let recordingControlSize: CGFloat = 26
    static let controlSpacing: CGFloat = 10
    static let controlsTrailing: CGFloat = 12

    private var discardButton: some View {
        Button(action: onCancel) {
            Image(systemName: "trash").font(.system(size: 11, weight: .medium))
                .foregroundStyle(StudioStyle.Indicator.quiet)
                .frame(width: Self.recordingControlSize, height: Self.recordingControlSize)
                .background(StudioStyle.Indicator.fill, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Discard recording (Esc)")
        .accessibilityLabel("Discard recording")
    }

    private func closeButton(label: String) -> some View {
        Button(action: onCancel) {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                .foregroundStyle(StudioStyle.Indicator.foreground)
                .frame(width: 20, height: 20)
                .background(StudioStyle.Indicator.fill, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("\(label) (Esc)")
        .accessibilityLabel(label)
    }

    private var status: String {
        if !phase.busy, let destination { return "Next transcript goes to \(destination)" }
        if phase == .recording && waitingForMicrophone { return "Waiting for microphone…" }
        if phase == .processing, let activity { return activity }
        return switch phase {
        case .preparing: "Getting ready…"
        case .cancelling: "Cancelling…"
        default: pasting ? "Pasting…" : cleaning ? "Cleaning up…" : "Transcribing…"
        }
    }
}

extension RecordingIndicatorView {
    fileprivate func commandCard(_ card: CommandCard) -> some View {
        let size = Self.size(card: card)
        let icon = switch card.tone {
        case .done: "checkmark.circle"
        case .info: "text.bubble"
        case .problem: "exclamationmark.triangle"
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: icon).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(card.tone == .problem ? StudioStyle.Indicator.problem : StudioStyle.Indicator.quiet)
                    .frame(width: 16)
                Text(card.title).font(Font(Self.cardTitleFont)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(action: onDismissCard) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                        .frame(width: 20, height: 20)
                        .background(StudioStyle.Indicator.fill, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).accessibilityLabel("Dismiss")
            }
            if !card.detail.isEmpty {
                Text(card.detail).font(Font(Self.cardDetailFont)).lineLimit(6).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(StudioStyle.Indicator.quiet).padding(.leading, 25)
            }
            if !card.buttons.isEmpty {
                HStack(spacing: 8) {
                    ForEach(card.buttons, id: \.self) { button in
                        Button { onCardButton(button) } label: {
                            Text(button.title).font(.geist(12, .medium))
                                .padding(.horizontal, 10).frame(height: 24).contentShape(Rectangle())
                        }
                        .buttonStyle(IndicatorRowButtonStyle())
                    }
                }
                .padding(.leading, 25).padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(StudioStyle.Indicator.foreground)
        .padding(14)
        .frame(width: size.width - 16, height: size.height - 16, alignment: .topLeading)
        .background(StudioStyle.Indicator.background, in: RoundedRectangle(cornerRadius: StudioStyle.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: StudioStyle.cardRadius).strokeBorder(StudioStyle.Indicator.line))
        .frame(width: size.width, height: size.height)
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Nami command: \(card.title)")
    }
}

/// 文A turns Translate on or off for this take; on, it names the language, which a right-click changes.
private struct TranslateSwitch: View {
    let state: IndicatorTranslate
    let toggle: () -> Void
    let choose: (String) -> Void

    private var name: String { LanguageNames.english(state.target) ?? TranslationLanguages.code(state.target) }

    var body: some View {
        let size = RecordingIndicatorView.recordingControlSize
        Button(action: toggle) {
            HStack(spacing: 0) {
                TranslateGlyph().stroke(style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                    .frame(width: 15, height: 15)
                    .frame(width: size, height: size)
                Text(state.label).font(.geistMono(11, .medium)).fixedSize()
                    .frame(width: state.on ? IndicatorTranslate.labelWidth : 0, alignment: .leading)
                    .opacity(state.on ? 1 : 0)
                    .clipped()
            }
            .foregroundStyle(state.on ? StudioStyle.Indicator.foreground : StudioStyle.Indicator.quiet.opacity(0.5))
            .background(state.on ? StudioStyle.Indicator.pressed : StudioStyle.Indicator.fill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!state.enabled)
        .opacity(state.enabled ? 1 : 0.7)
        .contextMenu {
            Section("Translate into") {
                ForEach(TranslationLanguages.targets, id: \.self) { code in
                    Toggle(LanguageNames.english(code) ?? code,
                           isOn: Binding(get: { code == state.target }, set: { _ in choose(code) }))
                }
            }
        }
        .help(state.on ? "Translate into \(name) · right-click for another language" : "Translate this take")
        .accessibilityLabel("Translate")
        .accessibilityValue(state.on ? "On, into \(name)" : "Off")
    }
}

/// Green-tinted at rest; on hover it fills with green from the bottom.
private struct FinishButton: View {
    let label: String
    let action: () -> Void
    @State private var hovering: Bool

    init(label: String, hovering: Bool = false, action: @escaping () -> Void) {
        self.label = label
        self.action = action
        _hovering = State(initialValue: hovering)
    }

    var body: some View {
        let size = RecordingIndicatorView.recordingControlSize
        Button(action: action) {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy))
                .foregroundStyle(hovering ? StudioStyle.Indicator.background : StudioStyle.Indicator.confirm)
                .frame(width: size, height: size)
                .background {
                    ZStack {
                        Circle().fill(StudioStyle.Indicator.confirm.opacity(0.18))
                        StudioStyle.Indicator.confirm
                            .scaleEffect(x: 1, y: hovering ? 1 : 0, anchor: .bottom)
                            .clipShape(Circle())
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background(HoverTracker { inside in
            withAnimation(.easeOut(duration: 0.22)) { hovering = inside }
        })
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The panel never becomes key and Nami is usually in the background while you dictate
/// elsewhere, so hover uses an always-active tracking area rather than `onHover`.
private struct HoverTracker: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView { TrackingView(onChange: onChange) }
    func updateNSView(_ view: TrackingView, context: Context) { view.onChange = onChange }

    final class TrackingView: NSView {
        var onChange: (Bool) -> Void

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self))
        }

        override func mouseEntered(with event: NSEvent) { onChange(true) }
        override func mouseExited(with event: NSEvent) { onChange(false) }
        /// Tracks the pointer only; clicks go to the button above it.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private struct IndicatorRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? StudioStyle.Indicator.pressed : StudioStyle.Indicator.fill,
                        in: RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
    }
}
