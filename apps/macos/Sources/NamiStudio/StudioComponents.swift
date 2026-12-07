import AppKit
import SwiftUI

extension View {
    func studioPageColumn() -> some View {
        frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .center)
    }

    /// The hairline above a card row; `StudioCard` hides the first one.
    func cardRow() -> some View {
        overlay(alignment: .top) {
            Rectangle().fill(StudioStyle.line).frame(height: 1).padding(.leading, StudioStyle.rowPadding)
        }
    }

    func rowFrame() -> some View {
        padding(.horizontal, StudioStyle.rowPadding)
            .frame(maxWidth: .infinity, minHeight: StudioStyle.rowHeight, alignment: .leading)
    }
}

struct StudioSection<Content: View, Accessory: View>: View {
    let title: String
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                StudioSectionHeader(title: title)
                Spacer(minLength: 8)
                accessory
            }
            .padding(.horizontal, 4)
            content
        }
    }
}

extension StudioSection where Accessory == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, accessory: { EmptyView() }, content: content)
    }
}

struct StudioCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.top, -1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: StudioStyle.cardRadius))
            .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: StudioStyle.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: StudioStyle.cardRadius).strokeBorder(StudioStyle.line))
    }
}

struct RowLabel: View {
    var icon: String?
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            if let icon {
                Image(systemName: icon).font(.system(size: 13)).foregroundStyle(StudioStyle.quiet)
                    .frame(width: 18).accessibilityHidden(true)
            }
            Text(title).font(.geist(14)).foregroundStyle(StudioStyle.ink).lineLimit(1)
        }
    }
}

struct StudioRow<Trailing: View>: View {
    var icon: String?
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            RowLabel(icon: icon, title: title).layoutPriority(1)
            Spacer(minLength: 8)
            trailing
        }
        .rowFrame()
        .cardRow()
    }
}

extension StudioRow where Trailing == RowValue {
    init(icon: String? = nil, _ title: String, value: String, tone: RowValue.Tone = .muted) {
        self.init(icon: icon, title: title) { RowValue(text: value, tone: tone) }
    }
}

struct RowValue: View {
    enum Tone { case muted, success, destructive, mono }
    let text: String
    var tone: Tone = .muted

    var body: some View {
        Text(text)
            .font(tone == .mono ? .geistMono(12) : .geist(14))
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var color: Color {
        switch tone {
        case .muted, .mono: StudioStyle.quiet
        case .success: StudioStyle.success
        case .destructive: StudioStyle.destructive
        }
    }
}

struct StudioToggleRow: View {
    var icon: String?
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        StudioRow(icon: icon, title: title) {
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(StudioToggleStyle())
                .accessibilityLabel(title)
        }
    }
}

struct StudioMenu<Content: View>: View {
    let value: String
    @ViewBuilder var content: Content

    var body: some View {
        Menu { content } label: {
            HStack(spacing: 6) {
                Text(value).font(.geist(14)).foregroundStyle(StudioStyle.quiet).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(StudioStyle.quiet)
            }
            .padding(.horizontal, 8).frame(minHeight: 26)
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(StudioMenuButtonStyle()).menuIndicator(.hidden).fixedSize()
    }
}

private struct StudioMenuButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverFill(pressed: configuration.isPressed) { configuration.label }
    }
}

private struct HoverFill<Content: View>: View {
    let pressed: Bool
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        content
            .background(pressed || hovering ? StudioStyle.selection : .clear,
                        in: RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
            .onHover { hovering = $0 }
    }
}

/// The first sentence of an error in red; clicking shows all of it.
struct ErrorLine<Actions: View>: View {
    let message: String
    @ViewBuilder var actions: Actions
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.circle").font(.system(size: 12))
                .accessibilityHidden(true)
            Text(expanded ? message : ErrorText.short(message))
                .font(.geist(13))
                .lineLimit(expanded ? nil : 1)
                .fixedSize(horizontal: false, vertical: expanded)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { expanded.toggle() }
                .help(expanded ? "" : message)
                .accessibilityLabel(message)
            actions
        }
        .foregroundStyle(StudioStyle.destructive)
    }
}

extension ErrorLine where Actions == EmptyView {
    init(message: String) { self.init(message: message, actions: { EmptyView() }) }
}

