import AppKit
import NamiCore
import SwiftUI

/// Colours of the main screen, from the approved prototype (dark) with light equivalents.
enum StageStyle {
    static let muted = Color(light: 0x6F6F6F, dark: 0x8A8A8A)
    static let dim = Color(light: 0xA3A3A3, dark: 0x555555)
    static let line = Color(light: 0xEBEBEB, dark: 0x1F1F1F)
    static let tag = Color(light: 0xDCDCDC, dark: 0x2A2A2A)
    static let chip = Color(light: 0xFAFAFA, dark: 0x0B0B0B)
    static let chipText = Color(light: 0x3A3A3A, dark: 0xCFCFCF)
    static let chipBorder = Color(light: 0xDCDCDC, dark: 0x2C2C2C)
    static let chipBorderHover = Color(light: 0xB5B5B5, dark: 0x4A4A4A)
    static let chipBorderOn = Color(light: 0x8A8A8A, dark: 0x6A6A6A)
    static let chipHover = Color(light: 0xF0F0F0, dark: 0x161616)
    static let pillHover = Color(light: 0xF2F2F2, dark: 0x121212)
    static let pillBorder = Color(light: 0xD4D4D4, dark: 0x333333)
    static let pillBorderHover = Color(light: 0xA3A3A3, dark: 0x5A5A5A)
    static let pillText = Color(light: 0x171717, dark: 0xEEEEEE)
    static let disc = Color(light: 0x000000, dark: 0xFFFFFF)
    static let discHover = Color(light: 0x2A2A2A, dark: 0xE4E4E4)
    static let discIcon = Color(light: 0xFFFFFF, dark: 0x000000)
    static let menu = Color(light: 0xFFFFFF, dark: 0x0D0D0D)
    static let menuHover = Color(light: 0xF0F0F0, dark: 0x1C1C1C)
    static let fresh = Color(light: 0xF0F0F0, dark: 0x141414)

    static let morph = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.42)
}

enum StageTarget: Hashable { case start, history }
enum ChipMenu: Equatable { case source, target }

/// What the main screen's scroll and menus are doing. Only the views that draw them read it,
/// so scrolling never re-renders the history or the rest of the window.
@MainActor @Observable final class StageModel {
    var offset = 0.0
    var menu: ChipMenu?
    var fresh: RecordingRun.ID?
    private(set) var target: StageTarget?
    private(set) var requests = 0
    @ObservationIgnored weak var historyScroll: NSScrollView?

    func scroll(to target: StageTarget) {
        self.target = target
        requests += 1
    }
}

/// Snapshots only: shows the stage in a state the session is not in.
struct StagePreview: Hashable {
    var content: PillContent
    var elapsed = 0.0
    var level = 0.0
}

extension EnvironmentValues {
    @Entry var stagePreview: StagePreview?
    /// Snapshots only: content appears at rest instead of animating in.
    @Entry var stageStill = false
}

#if DEBUG
public enum StageSnapshot { case resting, listening, thinking }

extension View {
    /// Screenshots only: the main screen at rest, in a state the session is not in.
    public func stageSnapshot(_ state: StageSnapshot) -> some View {
        let preview: StagePreview? = switch state {
        case .resting: nil
        case .listening: StagePreview(content: .listening, elapsed: 12, level: 0.55)
        case .thinking: StagePreview(content: .working("Thinking"))
        }
        return environment(\.stageStill, true).environment(\.stagePreview, preview)
    }
}
#endif

/// Where everything on the main screen sits for a scroll offset, as in the prototype: a full-window
/// stage at the start that eases into a 76-point header while the history scrolls up.
struct StageLayout {
    static let peek = 150.0
    static let compact = 76.0

    let width: Double
    let height: Double
    let progress: Double
    let eased: Double
    let narrow: Bool
    let stageHeight: Double
    let wave: CGRect
    let button: CGRect
    let compactPill: Bool
    let chipsCenter: CGPoint
    let chipsScale: Double
    let heroBottom: Double

