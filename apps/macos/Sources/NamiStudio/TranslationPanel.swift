import AppKit
import NamiCore
import Observation
import SwiftUI

/// Shows the translation panel near the recording indicator. The panel takes keyboard focus
/// without activating Nami, so Return, Esc and ⌘C work while the app underneath stays in front.
@MainActor public final class TranslationPanelController {
    private let session: StudioSession
    /// Off in tests, which must never take keyboard focus from someone using the Mac.
    private let takesFocus: Bool
    private(set) var panel: TranslationPanelWindow?
    private var size = NSSize.zero
    private var lift: CGFloat = 0
    private var screen: NSScreen?
    private var wasOpen = false

    public init(session: StudioSession, takesFocus: Bool = true) {
        self.session = session
        self.takesFocus = takesFocus
        observeState()
    }

    private func observeState() {
        let (open, size, lift) = withObservationTracking {
            let translation = session.translation
            let size: NSSize? = translation.isOpen ? TranslationPanelView.size(text: translation.state.text ?? "",
                                                                                failure: translation.state.failure)
                : translation.notice.map(TranslationNoticeView.size(for:))
            return (translation.isOpen, size, session.indicatorHeight)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeState() }
        }
        self.lift = lift
        defer { wasOpen = open }
        guard let size else {
            panel?.orderOut(nil)
            screen = nil
            return
        }
        self.size = size
        show(open: open)
    }

    private func show(open: Bool) {
        if panel == nil {
            let panel = TranslationPanelWindow(contentRect: NSRect(origin: .zero, size: size),
                                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "Nami translation"
            panel.level = .floating
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.isReleasedWhenClosed = false
            panel.onKey = { [weak self] key in self?.handle(key) ?? false }
            let content = TranslationHostingView(rootView: SessionTranslationPanel(session: session))
            content.sizingOptions = []
            panel.contentView = content
            self.panel = panel
        }
        guard let panel else { return }
        // A notice must not keep the keyboard: hiding hands it back to the app underneath.
        if !open, panel.isKeyWindow { panel.orderOut(nil) }
        panel.ignoresMouseEvents = !open
        panel.acceptsKeys = open
        if !panel.isVisible || screen == nil {
            let pointer = NSEvent.mouseLocation
            screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        }
        if let screen {
            let frame = NSRect(origin: Self.origin(in: screen.visibleFrame, size: size, lift: lift), size: size)
            if panel.frame != frame { panel.setFrame(frame, display: true) }
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        // Only when it opens: clicking into another app afterwards keeps the keyboard there.
        if open, !wasOpen, takesFocus { panel.makeKey() }
    }

    static func origin(in visibleFrame: NSRect, size: NSSize, lift: CGFloat) -> NSPoint {
        NSPoint(x: visibleFrame.midX - size.width / 2, y: visibleFrame.minY + 16 + max(0, lift - 6))
    }

    func handle(_ key: TranslationKey) -> Bool {
        let translation = session.translation
        guard translation.isOpen else { return false }
        guard !session.instructionBusy || key == .dismiss else { return true }
        switch key {
        case .insert: session.insertTranslation()
        case .copy: session.copyTranslation()
        case .dismiss: translation.dismiss()
        case .previous: translation.goBack()
        case .next: translation.goForward()
        case .flip:
            guard translation.hasTranslation, !translation.isTranslating else { return true }
            translation.showOriginal(!translation.state.showingOriginal)
        }
        return true
    }
}

extension StudioSession {
    /// The recording indicator's height while it shows, so the translation panel sits above it.
    var indicatorHeight: CGFloat {
        if !phase.busy, let card = commandCenter.card { return RecordingIndicatorView.size(card: card).height }
        guard phase.busy || pinnedDestination != nil || pinNotice != nil else { return 0 }
        return RecordingIndicatorView.size(phase: phase, microphoneChoices: microphoneChoiceCount).height
    }

    var instructionBusy: Bool { phase.busy && recordingMode == .instruction }
}

enum TranslationKey: Equatable {
    case insert, copy, dismiss, previous, next, flip

    init?(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?) {
        let modifiers = modifiers.intersection([.command, .control, .option])
        if modifiers == .command {
            guard keyCode == 8 || characters == "c" else { return nil }
            self = .copy
            return
        }
        guard modifiers.isEmpty else { return nil }
        switch keyCode {
        case 36, 76: self = .insert
        case 53: self = .dismiss
        case 123: self = .previous
        case 124: self = .next
        case 48: self = .flip
        default: return nil
        }
    }

    init?(_ event: NSEvent) {
        self.init(keyCode: event.keyCode, modifiers: event.modifierFlags, characters: event.charactersIgnoringModifiers)
    }
}

final class TranslationPanelWindow: NSPanel {
    var onKey: ((TranslationKey) -> Bool)?
    var acceptsKeys = false

    override var canBecomeKey: Bool { acceptsKeys }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let key = TranslationKey(event), onKey?(key) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let key = TranslationKey(event), key == .copy, onKey?(key) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    @objc func copy(_ sender: Any?) { _ = onKey?(.copy) }
}

private final class TranslationHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct SessionTranslationPanel: View {
    var session: StudioSession

    var body: some View {
        let translation = session.translation
        if translation.isOpen {
            TranslationPanelView(
                state: translation.state, listening: session.instructionBusy,
                actions: TranslationPanelActions(
                    insert: { session.insertTranslation() },
                    copy: { session.copyTranslation() },
                    close: { translation.close() },
                    showOriginal: { translation.showOriginal($0) },
                    previous: { translation.goBack() },
                    next: { translation.goForward() },
                    adjust: { translation.adjust($0) },
                    retry: { translation.retry() },
                    retarget: { session.retargetTranslation($0) },
                    instruction: {
                        if session.instructionBusy { session.stopRecording() } else { session.startRecording() }
                    }))
        } else if let notice = translation.notice {
            TranslationNoticeView(text: notice)
        }
    }
}

public struct TranslationPanelActions {
    var insert: () -> Void = {}
    var copy: () -> Void = {}
    var close: () -> Void = {}
    var showOriginal: (Bool) -> Void = { _ in }
    var previous: () -> Void = {}
    var next: () -> Void = {}
    var adjust: (TranslationRequest) -> Void = { _ in }
    var retry: () -> Void = {}
    var retarget: (String) -> Void = { _ in }
    var instruction: () -> Void = {}

    public init() {}

    init(insert: @escaping () -> Void, copy: @escaping () -> Void, close: @escaping () -> Void,
         showOriginal: @escaping (Bool) -> Void, previous: @escaping () -> Void, next: @escaping () -> Void,
         adjust: @escaping (TranslationRequest) -> Void, retry: @escaping () -> Void,
         retarget: @escaping (String) -> Void, instruction: @escaping () -> Void) {
        self.insert = insert; self.copy = copy; self.close = close; self.showOriginal = showOriginal
        self.previous = previous; self.next = next; self.adjust = adjust; self.retry = retry
        self.retarget = retarget; self.instruction = instruction
    }
}

/// Also used by snapshots, without a session.
public struct TranslationPanelView: View {
    static let width: CGFloat = 480
    static let textFont = NSFont.systemFont(ofSize: 15)
    static let maxLines = 8
    private static let margin: CGFloat = 8
    private static let padding: CGFloat = 14

    let state: TranslationState
    let listening: Bool
    let actions: TranslationPanelActions

    public init(state: TranslationState, listening: Bool = false, actions: TranslationPanelActions = .init()) {
        self.state = state
        self.listening = listening
        self.actions = actions
    }

    static func textHeight(_ text: String) -> CGFloat {
        RecordingIndicatorView.textHeight(text, font: textFont, width: width - 2 * (margin + padding), maxLines: maxLines)
    }

    public static func size(text: String, failure: String?) -> NSSize {
        let rows: CGFloat = 26 + 12 + max(20, textHeight(text)) + 12 + 28 + 12 + 28
        let error: CGFloat = failure == nil ? 0 : 12 + 18
        return NSSize(width: width, height: ceil(rows + error + 2 * (margin + padding)))
    }

    private var session: TranslationSession? { state.session }
    private var busy: Bool { state.isTranslating || listening }
    private var ready: Bool { !busy && session?.current != nil }

    public var body: some View {
        let size = Self.size(text: state.text ?? "", failure: state.failure)
        VStack(alignment: .leading, spacing: 12) {
            header
            ScrollView {
                Text(state.text ?? "")
                    .font(Font(Self.textFont))
                    .foregroundStyle(StudioStyle.Indicator.foreground.opacity(state.showingOriginal || state.isTranslating ? 0.55 : 1))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .scrollIndicators(.never)
            .frame(height: max(20, Self.textHeight(state.text ?? "")))
            if let failure = state.failure {
                HStack(spacing: 8) {
                    Label(failure, systemImage: "exclamationmark.circle")
                        .font(.system(size: 12)).foregroundStyle(.red).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    Button("Retry", action: actions.retry).buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(StudioStyle.Indicator.accent)
                        .disabled(busy)
                }
                .frame(height: 18)
            }
            if state.isTranslating {
                TranslationThinking(label: session?.current == nil ? "Translating…" : "Rewriting…")
                    .frame(height: 28)
            } else {
                chips
            }
            footer
        }
        .foregroundStyle(StudioStyle.Indicator.foreground)
        .padding(Self.padding)
        .frame(width: size.width - 2 * Self.margin, height: size.height - 2 * Self.margin, alignment: .topLeading)
        .background(StudioStyle.Indicator.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(StudioStyle.Indicator.accent.opacity(0.25)))
        .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
        .frame(width: size.width, height: size.height)
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Nami translation")
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let session {
                SideSwitch(source: session.source == "auto" ? "Said" : TranslationLanguages.code(session.source),
                           target: TranslationLanguages.code(session.target),
                           showsOriginal: state.showingOriginal, enabled: ready, choose: actions.showOriginal)
                Menu {
                    ForEach(TranslationLanguages.targets, id: \.self) { code in
                        Button {
                            actions.retarget(code)
                        } label: {
                            let name = LanguageNames.english(code) ?? code
                            if code == session.target { Label(name, systemImage: "checkmark") } else { Text(name) }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .disabled(busy)
                .help("Translate into another language")
                .accessibilityLabel("Translate into")
                if let position = session.position {
                    HStack(spacing: 0) {
                        step("chevron.left", label: "Previous version (←)", enabled: session.canGoBack && !busy, action: actions.previous)
                        Text(position).font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(StudioStyle.Indicator.foreground.opacity(0.6)).fixedSize()
                        step("chevron.right", label: "Next version (→)", enabled: session.canGoForward && !busy, action: actions.next)
                    }
                }
            }
            Spacer(minLength: 0)
            Button(action: actions.close) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .frame(width: 20, height: 20)
                    .background(StudioStyle.Indicator.accent.opacity(0.16), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
            .accessibilityLabel("Close")
        }
        .frame(height: 26)
    }

    private var chips: some View {
        let made = session?.current?.request.tone
        return HStack(spacing: 6) {
            Chip(selected: listening, enabled: ready || listening, label: listening ? "Stop" : "Say how to change it",
                 action: actions.instruction) {
                Image(systemName: "mic.fill").font(.system(size: 11, weight: .semibold))
            }
            Chip(selected: false, enabled: ready, label: "Another version", action: { actions.adjust(.again) }) {
                Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
            }
            ForEach(TranslationTone.allCases) { tone in
                Chip(selected: tone == made, enabled: ready, label: tone.title, action: { actions.adjust(.tone(tone)) }) {
                    Text(tone.title).font(.system(size: 12, weight: .medium))
                }
            }
        }
        .frame(height: 28)
    }

    private var footer: some View {
        let usable = !busy && state.text != nil
        return HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button(action: actions.copy) {
                Text("Copy").font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 12).frame(height: 26)
                    .background(StudioStyle.Indicator.foreground.opacity(0.08), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain).disabled(!usable).opacity(usable ? 1 : 0.4)
            .help("Copy (⌘C)")
            Button(action: actions.insert) {
                Text("Insert").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(StudioStyle.Indicator.background)
                    .padding(.horizontal, 14).frame(height: 26)
                    .background(StudioStyle.Indicator.accent, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain).disabled(!usable).opacity(usable ? 1 : 0.4)
            .help("Insert into the focused app (↩)")
        }
        .frame(height: 28)
    }

    private func step(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .frame(width: 22, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled).opacity(enabled ? 1 : 0.3)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// [RU | FR]: what was said, or the translation.
private struct SideSwitch: View {
    let source: String
    let target: String
    let showsOriginal: Bool
    let enabled: Bool
    let choose: (Bool) -> Void

    var body: some View {
        HStack(spacing: 0) {
            side(source, selected: showsOriginal) { choose(true) }
            side(target, selected: !showsOriginal) { choose(false) }
        }
        .padding(2)
        .background(StudioStyle.Indicator.foreground.opacity(0.08), in: Capsule())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .help("Original or translation (Tab)")
    }

    private func side(_ code: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(code).font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(selected ? StudioStyle.Indicator.background : StudioStyle.Indicator.foreground.opacity(0.7))
                .frame(minWidth: 34).padding(.horizontal, 4).frame(height: 22)
                .background(selected ? StudioStyle.Indicator.accent : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(code)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct Chip<Content: View>: View {
    let selected: Bool
    let enabled: Bool
    let label: String
    let action: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: action) {
            content
                .foregroundStyle(selected ? StudioStyle.Indicator.background : StudioStyle.Indicator.foreground)
                .padding(.horizontal, 10)
                .frame(minWidth: 30, minHeight: 26)
                .background(selected ? StudioStyle.Indicator.accent : StudioStyle.Indicator.foreground.opacity(0.08), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Groq is writing: the waveform drifts on its own while nothing is heard.
struct TranslationThinking: View {
    let label: String

    var body: some View {
        HStack(spacing: 10) {
            TimelineView(.animation) { context in
                StudioWaveform(levels: Self.levels(at: context.date.timeIntervalSinceReferenceDate),
                               color: StudioStyle.Indicator.accent)
            }
            .frame(width: 66, height: 22)
            .accessibilityHidden(true)
            Text(label).font(.system(size: 12, weight: .medium))
                .foregroundStyle(StudioStyle.Indicator.foreground.opacity(0.7))
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    static func levels(at time: Double) -> [Double] {
        (0..<20).map { index in
            let wave = sin(time * 4 - Double(index) * 0.55)
            return 0.15 + 0.35 * max(0, wave) * (0.6 + 0.4 * sin(time * 1.3))
        }
    }
}

/// A short message where the indicator shows, such as "Translate on · FR".
public struct TranslationNoticeView: View {
    static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    let text: String

    public init(text: String) { self.text = text }

    public static func size(for text: String) -> NSSize {
        let measured = (text as NSString).size(withAttributes: [.font: font]).width
        return NSSize(width: min(420, max(160, ceil(measured) + 74)), height: RecordingIndicatorView.windowSize.height)
    }

    public var body: some View {
        let size = Self.size(for: text)
        HStack(spacing: 10) {
            Image(systemName: "translate").foregroundStyle(StudioStyle.Indicator.accent)
            Text(text).font(Font(Self.font)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(StudioStyle.Indicator.foreground)
        .padding(.horizontal, 18)
        .frame(width: size.width - 16, height: 52)
        .background(StudioStyle.Indicator.background, in: Capsule())
        .overlay(Capsule().strokeBorder(StudioStyle.Indicator.accent.opacity(0.25)))
        .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
        .frame(width: size.width, height: size.height)
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Nami: \(text)")
    }
}