enum ErrorText {
    static func short(_ message: String) -> String {
        let line = message.split(whereSeparator: \.isNewline).first.map(String.init) ?? message
        guard let end = line.range(of: ". ") else { return line }
        return String(line[..<end.lowerBound]) + "."
    }
}

struct StudioPrimaryButtonStyle: ButtonStyle {
    var fullWidth = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.geist(13, .medium))
            .labelStyle(CompactLabelStyle())
            .foregroundStyle(StudioStyle.primaryForeground)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 28)
            .background(configuration.isPressed ? StudioStyle.primaryPressed : StudioStyle.accentFill,
                        in: RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
    }
}

struct StudioSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.geist(13, .medium))
            .labelStyle(CompactLabelStyle())
            .foregroundStyle(configuration.role == .destructive ? StudioStyle.destructive : StudioStyle.ink)
            .lineLimit(1)
            .secondaryChrome(pressed: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.4)
    }
}

extension ButtonStyle where Self == StudioPrimaryButtonStyle {
    static var studioPrimary: StudioPrimaryButtonStyle { StudioPrimaryButtonStyle() }
}

extension ButtonStyle where Self == StudioSecondaryButtonStyle {
    static var studioSecondary: StudioSecondaryButtonStyle { StudioSecondaryButtonStyle() }
}

extension ButtonStyle where Self == StudioIconButton {
    static var studioIcon: StudioIconButton { StudioIconButton() }
}

struct StudioQuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.geist(12, .medium))
            .labelStyle(CompactLabelStyle())
            .foregroundStyle(StudioStyle.quiet)
            .opacity(configuration.isPressed ? 0.5 : 1)
            .contentShape(Rectangle())
    }
}

struct StudioRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverFill(pressed: configuration.isPressed) { configuration.label.contentShape(Rectangle()) }
            .clipShape(Rectangle())
    }
}

struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

extension View {
    fileprivate func secondaryChrome(pressed: Bool = false) -> some View {
        padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background(pressed ? StudioStyle.selection : StudioStyle.secondary,
                        in: RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: StudioStyle.controlRadius)
                .strokeBorder(pressed ? StudioStyle.lineStrong : StudioStyle.line))
            .contentShape(RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
    }

    func preferenceControl() -> some View {
        font(.geist(13, .medium)).foregroundStyle(StudioStyle.ink).secondaryChrome()
    }

    func preferenceMenu() -> some View {
        menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().preferenceControl()
    }
}

struct StudioSegmentedPicker<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [Value]
    let title: (Value) -> String
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    withAnimation(.snappy(duration: 0.18)) { selection = option }
                } label: {
                    Text(title(option))
                        .font(.geist(13, .medium))
                        .lineLimit(1)
                        .foregroundStyle(selected ? StudioStyle.strong : StudioStyle.quiet)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6).fill(StudioStyle.raised)
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(StudioStyle.lineStrong))
                                    .matchedGeometryEffect(id: "selection", in: namespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title(option))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(StudioStyle.soft, in: RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
        .overlay(RoundedRectangle(cornerRadius: StudioStyle.controlRadius).strokeBorder(StudioStyle.line))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

extension View {
    func studioInput(mono: Bool = false) -> some View {
        textFieldStyle(.plain)
            .font(mono ? .geistMono(13) : .geist(14))
            .foregroundStyle(StudioStyle.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .background(StudioStyle.paper, in: RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: StudioStyle.controlRadius).strokeBorder(StudioStyle.input))
    }

    func studioEditor() -> some View {
        font(.geist(14)).foregroundStyle(StudioStyle.ink)
            .lineSpacing(4)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 5).padding(.vertical, 6)
            .background(StudioStyle.paper, in: RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: StudioStyle.controlRadius).strokeBorder(StudioStyle.input))
    }
}

struct MonoTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.geistMono(10.5, .medium))
            .textCase(.uppercase)
            .foregroundStyle(StudioStyle.quiet)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .overlay(Capsule().strokeBorder(StudioStyle.line))
    }
}

struct StudioHelpButton: View {
    let title: String
    let lines: [String]
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: { Image(systemName: "questionmark.circle") }
            .buttonStyle(.studioIcon)
            .help("How it works")
            .accessibilityLabel("How it works")
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.geist(13, .semibold))
                    ForEach(lines, id: \.self) { line in
                        Text(line).font(.geist(12)).lineSpacing(2)
                    }
                }
                .foregroundStyle(StudioStyle.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 320, alignment: .leading)
                .padding(16)
            }
    }
}