    var scrollRange: Double { height - Self.peek - Self.compact }
    var hintOpacity: Double { 1 - min(1, max(0, progress * 3)) }
    var cueOpacity: Double { 1 - min(1, max(0, progress * 5)) }
    var noticeOpacity: Double { 1 - min(1, max(0, progress * 2)) }

    init(size: CGSize, offset: Double, button style: RecordButtonStyle, pillWidth: (_ compact: Bool) -> Double) {
        let lerp = { (a: Double, b: Double, t: Double) in a + (b - a) * t }
        width = Double(size.width)
        height = Double(size.height)
        let range = height - Self.peek - Self.compact
        progress = range > 0 ? min(1, max(0, offset / range)) : 0
        let e = StageWaveField.ease(progress)
        eased = e
        stageHeight = lerp(height - Self.peek, Self.compact, e)
        narrow = width < 640
        let ew = width, eh = max(120, min(narrow ? 160 : 230, (height - Self.peek) * 0.36))
        let cw = min(narrow ? 170 : 360, width * 0.42), ch = 42.0
        let rsE = style == .pill ? 54 : (narrow ? 76.0 : 88)
        let heroH = height - Self.peek
        let total = eh + 26 + rsE + 22 + 34
        let top = max(34, (heroH - total) / 2 - 6)
        let ecy = top + eh / 2, ccy = Self.compact / 2
        let ww = lerp(ew, cw, e), wh = lerp(eh, ch, e), cy = lerp(ecy, ccy, e)
        let cx = width / 2 - lerp(0, narrow ? 40 : 28, e)
        wave = CGRect(x: cx - ww / 2, y: cy - wh / 2, width: ww, height: wh)
        let bw: Double, bh: Double
        if style == .pill {
            compactPill = e > 0.55
            bh = lerp(54, 36, e)
            bw = pillWidth(compactPill)
        } else {
            compactPill = false
            bw = lerp(rsE, 40, e)
            bh = bw
        }
        let rcx = lerp(width / 2, cx + ww / 2 + 18 + bw / 2, e)
        let rcy = lerp(ecy + eh / 2 + 26 + rsE / 2, ccy, e)
        button = CGRect(x: rcx - bw / 2, y: rcy - bh / 2, width: bw, height: bh)
        let chipsTop = lerp(ecy + eh / 2 + 26 + rsE + 22, ccy - 17, e)
        chipsCenter = CGPoint(x: lerp(width / 2, narrow ? 150 : 190, e), y: chipsTop + 17)
        chipsScale = lerp(1, 0.92, e)
        heroBottom = ecy + eh / 2 + 26 + rsE + 22 + 34
    }
}

/// What the record button says.
enum PillContent: Hashable {
    case dictate, listening, working(String)

    static func of(phase: StudioPhase, awaitingMicrophone: Bool) -> Self {
        switch phase {
        case .idle, .failed: .dictate
        case .recording: awaitingMicrophone ? .working("Getting ready") : .listening
        case .preparing: .working("Getting ready")
        case .processing: .working("Thinking")
        case .cancelling: .working("Cancelling")
        case .choosingMicrophone: .working("Choose a microphone")
        }
    }

    var waveMode: StageWaveField.Mode {
        switch self {
        case .dictate: .idle
        case .listening: .listening
        case .working(let label): label == "Thinking" ? .thinking : .idle
        }
    }

    var label: String {
        switch self {
        case .dictate: "Dictate"
        case .listening: "Listening"
        case .working(let label): label
        }
    }
}

/// The pill's width for its content, measured like the prototype's auto width.
enum PillMetrics {
    static func font(compact: Bool) -> NSFont { Geist.nsFont(size: compact ? 13.5 : 15, weight: .medium) }

    static func width(_ content: PillContent, compact: Bool, key: String?) -> Double {
        let gap = compact ? 8.0 : 10
        let padding = compact ? 28.0 : 38
        let label = text(content.label, font(compact: compact))
        let inner: Double = switch content {
        case .dictate: 18 + gap + label + (compact || key == nil ? 0 : gap + 6 + keyWidth(key!))
        case .listening: 8 + gap + label + gap + text("0:00", Geist.nsFont(.mono, size: 13))
        case .working: 14 + gap + label
        }
        return (padding + inner + 2).rounded(.up)
    }

