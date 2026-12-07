import AppKit
import CoreText
import SwiftUI

/// Ember's Mono style, shared with Nami for iOS.
enum StudioStyle {
    static let paperColor = NSColor(light: 0xFFFFFF, dark: 0x000000)
    static let paper = Color(nsColor: paperColor)
    static let sidebar = Color(light: 0xFAFAFA, dark: 0x0A0A0A)
    static let surface = Color(light: 0xFAFAFA, dark: 0x0A0A0A)
    static let soft = Color(light: 0xF4F4F4, dark: 0x111111)
    static let secondary = Color(light: 0xF2F2F2, dark: 0x1A1A1A)
    static let selection = Color(light: 0xEBEBEB, dark: 0x1C1C1C)
    static let raised = Color(light: 0xFFFFFF, dark: 0x1C1C1C)
    static let ink = Color(light: 0x171717, dark: 0xEDEDED)
    static let strong = Color(light: 0x000000, dark: 0xFFFFFF)
    static let quiet = Color(light: 0x666666, dark: 0xA1A1A1)
    static let accent = strong
    static let accentFill = Color(light: 0x171717, dark: 0xEDEDED)
    static let primaryForeground = Color(light: 0xFFFFFF, dark: 0x0A0A0A)
    static let primaryPressed = Color(light: 0x383838, dark: 0xC2C2C2)
    static let line = Color(light: 0xEBEBEB, dark: 0x242424)
    static let lineStrong = Color(light: 0xD4D4D4, dark: 0x3A3A3A)
    static let input = Color(light: 0xE0E0E0, dark: 0x2E2E2E)
    static let knobOff = Color(light: 0xFFFFFF, dark: 0xA1A1A1)
    static let destructive = Color(light: 0xCB2A2F, dark: 0xFF6166)
    static let success = Color(light: 0x1A7F37, dark: 0x3FB950)
    static var divider: some View { Rectangle().fill(line).frame(height: 1) }

    static let cardRadius: CGFloat = 12
    static let controlRadius: CGFloat = 8
    static let rowHeight: CGFloat = 40
    static let rowPadding: CGFloat = 12
    static let sectionSpacing: CGFloat = 24

    /// The floating indicator is always dark, whatever the app's appearance.
    enum Indicator {
        static let background = Color(hex: 0x0A0A0A)
        static let foreground = Color(hex: 0xEDEDED)
        static let quiet = Color(hex: 0xA1A1A1)
        static let line = Color(hex: 0x3A3A3A)
        static let fill = Color(hex: 0x1A1A1A)
        static let pressed = Color(hex: 0x2E2E2E)
        static let problem = Color(hex: 0xFF6166)
        /// The finish button's tint and checkmark.
        static let confirm = Color(hex: 0x3FB950)
    }
}

extension StudioAppearance {
    var title: String {
        switch self {
        case .system: "Match system"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// nil lets the app follow the system setting.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

extension NSColor {
    /// Resolves per appearance, so windows and views follow light and dark mode.
    convenience init(light: UInt32, dark: UInt32) {
        self.init(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }
}

extension Color {
    init(light: UInt32, dark: UInt32) { self.init(nsColor: NSColor(light: light, dark: dark)) }
    init(hex: UInt32) { self.init(light: hex, dark: hex) }
}

/// Geist and Geist Mono v1.9.2 (SIL Open Font License), as bundled by Nami for iOS.
enum Geist {
    enum Family: String { case sans = "Geist", mono = "GeistMono" }

    static func register() { _ = registered }

    private static let registered: Bool = {
        let urls = ["Geist-Variable", "GeistMono-Variable"].compactMap {
            Bundle.module.url(forResource: $0, withExtension: "ttf", subdirectory: "Fonts")
        }
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
        return true
    }()

    static func name(_ family: Family, _ weight: Font.Weight) -> String {
        let style = switch weight {
        case .medium: "Medium"
        case .semibold: "SemiBold"
        case .bold, .heavy, .black: "Bold"
        default: "Regular"
        }
        return family.rawValue + "-" + style
    }

    static func nsFont(_ family: Family = .sans, size: CGFloat, weight: Font.Weight = .regular) -> NSFont {
        register()
        return NSFont(name: name(family, weight), size: size) ?? .systemFont(ofSize: size)
    }
}

extension Font {
    static func geist(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        Geist.register()
        return .custom(Geist.name(.sans, weight), size: size)
    }

    static func geistMono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        Geist.register()
        return .custom(Geist.name(.mono, weight), size: size)
    }
}

struct StudioSectionHeader: View {
    let title: String

    var body: some View {
        Text(title).font(.geist(12, .medium)).foregroundStyle(StudioStyle.quiet)
            .accessibilityAddTraits(.isHeader)
    }
}

struct StudioIconButton: ButtonStyle {
    var role: ButtonRole?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14))
            .foregroundStyle(role == .destructive ? StudioStyle.destructive : StudioStyle.quiet)
            .frame(width: 28, height: 28)
            .background(configuration.isPressed ? StudioStyle.selection : .clear,
                        in: RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
            .contentShape(RoundedRectangle(cornerRadius: StudioStyle.controlRadius))
    }
}

struct StudioKeycap: View {
    let text: String
    var body: some View {
        Text(text).font(.geistMono(12, .medium))
            .foregroundStyle(StudioStyle.ink)
            .padding(.horizontal, 8).frame(minWidth: 26, minHeight: 24)
            .background(StudioStyle.secondary, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(StudioStyle.line))
    }
}

/// Draws only the switch; the row shows the title.
struct StudioToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.18)) { configuration.isOn.toggle() }
        } label: {
            Capsule()
                .fill(configuration.isOn ? StudioStyle.accentFill : StudioStyle.input)
                .frame(width: 32, height: 18)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle()
                        .fill(configuration.isOn ? StudioStyle.primaryForeground : StudioStyle.knobOff)
                        .frame(width: 14, height: 14)
                        .padding(2)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// Leaves window controls and dragging native while extending the page under the title bar.
struct StudioWindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> ChromeView { ChromeView() }
    func updateNSView(_ nsView: ChromeView, context: Context) { nsView.configure() }

    final class ChromeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configure()
        }
        func configure() {
            guard let window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.backgroundColor = StudioStyle.paperColor
            window.isMovableByWindowBackground = true
        }
    }
}
