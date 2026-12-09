import AppKit
import KeyboardShortcuts
import SwiftUI

enum RailStyle {
    static let background = Color(light: 0xFAFAFA, dark: 0x0A0A0A).opacity(0.9)
    static let border = Color(light: 0xE6E6E6, dark: 0x1D1D1D)
    static let icon = Color(light: 0x4A4A4A, dark: 0xBDBDBD)
    static let hover = Color(light: 0xEDEDED, dark: 0x1A1A1A)
    static let divider = Color(light: 0xE6E6E6, dark: 0x222222)
    static let tip = Color(light: 0xFFFFFF, dark: 0x141414)
    static let tipText = Color(light: 0x222222, dark: 0xDDDDDD)
    static let tipBorder = Color(light: 0xDCDCDC, dark: 0x2A2A2A)
    static let aside = Color(light: 0x5C5C5C, dark: 0xA8A8A8)
    static let asideSelected = Color(light: 0xEFEFEF, dark: 0x161616)
    static let close = Color(light: 0x6F6F6F, dark: 0x999999)
    static let escape = Color(light: 0xB0B0B0, dark: 0x444444)
}

enum RailEntry: Hashable {
    case page(StudioView.Page), divider(above: StudioView.Page)
}

/// A slim column of icons on the window's left edge, faint until the pointer reaches it.
struct GhostRail: View {
    @Binding var page: StudioView.Page
    let showKeys: Bool
    var labs = false
    @State private var hovered = false

    static func entries(labs: Bool) -> [RailEntry] {
        StudioView.Page.rail.map(RailEntry.page) + [.divider(above: .settings), .page(.settings)]
            + (labs ? [.divider(above: .labs), .page(.labs)] : [])
    }

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Self.entries(labs: labs), id: \.self) { entry in
                switch entry {
                case .page(let item):
                    RailItem(item: item, showKey: showKeys) { page = item }
                case .divider:
                    Rectangle().fill(RailStyle.divider).frame(width: 22, height: 1).padding(.vertical, 4)
                }
            }
        }
        .padding(5)
        .background(RailStyle.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(RailStyle.border))
        .opacity(hovered || showKeys ? 1 : 0.35)
        .animation(.easeInOut(duration: 0.2), value: hovered || showKeys)
        .onHover { hovered = $0 }
    }
}

private struct RailItem: View {
    let symbol: String
    let title: String
    let key: String?
    let tip: String?
    let showKey: Bool
    let action: () -> Void
    @State private var hovered = false

    init(symbol: String, title: String, key: String?, tip: String?, showKey: Bool, action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.key = key
        self.tip = tip
        self.showKey = showKey
        self.action = action
    }

    init(item: StudioView.Page, showKey: Bool, action: @escaping () -> Void) {
        self.init(symbol: item.symbol, title: item.railTitle, key: item.shortcutLabel, tip: item.shortcutLabel,
                  showKey: showKey, action: action)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(hovered ? StudioStyle.strong : RailStyle.icon)
                .frame(width: 34, height: 34)
                .background(hovered ? RailStyle.hover : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .overlay(alignment: .leading) {
            if let key {
                KeyHint(text: key)
                    .fixedSize()
                    .offset(x: 44)
                    .opacity(showKey ? 1 : 0)
                    .animation(.easeOut(duration: 0.12), value: showKey)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 8) {
                Text(title).foregroundStyle(RailStyle.tipText)
                if let tip {
                    Text(tip).font(.geistMono(11)).foregroundStyle(StageStyle.muted)
                }
            }
            .font(.geist(12))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RailStyle.tip, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(RailStyle.tipBorder))
            .fixedSize()
            .offset(x: 42, y: 8)
            .opacity(hovered && !showKey ? 1 : 0)
            .animation(.easeInOut(duration: 0.12), value: hovered)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .zIndex(hovered ? 1 : 0)
        .accessibilityLabel(title)
        .help(tip.map { "\(title) (\($0))" } ?? title)
    }
}

/// Every section of Settings over the whole window, listed on the left. Esc or × closes it.
struct SettingsSheet<Content: View>: View {
    @Binding var page: StudioView.Page
    let showKeys: Bool
    var labs = false
    @ViewBuilder var content: Content