    static func keyWidth(_ key: String) -> Double { text(key, Geist.nsFont(.mono, size: 11)) + 14 }

    static func text(_ string: String, _ font: NSFont) -> Double {
        Double((string as NSString).size(withAttributes: [.font: font]).width)
    }
}

/// Labels fade and lift in when the button changes.
private struct RecIn: ViewModifier {
    let delay: Double
    @Environment(\.stageStill) private var still
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        let rest = shown || still || reduceMotion
        content
            .opacity(rest ? 1 : 0)
            .offset(y: rest ? 0 : 4)
            .scaleEffect(rest ? 1 : 0.94)
            .blur(radius: rest ? 0 : 2)
            .onAppear {
                withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.38).delay(delay)) { shown = true }
            }
    }
}

private struct Spinner: View {
    let size: Double
    let line: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
            Circle().trim(from: 0, to: 0.75)
                .stroke(style: StrokeStyle(lineWidth: line))
                .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate / 0.9 * 360))
        }
        .frame(width: size, height: size)
        .modifier(RecIn(delay: 0))
    }
}

private struct BlinkDot: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
            Circle().frame(width: 8, height: 8).opacity(0.2 + 0.8 * (0.5 + 0.5 * cos(2 * .pi * phase)))
        }
        .frame(width: 8, height: 8)
    }
}

struct RecordPill: View {
    let content: PillContent
    let compact: Bool
    let key: String?
    let elapsed: Double
    let height: Double
    let action: () -> Void
    @State private var hovered = false

    private var live: Bool { content == .listening }

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 8 : 10) { pieces }
                .id(content)
                .transition(.identity)
                .font(.geist(compact ? 13.5 : 15, .medium))
                .lineLimit(1)
                .foregroundStyle(live ? StudioStyle.paper : StageStyle.pillText)
                .frame(width: PillMetrics.width(content, compact: compact, key: key), height: height)
                .animation(StageStyle.morph, value: content)
                .background(Capsule().fill(live ? StudioStyle.strong : hovered ? StageStyle.pillHover : StageStyle.chip))
                .overlay(Capsule().strokeBorder(live ? StudioStyle.strong : hovered ? StageStyle.pillBorderHover : StageStyle.pillBorder))
                .animation(.easeInOut(duration: 0.35), value: live)
                .clipShape(Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }

    @ViewBuilder private var pieces: some View {
        switch content {
        case .dictate:
            Image(systemName: "mic").font(.system(size: 15)).frame(width: 18, height: 18).modifier(RecIn(delay: 0))
            Text("Dictate").modifier(RecIn(delay: 0.04))
            if !compact, let key {
                Text(key).font(.geistMono(11)).tracking(0.22).foregroundStyle(StageStyle.muted)
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(StageStyle.chipBorder))
                    .padding(.leading, 6)
                    .modifier(RecIn(delay: 0.08))
            }
        case .listening:
            BlinkDot()
            Text("Listening").modifier(RecIn(delay: 0.04))
            Text(String(format: "%d:%02d", Int(elapsed) / 60, Int(elapsed) % 60))
                .font(.geistMono(13)).monospacedDigit().opacity(0.6).modifier(RecIn(delay: 0.08))
        case .working(let label):
            Spinner(size: 14, line: 1.6)
            Text(label).modifier(RecIn(delay: 0.04))
        }
    }
}

/// A plain disc with a mic; recording shows a stop square inside one thin ring that swells with the voice.
struct RecordDisc: View {
    let content: PillContent
    let diameter: Double
    let voice: Double
    let action: () -> Void
    @State private var hovered = false

