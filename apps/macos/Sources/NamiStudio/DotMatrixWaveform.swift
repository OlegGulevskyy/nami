import AppKit
import NamiCore
import SwiftUI

/// Turns microphone audio into the voice level the waveform shows. Room noise reads as silence.
/// The waveform reads it at display rate, so pushing audio never invalidates SwiftUI.
@MainActor public final class WaveformMeter {
    private var history = LevelHistory()
    private var envelope = LevelEnvelope()
    private var gate = VoiceGate()

    public init() {}

    /// 16 kHz samples that were just captured, the newest at `date`.
    public func push(samples: [Float], at date: Date = .now) {
        let end = date.timeIntervalSinceReferenceDate
        let levels = AudioLevels.rms(samples)
        guard !levels.isEmpty else { return }
        let slice = Double(samples.count) / Double(levels.count) / AudioChunk.sampleRate
        for (index, rms) in levels.enumerated() {
            history.append(gate.voice(rms: rms, seconds: slice), at: end - Double(levels.count - 1 - index) * slice)
        }
    }

    /// A voice level (0...1) that bypasses the noise gate.
    public func push(level: Float, at date: Date = .now) {
        history.append(level, at: date.timeIntervalSinceReferenceDate)
    }

    func level(at time: Double) -> Float {
        envelope.update(history.level(at: time - WaveformScale.delay), at: time)
    }

    public func reset() {
        history.removeAll()
        envelope = LevelEnvelope()
        gate = VoiceGate()
    }
}

/// The dot-matrix voice visualiser from Nami for iOS.
struct DotMatrixWaveform: NSViewRepresentable {
    enum State: Equatable {
        /// Low, dim strands drifting slowly.
        case idle
        /// Awake strands that the meter's voice takes over.
        case listening(WaveformMeter)
        /// Orbiting lights drawing together, for transcription and cleanup.
        case thinking

        static func == (lhs: State, rhs: State) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle), (.thinking, .thinking): true
            case let (.listening(a), .listening(b)): a === b
            default: false
            }
        }
    }

    var state: State
    var rows = 9
    var dot: CGFloat = 2.2
    var gap: CGFloat = 1.3
    var palette = DotMatrixView.Palette.onDark
    var pausesWhenInactive = false

    init(_ state: State, rows: Int = 9, dot: CGFloat = 2.2, gap: CGFloat = 1.3, palette: DotMatrixView.Palette = .onDark,
         pausesWhenInactive: Bool = false) {
        self.state = state
        self.rows = rows
        self.dot = dot
        self.gap = gap
        self.palette = palette
        self.pausesWhenInactive = pausesWhenInactive
    }

    func makeNSView(context: Context) -> DotMatrixView {
        let view = DotMatrixView(rows: rows, dot: dot, gap: gap)
        view.palette = palette
        view.pausesWhenInactive = pausesWhenInactive
        apply(to: view)
        view.settle()
        return view
    }

    func updateNSView(_ view: DotMatrixView, context: Context) {
        view.palette = palette
        view.pausesWhenInactive = pausesWhenInactive
        apply(to: view)
        view.updateLink()
    }

    private func apply(to view: DotMatrixView) {
        switch state {
        case .idle: view.mode = .idle
        case .listening(let meter):
            view.meter = meter
            view.mode = .listening
        case .thinking: view.mode = .thinking
        }
    }

    static func dismantleNSView(_ view: DotMatrixView, coordinator: ()) {
        view.stop()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DotMatrixView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 120, height: nsView.matrixHeight)
    }
}

extension DotMatrixWaveform.State {
    /// Listening once the microphone sends sound; thinking while the take is transcribed, cleaned up and pasted.
    static func dictation(phase: StudioPhase, waitingForMicrophone: Bool, meter: WaveformMeter?) -> Self {
        switch phase {
        case .processing: .thinking
        case .recording where !waitingForMicrophone: meter.map { .listening($0) } ?? .idle
        default: .idle
        }
    }
}

/// Every dot is a layer made once per size; each frame only sets the opacity of the dots that change.
final class DotMatrixView: NSView {
    enum Mode: Equatable { case idle, listening, thinking }
    /// White glowing dots for the dark indicator, or black or white to match the window's appearance.
    enum Palette: Equatable, Sendable { case onDark, adaptive }