    private var open: Bool { page != .dictate }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(StudioView.Page.sheetSections(labs: labs), id: \.self) { item in
                    if item == .labs {
                        Rectangle().fill(StageStyle.line).frame(height: 1).padding(.horizontal, 12).padding(.vertical, 6)
                    }
                    SheetSectionItem(item: item, selected: page == item, showKey: showKeys) { page = item }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 54).padding(.horizontal, 10).padding(.bottom, 14)
            .frame(width: 220)
            .frame(maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .trailing) { Rectangle().fill(StageStyle.line).frame(width: 1) }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text(open ? page.railTitle : "")
                        .font(.geist(22, .semibold)).tracking(-0.44)
                        .foregroundStyle(StudioStyle.strong)
                        .accessibilityAddTraits(.isHeader)
                    if let help = page.help { StudioHelpButton(title: help.title, lines: help.lines) }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity)
                .padding(.top, 50)
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(alignment: .top) { WindowDragArea().frame(height: 44) }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 8) {
                Text("esc").font(.geistMono(11)).foregroundStyle(RailStyle.escape).padding(.top, 10).accessibilityHidden(true)
                SheetCloseButton { page = .dictate }
            }
            .padding(.top, 12).padding(.trailing, 14)
        }
        .background(StudioStyle.paper)
        .scaleEffect(open ? 1 : 0.985)
        .opacity(open ? 1 : 0)
        .animation(.easeOut(duration: 0.22), value: open)
    }
}

private struct SheetSectionItem: View {
    let item: StudioView.Page
    let selected: Bool
    let showKey: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(item.railTitle)
                    .foregroundStyle(selected || hovered ? StudioStyle.strong : RailStyle.aside)
                Spacer(minLength: 0)
                if let key = item.shortcutLabel {
                    KeyHint(text: key)
                        .opacity(showKey ? 1 : 0)
                        .animation(.easeOut(duration: 0.12), value: showKey)
                        .accessibilityHidden(true)
                }
            }
            .font(.geist(14))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? RailStyle.asideSelected : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(item.shortcutLabel ?? "")
    }
}

/// A section's ⌘ number, shown while ⌘ is held.
struct KeyHint: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.geistMono(11, .medium)).foregroundStyle(StudioStyle.strong)
            .padding(.horizontal, 5).frame(minHeight: 18)
            .background(RailStyle.tip, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(RailStyle.tipBorder))
    }
}

private struct SheetCloseButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 14))
                .foregroundStyle(hovered ? StudioStyle.strong : RailStyle.close)
                .frame(width: 34, height: 34)
                .background(hovered ? RailStyle.hover : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("Close settings")
        .help("Close (Esc)")
    }
}

/// Keys the whole window answers, whatever has focus: Space records, Esc backs out of a text
/// field and then the Settings sheet, ⌘1–⌘7 open the sheet's sections, and holding ⌘ alone shows
/// their numbers. A shortcut recorder that is listening gets every key instead.
struct StudioKeys: NSViewRepresentable {
    let spaceRecords: Bool
    let sheetOpen: Bool
    var labs = false
    let record: () -> Void
    let escape: () -> Void
    let open: (StudioView.Page) -> Void
    let commandHeld: (Bool) -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.spaceRecords = spaceRecords
        view.sheetOpen = sheetOpen
        view.labs = labs
        view.record = record
        view.escape = escape
        view.open = open
        view.commandHeld = commandHeld
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.remove() }

    final class MonitorView: NSView {
        var spaceRecords = false
        var sheetOpen = false
        var labs = false
        var record: () -> Void = {}
        var escape: () -> Void = {}
        var open: (StudioView.Page) -> Void = { _ in }
        var commandHeld: (Bool) -> Void = { _ in }
        private var monitor: Any?
        private var resigned: NSObjectProtocol?

        /// By position, so they work with any keyboard layout.
        static let numberKeys: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            remove()
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
            resigned = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                              queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.commandHeld(false) }
            }
        }

        /// Nil when the window acted on the event.
        func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, !recordingShortcut(in: window) else { return event }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.type == .flagsChanged {
                commandHeld(flags == .command)
                return event
            }
            let editing = (window.firstResponder as? NSText)?.isEditable ?? false
            if flags == .command, let number = Self.numberKeys[event.keyCode] {
                guard let section = StudioView.Page.section(forShortcut: number, labs: labs) else { return event }
                open(section)
                return nil
            }
            guard flags.isEmpty else { return event }
            switch event.keyCode {
            case 49 where spaceRecords && !editing && !event.isARepeat:
                record()
                return nil
            case 53 where editing:
                guard sheetOpen else { return event }
                window.makeFirstResponder(nil)
                return nil
            case 53:
                // A Cancel button on the page goes first, such as the snippet editor's.
                if sheetOpen, window.contentView?.performKeyEquivalent(with: event) == true { return nil }
                escape()
                return nil
            default:
                return event
            }
        }

        private func recordingShortcut(in window: NSWindow) -> Bool {
            window.firstResponder is KeyboardShortcuts.RecorderCocoa
                || (window.firstResponder as? NSTextView)?.delegate is KeyboardShortcuts.RecorderCocoa
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let resigned { NotificationCenter.default.removeObserver(resigned) }
            monitor = nil
            resigned = nil
        }
    }
}
