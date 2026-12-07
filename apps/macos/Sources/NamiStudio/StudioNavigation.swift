import AppKit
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

/// A slim column of icons on the window's left edge, faint until the pointer reaches it.
struct GhostRail: View {
    @Binding var page: StudioView.Page
    @State private var hovered = false

    var body: some View {
        VStack(spacing: 2) {
            ForEach(StudioView.Page.rail, id: \.self) { item in
                RailItem(item: item) { page = item }
            }
            Rectangle().fill(RailStyle.divider).frame(width: 22, height: 1).padding(.vertical, 4)
            RailItem(item: .settings) { page = .settings }
        }
        .padding(5)
        .background(RailStyle.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(RailStyle.border))
        .opacity(hovered ? 1 : 0.35)
        .animation(.easeInOut(duration: 0.2), value: hovered)
        .onHover { hovered = $0 }
    }
}

private struct RailItem: View {
    let item: StudioView.Page
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: item.symbol)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(hovered ? StudioStyle.strong : RailStyle.icon)
                .frame(width: 34, height: 34)
                .background(hovered ? RailStyle.hover : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(item.shortcutKey.map { KeyboardShortcut(KeyEquivalent($0), modifiers: .command) })
        .onHover { hovered = $0 }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 8) {
                Text(item.railTitle).foregroundStyle(RailStyle.tipText)
                if let key = item.shortcutLabel {
                    Text(key).font(.geistMono(11)).foregroundStyle(StageStyle.muted)
                }
            }
            .font(.geist(12))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RailStyle.tip, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(RailStyle.tipBorder))
            .fixedSize()
            .offset(x: 42, y: 8)
            .opacity(hovered ? 1 : 0)
            .animation(.easeInOut(duration: 0.12), value: hovered)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .zIndex(hovered ? 1 : 0)
        .accessibilityLabel(item.railTitle)
        .help(item.shortcutLabel.map { "\(item.railTitle) (\($0))" } ?? item.railTitle)
    }
}

/// Every section of Settings over the whole window, listed on the left. Esc or × closes it.
struct SettingsSheet<Content: View>: View {
    @Binding var page: StudioView.Page
    @ViewBuilder var content: Content

    private var open: Bool { page != .dictate }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(StudioView.Page.sheetSections, id: \.self) { item in
                    SheetSectionItem(item: item, selected: page == item) { page = item }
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
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(item.railTitle)
                .font(.geist(14))
                .foregroundStyle(selected || hovered ? StudioStyle.strong : RailStyle.aside)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? RailStyle.asideSelected : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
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

/// Space starts and stops a recording while nothing that takes typing has focus.
struct SpaceToRecord: NSViewRepresentable {
    let enabled: Bool
    let toggle: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.enabled = enabled
        view.toggle = toggle
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.remove() }

    final class MonitorView: NSView {
        var enabled = false
        var toggle: () -> Void = {}
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            remove()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.handles(event) else { return event }
                self.toggle()
                return nil
            }
        }

        func handles(_ event: NSEvent) -> Bool {
            guard enabled, event.keyCode == 49, !event.isARepeat, let window, event.window === window,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
            return !((window.firstResponder as? NSText)?.isEditable ?? false)
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