    var meter: WaveformMeter?
    var mode = Mode.idle {
        didSet {
            guard mode != oldValue else { return }
            if mode == .thinking { thinkingSince = nil }
            updateLink()
        }
    }
    var palette = Palette.onDark {
        didSet { if palette != oldValue { applyPalette() } }
    }
    /// Stops while another app is active, for views that only matter in Nami's own window.
    var pausesWhenInactive = false {
        didSet {
            guard pausesWhenInactive != oldValue else { return }
            for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
                if pausesWhenInactive {
                    NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: name, object: nil)
                } else {
                    NotificationCenter.default.removeObserver(self, name: name, object: nil)
                }
            }
            updateLink()
        }
    }

    let rows: Int
    let dot: CGFloat
    let gap: CGFloat
    var matrixHeight: CGFloat { CGFloat(rows) * dot + CGFloat(rows - 1) * gap }

    private let root = CALayer()
    private let glowLayer = CALayer()
    private let dotLayer = CALayer()
    private var dots: [CALayer] = []
    private var glows: [CALayer] = []
    private var dotSteps: [UInt8] = []
    private var glowSteps: [UInt8] = []
    private var columns = 0
    private var builtSize = CGSize.zero
    private var link: CADisplayLink?
    private var clock = WaveClock()
    /// Rest (0) to awake (1).
    private var energy = 0.0
    /// Strands (0) to thinking lights (1).
    private var thinking = 0.0
    private var lastRender: Double?
    private var thinkingSince: Double?
    private var heights = [Double](repeating: 0, count: WaveStrands.standard.count)
    private var dotColor = NSColor.white.cgColor
    private var unlit = 0.13
    private var glowing = true

    private static let steps = 64.0

    init(rows: Int = 9, dot: CGFloat = 2.2, gap: CGFloat = 1.3) {
        self.rows = max(1, rows)
        self.dot = dot
        self.gap = gap
        super.init(frame: .zero)
        layer = root
        wantsLayer = true
        root.addSublayer(glowLayer)
        root.addSublayer(dotLayer)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: matrixHeight) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glowLayer.frame = bounds
        dotLayer.frame = bounds
        CATransaction.commit()
        if bounds.size != builtSize {
            build()
            render()
        }
        updateLink()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if palette == .adaptive { applyPalette() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let window { NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: window) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
            applyPalette()
        }
        updateLink()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateLink()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateLink()
    }

    @objc private func visibilityChanged() { updateLink() }

    /// Runs only while it can be seen: an ordered-out indicator or a covered window costs nothing.
    func updateLink() {
        let visible = window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false
        let active = !pausesWhenInactive || NSApp?.isActive == true
        if visible && active && !isHiddenOrHasHiddenAncestor && columns > 1 { start() } else { stop() }
    }

    func start() {
        if let link {
            link.preferredFrameRateRange = frameRate
            return
        }
        // Nobody saw the changes while it was stopped.
        settle()
        clock = WaveClock()
        lastRender = nil
        render()
        let link = displayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.tick(_:)))
        link.preferredFrameRateRange = frameRate
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    /// A dot matrix gains nothing from 120 Hz: 60 while it moves with the voice, 30 for the slow drift.
    private var frameRate: CAFrameRateRange {
        mode == .idle && thinking < 0.01 ? CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    }

    /// Starts in the current mode's look rather than fading into it.
    func settle() {
        energy = mode == .listening ? 1 : 0
        thinking = mode == .thinking ? 1 : 0
    }

    fileprivate func tick() {
        guard window?.isVisible == true else { return stop() }
        render(at: Date().timeIntervalSinceReferenceDate)
    }

    private func applyPalette() {
        let light = palette == .adaptive && effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        let wasGlowing = glowing
        dotColor = (light ? NSColor.black : NSColor.white).cgColor
        unlit = light ? 0.08 : 0.13
        glowing = !light
        if glowing != wasGlowing { build() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in dots + glows { layer.backgroundColor = dotColor }
        CATransaction.commit()
        dotSteps = Array(repeating: .max, count: dots.count)
        glowSteps = Array(repeating: .max, count: glows.count)
        render()
    }

    /// One dot per grid point, centred in the bounds, row 0 at the top.
    private func build() {
        builtSize = bounds.size
        (dots + glows).forEach { $0.removeFromSuperlayer() }
        dots = []
        glows = []
        let pitch = dot + gap
        columns = bounds.width >= pitch && bounds.height > 0 ? max(2, Int((bounds.width + gap) / pitch)) : 0
        guard columns > 0 else { return }
        let x0 = (bounds.width - (CGFloat(columns) * pitch - gap)) / 2
        let top = (bounds.height + matrixHeight) / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for column in 0..<columns {
            for row in 0..<rows {
                let rect = CGRect(x: x0 + CGFloat(column) * pitch, y: top - CGFloat(row) * pitch - dot, width: dot, height: dot)
                if glowing {
                    let glow = Self.circle(rect.insetBy(dx: -dot * 0.7, dy: -dot * 0.7), opacity: 0, color: dotColor)
                    glowLayer.addSublayer(glow)
                    glows.append(glow)
                }
                let light = Self.circle(rect, opacity: Float(unlit), color: dotColor)
                dotLayer.addSublayer(light)
                dots.append(light)
            }
        }
        CATransaction.commit()
        dotSteps = Array(repeating: .max, count: dots.count)
        glowSteps = Array(repeating: .max, count: glows.count)
    }

    private static func circle(_ rect: CGRect, opacity: Float, color: CGColor) -> CALayer {
        let layer = CALayer()
        layer.frame = rect
        layer.cornerRadius = rect.width / 2
        layer.backgroundColor = color
        layer.opacity = opacity
        layer.actions = ["opacity": NSNull(), "position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull()]
        return layer
    }

    func render(at now: Double = Date().timeIntervalSinceReferenceDate) {
        guard columns > 1, dots.count == columns * rows else { return }
        let elapsed = lastRender.map { now - $0 } ?? 0
        lastRender = now
        energy = WaveAmbience.ease(energy, to: mode == .listening ? 1 : 0, elapsed: elapsed)
        let wasThinking = thinking
        thinking += ((mode == .thinking ? 1 : 0) - thinking) * (1 - exp(-min(0.25, max(0, elapsed)) / 0.12))
        if thinking > 0.995 { thinking = 1 } else if thinking < 0.005 { thinking = 0 }
        if (wasThinking < 0.01) != (thinking < 0.01) { link?.preferredFrameRateRange = frameRate }

        let level = mode == .listening ? meter?.level(at: now) ?? 0 : 0
        let ambience = WaveAmbience.mix(energy).with(voice: level)
        let motion = clock.advance(to: now, level: ambience.speed)
        if thinking > 0, thinkingSince == nil { thinkingSince = now }
        if thinking == 0, mode != .thinking { thinkingSince = nil }
        let field = thinking > 0 ? ThinkingField(columns: columns, rows: rows, time: now - (thinkingSince ?? now)) : nil
        let strands = WaveStrands.standard
        let rowSpacing = 2 / Double(max(rows - 1, 1))
        let strandShare = 1 - thinking

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for column in 0..<columns {
            let x = Double(column) / Double(columns - 1)
            let fade = Double(WaveformScale.edgeFade(column: column, columns: columns, width: 0.18))
            let gain = ambience.gain * fade * strandShare
            let strandsShow = gain > 0.001
            if strandsShow {
                for index in strands.indices {
                    heights[index] = WaveStrands.height(of: strands[index], x: x, time: motion, amplitude: ambience.amplitude)
                }
            }
            let floor = unlit * (0.35 + 0.65 * fade)
            for row in 0..<rows {
                let index = column * rows + row
                var lit = !strandsShow ? 0
                    : WaveStrands.brightness(y: 1 - Double(row) * rowSpacing, heights: heights, rowSpacing: rowSpacing, strands: strands) * gain
                if let field { lit += field.brightness(column: column, row: row) * fade * thinking }
                set(dots[index], step: &dotSteps[index], opacity: floor + (1 - floor) * lit)
                if glowing { set(glows[index], step: &glowSteps[index], opacity: lit > 0.35 ? lit * 0.22 : 0) }
            }
        }
        CATransaction.commit()
    }

    private func set(_ layer: CALayer, step: inout UInt8, opacity: Double) {
        let next = UInt8((min(1, max(0, opacity)) * Self.steps).rounded())
        guard next != step else { return }
        step = next
        layer.opacity = Float(Double(next) / Self.steps)
    }

    /// Offscreen snapshots (`cacheDisplay`) draw views, not layers.
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for (layers, steps) in [(glows, glowSteps), (dots, dotSteps)] {
            for (layer, step) in zip(layers, steps) where step != .max && step > 0 {
                context.setFillColor(dotColor.copy(alpha: Double(step) / Self.steps) ?? dotColor)
                context.fillEllipse(in: layer.frame)
            }
        }
    }

    /// Each dot's opacity, column by column from the left, each column from the top.
    var opacities: [Double] { dotSteps.map { $0 == .max ? 0 : Double($0) / Self.steps } }
}

/// Holds the view weakly, so a forgotten link ends itself.
@MainActor private final class DisplayLinkTarget: NSObject {
    private weak var view: DotMatrixView?

    init(_ view: DotMatrixView) { self.view = view }

    @objc func tick(_ link: CADisplayLink) {
        guard let view else { return link.invalidate() }
        view.tick()
    }
}