    private var live: Bool { content == .listening }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(StudioStyle.strong.opacity(0.4), lineWidth: 1)
                    .frame(width: diameter + 20, height: diameter + 20)
                    .scaleEffect(live ? 1 + voice * 0.3 : 1)
                    .animation(.easeOut(duration: 0.12), value: voice)
                    .opacity(live ? 1 : 0)
                    .animation(.easeInOut(duration: 0.2), value: live)
                Circle().fill(hovered ? StageStyle.discHover : StageStyle.disc)
                    .animation(.easeInOut(duration: 0.35), value: hovered)
                Group {
                    switch content {
                    case .dictate:
                        Image(systemName: "mic").font(.system(size: diameter * 0.27, weight: .medium))
                    case .listening:
                        RoundedRectangle(cornerRadius: diameter * 0.0375).frame(width: diameter * 0.15, height: diameter * 0.15)
                    case .working:
                        Spinner(size: diameter * 0.32, line: 2)
                    }
                }
                .foregroundStyle(StageStyle.discIcon)
                .id(content)
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// The spoken language, and Translate, which grows to the right to show its target.
struct LanguageChips: View {
    @Bindable var session: StudioSession
    let stage: StageModel
    @State private var sourceHovered = false
    @State private var toggleHovered = false
    @State private var targetHovered = false

    private var on: Bool { session.settings.translateEnabled }
    private var target: String { TranslationLanguages.code(session.settings.translationTarget) }
    private static let font = Geist.nsFont(size: 13, weight: .medium)
    private var toggleWidth: Double { (14 + 6 + PillMetrics.text("Translate", Self.font) + 24).rounded(.up) }
    private var targetWidth: Double {
        (PillMetrics.text("→ \(target) ", Self.font) + PillMetrics.text("▾", Self.font) + 25).rounded(.up)
    }

    static func sourceLabel(_ code: String) -> String { code == "auto" ? "Auto" : code.uppercased() }

    var body: some View {
        HStack(spacing: 10) {
            source
            translate
        }
        .font(.geist(13, .medium))
        .fixedSize()
    }

    private var source: some View {
        Button { stage.menu = stage.menu == .source ? nil : .source } label: {
            HStack(spacing: 6) {
                Text(Self.sourceLabel(session.settings.language))
                Text("▾").opacity(0.5)
            }
            .padding(.horizontal, 13).frame(height: 34)
            .foregroundStyle(sourceHovered ? StudioStyle.strong : StageStyle.chipText)
            .background(StageStyle.chip, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(sourceHovered ? StageStyle.chipBorderHover : StageStyle.chipBorder))
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { sourceHovered = $0 }
        .accessibilityLabel("Spoken language: \(ModelsView.languages.first { $0.code == session.settings.language }?.name ?? session.settings.language)")
        .overlay(alignment: .topLeading) {
            if stage.menu == .source {
                ChipMenuList(items: ModelsView.languages.map { ($0.code, $0.name) }, selected: session.settings.language) { code in
                    session.settings.language = code
                    stage.menu = nil
                }
                .offset(y: 40)
            }
        }
    }

    private var translate: some View {
        HStack(spacing: 0) {
            Button { session.settings.translateEnabled.toggle() } label: {
                HStack(spacing: 6) {
                    TranslateGlyph().stroke(style: StrokeStyle(lineWidth: 1.05, lineCap: .round, lineJoin: .round))
                        .frame(width: 14, height: 14)
                    Text("Translate")
                }
                .padding(.horizontal, 12).frame(height: 34)
                .foregroundStyle(on || toggleHovered ? StudioStyle.strong : StageStyle.chipText)
                .background(toggleHovered ? StageStyle.chipHover : .clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { toggleHovered = $0 }
            .accessibilityLabel("Translate")
            .accessibilityValue(on ? "On, into \(LanguageNames.english(session.settings.translationTarget) ?? target)" : "Off")
            Button { stage.menu = stage.menu == .target ? nil : .target } label: {
                HStack(spacing: 0) {
                    Text("→ \(target) ")
                    Text("▾").opacity(0.5)
                }
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(width: on ? targetWidth : 0, height: 34, alignment: .leading)
                .animation(StageStyle.morph, value: on)
                .foregroundStyle(targetHovered ? StudioStyle.strong : StageStyle.chipText)
                .background(targetHovered ? StageStyle.chipHover : .clear)
                .overlay(alignment: .leading) {
                    Rectangle().fill(on ? StageStyle.chipBorder : .clear).frame(width: 1)
                }
                .opacity(on ? 1 : 0)
                .animation(.easeInOut(duration: 0.3), value: on)
                .clipped()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!on)
            .onHover { targetHovered = $0 }
            .accessibilityLabel("Translate into")
            .accessibilityHidden(!on)
        }
        .background(StageStyle.chip)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(on ? StageStyle.chipBorderOn : StageStyle.chipBorder)
            .animation(.easeInOut(duration: 0.35), value: on))
        .overlay(alignment: .topLeading) {
            if stage.menu == .target {
                ChipMenuList(items: TranslationLanguages.targets.map { ($0, LanguageNames.english($0) ?? $0) },
                             selected: session.settings.translationTarget) { code in
                    session.settings.translationTarget = code
                    session.settings.translateEnabled = true
                    stage.menu = nil
                }
                .offset(x: toggleWidth, y: 40)
            }
        }
    }
}

/// 文A, drawn from the prototype's 24-point icon.
struct TranslateGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 24
        let p = { (x: Double, y: Double) in CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        var path = Path()
        path.move(to: p(4, 5)); path.addLine(to: p(12, 5))
        path.move(to: p(8, 3)); path.addLine(to: p(8, 5))
        path.move(to: p(5.5, 5)); path.addCurve(to: p(12.5, 13), control1: p(6.5, 9), control2: p(9.5, 12))
        path.move(to: p(10.5, 5)); path.addCurve(to: p(4, 13), control1: p(9.5, 9), control2: p(7, 12))
        path.move(to: p(13, 21)); path.addLine(to: p(17, 11)); path.addLine(to: p(21, 21))
        path.move(to: p(14.5, 17.5)); path.addLine(to: p(19.5, 17.5))
        return path
    }
}

private struct ChipMenuList: View {
    let items: [(code: String, name: String)]
    let selected: String
    let pick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items, id: \.code) { item in
                ChipMenuRow(name: item.name, checked: item.code == selected) { pick(item.code) }
            }
        }
        .padding(5)
        .frame(minWidth: 150, alignment: .leading)
        .fixedSize()
        .background(StageStyle.menu, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(StageStyle.chipBorder))
    }
}

private struct ChipMenuRow: View {
    let name: String
    let checked: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Text(name)
                Spacer(minLength: 0)
                Text(checked ? "✓" : "")
            }
            .font(.geist(13.5))
            .foregroundStyle(StudioStyle.ink)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(minWidth: 140, alignment: .leading)
            .background(hovered ? StageStyle.menuHover : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

/// The waveform, the record button and the language chips over the history, which they shrink
/// into a header for as it scrolls up.
struct DictateStage<Notices: View>: View {
    @Bindable var session: StudioSession
    let stage: StageModel
    let size: CGSize
    let shortcut: String?
    let paused: Bool
    @ViewBuilder var notices: Notices
    @Environment(\.stagePreview) private var preview
    @Environment(\.stageStill) private var still

    private var content: PillContent {
        preview?.content ?? .of(phase: session.phase, awaitingMicrophone: session.awaitingMicrophone)
    }

    private var style: RecordButtonStyle { session.settings.recordButton }

    var body: some View {
        let content = content
        let key = shortcut
        let layout = StageLayout(size: size, offset: stage.offset, button: style) { compact in
            PillMetrics.width(content, compact: compact, key: key)
        }
        ZStack(alignment: .topLeading) {
            LinearGradient(stops: [.init(color: StudioStyle.paper.opacity(0), location: 0),
                                   .init(color: StudioStyle.paper.opacity(0.92), location: 0.7),
                                   .init(color: StudioStyle.paper, location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(width: size.width, height: StageLayout.peek)
                .offset(y: size.height - StageLayout.peek)
                .opacity(layout.hintOpacity)
                .allowsHitTesting(false)
            WindowDragArea(stage: stage)
                .background(StudioStyle.paper)
                .frame(width: size.width, height: layout.stageHeight)
            LinearGradient(colors: [StudioStyle.paper, StudioStyle.paper.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(width: size.width, height: 36)
                .offset(y: layout.stageHeight)
                .opacity(layout.eased)
                .allowsHitTesting(false)
            StageWaveform(mode: content.waveMode, meter: session.waveformMeter, progress: layout.progress, paused: paused,
                          warmUp: still ? 2.5 : 0, level: preview?.level)
                .frame(width: layout.wave.width, height: layout.wave.height)
                .offset(x: layout.wave.minX, y: layout.wave.minY)
                .accessibilityElement()
                .accessibilityLabel(content == .listening ? "Microphone level \(Int(session.level * 100)) percent" : "Waveform")
            notices
                .frame(width: min(560, size.width - 120))
                .position(x: size.width / 2, y: layout.heroBottom + 20)
                .opacity(layout.noticeOpacity)
                .allowsHitTesting(layout.noticeOpacity > 0.5)
            if stage.menu != nil {
                Color.clear.contentShape(Rectangle())
                    .frame(width: size.width, height: size.height)
                    .onTapGesture { stage.menu = nil }
            }
            LanguageChips(session: session, stage: stage)
                .scaleEffect(layout.chipsScale)
                .position(layout.chipsCenter)
                .animation(StageStyle.morph, value: session.settings.translateEnabled)
                .zIndex(1)
            recordButton(layout: layout, content: content)
                .position(x: layout.button.midX, y: layout.button.midY)
                .animation(StageStyle.morph, value: content)
            Text("scroll for history")
                .font(.geist(12)).tracking(0.48).foregroundStyle(StageStyle.dim)
                .fixedSize()
                .position(x: size.width / 2, y: size.height - 16 - 8)
                .opacity(layout.cueOpacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    @ViewBuilder private func recordButton(layout: StageLayout, content: PillContent) -> some View {
        let busy = session.phase.busy && session.phase != .recording
        let label = content == .listening ? "Stop and transcribe" : busy ? content.label : "Start recording"
        Group {
            switch style {
            case .pill:
                RecordPill(content: content, compact: layout.compactPill, key: shortcut,
                           elapsed: preview?.elapsed ?? session.elapsed, height: layout.button.height,
                           action: session.toggleRecording)
            case .solid:
                RecordDisc(content: content, diameter: layout.button.width,
                           voice: min(1, max(0, ((preview?.level ?? session.level) - 0.25) / 0.5)),
                           action: session.toggleRecording)
            }
        }
        .disabled(busy && preview == nil)
        .keyboardShortcut("r", modifiers: .command)
        .accessibilityLabel(label)
        .help(content == .listening ? "Stop and transcribe (⌘R)" : "Dictate (⌘R)")
    }
}

/// Moves the window like a title bar, and passes scrolling to the history underneath.
struct WindowDragArea: NSViewRepresentable {
    var stage: StageModel?

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) { nsView.stage = stage }

    final class DragView: NSView {
        weak var stage: StageModel?

        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
        }

        override func scrollWheel(with event: NSEvent) {
            if let scrollView = stage?.historyScroll { scrollView.scrollWheel(with: event) }
            else { super.scrollWheel(with: event) }
        }
    }
}

/// Finds the history's scroll view, so scrolling over the stage moves it and snapshots can scroll it.
struct ScrollViewFinder: NSViewRepresentable {
    let found: (NSScrollView) -> Void

    func makeNSView(context: Context) -> FinderView { FinderView() }
    func updateNSView(_ nsView: FinderView, context: Context) {
        nsView.found = found
        nsView.report()
    }

    final class FinderView: NSView {
        var found: ((NSScrollView) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }

        override func layout() {
            super.layout()
            report()
        }

        func report() {
            var view = superview
            while let current = view, !(current is NSScrollView) { view = current.superview }
            if let scrollView = view as? NSScrollView { found?(scrollView) }
        }
    }
}
