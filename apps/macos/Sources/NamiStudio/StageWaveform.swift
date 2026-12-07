import AppKit
import SwiftUI

/// The main window's dot field, from the approved Nami Mac prototype. Idle, listening and
/// thinking each have a weight that eases in and out, every column's height is low-passed,
/// and at full size a small creature of eight nodes follows the pointer while idle.
struct StageWaveField {
    enum Mode: Equatable { case idle, listening, thinking }

    struct Dot: Equatable {
        var x: Double
        var y: Double
        var radius: Double
        var alpha: Double
    }

    private struct Node {
        var x = 0.0, y = 0.0
        let k, ph, sp, rad, r, s: Double
    }

    private struct Spark {
        let column: Int
        let row: Int
        var life: Double
    }

    private(set) var mode = Mode.idle
    private(set) var idle = 1.0
    private(set) var listening = 0.0
    private(set) var thinking = 0.0
    private(set) var attention = 0.0
    private(set) var voice = 0.0
    private(set) var time = 0.0
    private var thinkStart = 0.0
    private var smoothed: [Double] = []
    private var nodes: [Node]
    private var sparks: [Spark] = []
    private var random: () -> Double

    init(random: @escaping () -> Double = { Double.random(in: 0..<1) }) {
        self.random = random
        nodes = (0..<8).map { _ in
            Node(k: 3.5 + random() * 4.5, ph: random() * 6.28, sp: 0.9 + random() * 2.2,
                 rad: 8 + random() * 22, r: 7 + random() * 9, s: 0.35 + random() * 0.45)
        }
    }

    static func ease(_ t: Double) -> Double { t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2 }

    static func grid(width: Double, height: Double) -> (gap: Double, columns: Int, rows: Int) {
        let gap = max(5, min(9.5, height / 19))
        return (gap, Int((width / gap).rounded(.down)), max(5, Int((height / gap).rounded(.down)) | 1))
    }

    /// Idle drifts slowly in a bell around the middle.
    static func idleAmplitude(_ x: Double, time t: Double) -> Double {
        let bell = exp(-pow((x - 0.5) / 0.34, 2))
        let a = 0.2 + 0.13 * sin(t * 0.55 + x * 6.5) * sin(t * 0.27 + x * 2.2) + 0.05 * sin(t * 0.9 - x * 11)
        let breathe = 0.85 + 0.15 * sin(t * 0.45)
        return max(0.02, a * bell * breathe)
    }

    static func listeningAmplitude(_ x: Double, time t: Double, voice: Double) -> Double {
        let bell = exp(-pow((x - 0.5) / 0.32, 2))
        let n = sin(x * 21 + t * 7) * 0.5 + sin(x * 47 - t * 11) * 0.3 + sin(x * 9 + t * 3.1) * 0.4
        return min(1, max(0.05, (0.25 + 0.75 * voice) * (0.55 + 0.45 * n) * (0.35 + 0.65 * bell)))
    }

    mutating func set(_ mode: Mode) {
        guard mode != self.mode else { return }
        if mode == .thinking { thinkStart = time }
        self.mode = mode
    }

    /// Shows the current mode at once, for a view that was not on screen.
    mutating func settle() {
        idle = mode == .idle ? 1 : 0
        listening = mode == .listening ? 1 : 0
        thinking = mode == .thinking ? 1 : 0
        if mode == .thinking { thinkStart = time }
        smoothed = []
    }

    var isQuiet: Bool { mode == .idle && listening < 0.01 && thinking < 0.01 && attention < 0.01 }

    /// Advances `dt` seconds and returns the dots to draw, in a top-down space of `size`.
    /// `pointer` is the last pointer position in that space; `pointerIdle` is how long ago it moved.
    mutating func frame(dt rawDT: Double, size: CGSize, progress: Double, level: Double,
                        pointer: CGPoint?, pointerIdle: Double) -> [Dot] {
        let dt = min(0.05, max(0, rawDT))
        time += dt
        let t = time
        let frames = dt * 60
        let follow = mode == .listening ? 0.12 : 0.05
        voice += ((mode == .listening ? level : 0) - voice) * (1 - pow(1 - follow, frames))
        let kW = 1 - exp(-dt / 0.34)
        idle += ((mode == .idle ? 1 : 0) - idle) * kW
        listening += ((mode == .listening ? 1 : 0) - listening) * kW
        thinking += ((mode == .thinking ? 1 : 0) - thinking) * kW

        let w = Double(size.width), h = Double(size.height)
        let mX = pointer.map { Double($0.x) } ?? -1e4, mY = pointer.map { Double($0.y) } ?? -1e4
        let inside = mX > -40 && mX < w + 40 && mY > -90 && mY < h + 90
        let want = inside && pointerIdle < 1.4 ? 1.0 : 0
        attention += (want - attention) * (want > attention ? min(1, dt * 4.5) : min(1, dt * 0.5))

        var sum = 0.0
        for i in nodes.indices {
            let lead = i == 0
            let n = nodes[i]
            let ax = lead ? mX + 9 * sin(t * 2.3) : nodes[i - 1].x
            let ay = lead ? mY + 6 * cos(t * 1.9) : nodes[i - 1].y
            let jit = 1 + 0.35 * sin(t * 5.3 + n.ph * 3)
            let tx = ax + cos(n.ph + t * n.sp) * n.rad * (lead ? 0.3 : jit)
            let ty = ay + sin(n.ph * 1.3 + t * n.sp * 1.4) * n.rad * 0.75 * (lead ? 0.3 : jit)
            if attention < 0.02 {
                nodes[i].x = w / 2 + Double(i - 4) * 6
                nodes[i].y = h / 2
            } else {
                let k = min(1, dt * n.k)
                nodes[i].x += (tx - n.x) * k
                nodes[i].y += (ty - n.y) * k
            }
            sum += nodes[i].x
        }
        let folX = sum / Double(nodes.count)
        let eased = Self.ease(progress)
        let creature = attention * idle * (1 - eased)

        let (gap, cols, rows) = Self.grid(width: w, height: h)
        guard cols > 1, h > 0 else { return [] }
        let r = gap * 0.25
        let ox = (w - Double(cols - 1) * gap) / 2, oy = (h - Double(rows - 1) * gap) / 2
        let mid = Double(rows - 1) / 2
        let tt = t - thinkStart
        let fw = 0.26 * (1 - eased) + 0.05

        var blobs: [(Double, Double)] = []
        var ripple = -1.0
        if thinking > 0.01 {
            let cyc = tt.truncatingRemainder(dividingBy: 2.4) / 2.4
            let conv = cyc < 0.7 ? 1 - cyc / 0.7 : 0
            for k in 0..<3 {
                let a = tt * 2.4 + Double(k) * 2.094
                let radius = 0.08 + 0.34 * conv * (0.6 + 0.4 * sin(tt * 1.3 + Double(k)))
                blobs.append((0.5 + cos(a) * radius, 0.5 + sin(a) * radius * 1.6))
            }
            ripple = cyc >= 0.7 ? (cyc - 0.7) / 0.3 : -1
            if mode == .thinking && random() < 1 - pow(1 - 0.18, frames) {
                sparks.append(Spark(column: Int(random() * Double(cols)), row: Int(random() * Double(rows)), life: 1))
            }
        }

        var dots: [Dot] = []
        dots.reserveCapacity(cols * rows)
        for c in 0..<cols {
            let xn = Double(c) / Double(cols - 1)
            let fx = Self.smoothstep(0, fw, min(xn, 1 - xn))
            let target = idle * Self.idleAmplitude(xn, time: t) + listening * Self.listeningAmplitude(xn, time: t, voice: voice)
            if smoothed.count != cols { smoothed = Array(repeating: target, count: cols) }
            smoothed[c] += (target - smoothed[c]) * min(1, dt * 8)
            let cpx = ox + Double(c) * gap
            let amp = (smoothed[c] + creature * 0.14 * exp(-pow((cpx - folX) / (w * 0.03 + 22), 2))) * mid
            for rr in 0..<rows {
                let d = abs(Double(rr) - mid)
                let fy = Self.smoothstep(0, 0.45, Double(min(rr, rows - 1 - rr)) / Double(rows - 1))
                let base = 0.08 * fy
                var wa = base, ta = base
                if d <= amp + 0.5 {
                    let edge = min(1, max(0, amp + 0.5 - d))
                    wa = max(wa, (0.4 + 0.6 * (1 - d / (mid + 1))) * (0.3 + 0.7 * edge) * (0.35 + 0.65 * min(1, amp / (mid * 0.35))))
                }
                if thinking > 0.01 {
                    let yn = Double(rr) / Double(rows - 1)
                    var s = 0.0
                    for b in blobs {
                        let dx = (xn - b.0) * (w / h) * 0.55, dy = (yn - b.1) * 0.55
                        s += exp(-(dx * dx + dy * dy) / 0.006)
                    }
                    if ripple >= 0 {
                        let dx = (xn - 0.5) * (w / h) * 0.55, dy = (yn - 0.5) * 0.55
                        let dist = (dx * dx + dy * dy).squareRoot()
                        s += 0.55 * exp(-pow(dist - ripple * 0.9, 2) / 0.0025) * (1 - ripple)
                    }
                    ta = max(base, min(1, max(0, s)))
                }
                var a = wa * (1 - thinking) + ta * thinking
                var px = cpx, py = oy + Double(rr) * gap
                if creature > 0.01 {
                    var g = 0.0, qx = 0.0, qy = 0.0
                    for n in nodes {
                        let dx = n.x - px, dy = n.y - py, d2 = dx * dx + dy * dy
                        g += exp(-d2 / (2 * n.r * n.r)) * n.s
                        let pull = exp(-d2 / (2 * (n.r * 2.6) * (n.r * 2.6)))
                        qx += dx * pull
                        qy += dy * pull
                    }
                    let grit = 0.5 + 0.5 * sin(px * 0.23 + t * 4.7) * sin(py * 0.29 - t * 3.3)
                    a += creature * 0.6 * min(1, g) * (0.45 + 0.55 * grit)
                    px += qx * creature * 0.035
                    py += qy * creature * 0.035
                }
                a = min(1, a) * fx
                if a > 0.004 { dots.append(Dot(x: px, y: py, radius: r * (a > 0.3 ? 1.08 : 1), alpha: a)) }
            }
        }
        if !sparks.isEmpty {
            sparks = sparks.compactMap { spark in
                var spark = spark
                spark.life -= 0.04 * frames
                return spark.life > 0 ? spark : nil
            }
            for spark in sparks {
                let a = spark.life * 0.9 * thinking
                if a > 0.004 {
                    dots.append(Dot(x: ox + Double(spark.column) * gap, y: oy + Double(spark.row) * gap, radius: r * 1.15, alpha: a))
                }
            }
        }
        return dots
    }

    private static func smoothstep(_ a: Double, _ b: Double, _ v: Double) -> Double {
        let k = min(1, max(0, (v - a) / (b - a)))
        return k * k * (3 - 2 * k)
    }
}

/// Draws `StageWaveField` at up to 60 frames a second, 30 while it only drifts, and not at all
/// while the window is hidden or covered, Nami is in the background, or `paused` is set.
final class StageWaveformView: PausableAnimationView {
    var mode = StageWaveField.Mode.idle {
        didSet {
            guard mode != oldValue else { return }
            field.set(mode)
            refreshFrameRate()
        }
    }
    var meter: WaveformMeter?
    /// Snapshots only: a fixed microphone level instead of the meter's.
    var level: Double?
    var progress = 0.0
    var paused = false {
        didSet { if paused != oldValue { updateLink() } }
    }
    /// Snapshots only: seconds to run once the view has a size, before it is drawn.
    var warmUp = 0.0

    private var field = StageWaveField()
    private var dots: [StageWaveField.Dot] = []
    private var lastFrame: Double?
    private var pointer: NSPoint?
    private var pointerMoved = -Double.infinity
    private var tracking: NSTrackingArea?
    private weak var trackedView: NSView?
    private static let buckets = 48

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        pausesWhenInactive = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var canAnimate: Bool { !paused && bounds.width > 20 && bounds.height > 10 }

    override var frameRate: CAFrameRateRange {
        field.isQuiet ? CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    }

    override func willStartAnimating() {
        field.settle()
        lastFrame = nil
        advance(by: 0)
    }

    override func animationFrame(at time: Double) {
        let dt = lastFrame.map { time - $0 } ?? 1.0 / 60
        lastFrame = time
        let quiet = field.isQuiet
        advance(by: dt)
        if quiet != field.isQuiet { refreshFrameRate() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if !isAnimating {
            if warmUp > 0, canAnimate {
                for _ in 0..<Int(warmUp * 60) { advance(by: 1.0 / 60) }
                warmUp = 0
            } else {
                advance(by: 0)
            }
        }
        updateLink()
    }

    /// Moves the field on by `seconds`; snapshots and tests call it without a display link.
    func advance(by seconds: Double) {
        let now = Date().timeIntervalSinceReferenceDate
        let local = pointer.map { convert($0, from: nil) }
        let level = mode == .listening ? self.level ?? Double(meter?.level(at: now) ?? 0) : 0
        dots = field.frame(dt: seconds, size: bounds.size, progress: progress, level: level,
                           pointer: local, pointerIdle: now - pointerMoved)
        needsDisplay = true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let tracking, let trackedView { trackedView.removeTrackingArea(tracking) }
        tracking = nil
        super.viewWillMove(toWindow: newWindow)
    }

    /// The creature follows the pointer anywhere around the waveform, so the whole window is tracked.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let content = window?.contentView else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        content.addTrackingArea(area)
        tracking = area
        trackedView = content
    }

    override func mouseMoved(with event: NSEvent) {
        pointer = event.locationInWindow
        pointerMoved = Date().timeIntervalSinceReferenceDate
        if isAnimating, field.isQuiet { refreshFrameRate() }
    }

    override func mouseExited(with event: NSEvent) { pointerMoved = -.infinity }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Dots of a similar alpha share one path, so a frame is a few dozen fills.
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, !dots.isEmpty else { return }
        let light = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        let color = light ? NSColor.black.cgColor : NSColor.white.cgColor
        var paths = (0..<Self.buckets).map { _ in CGMutablePath() }
        var used = [Bool](repeating: false, count: Self.buckets)
        for dot in dots {
            let bucket = min(Self.buckets - 1, Int(dot.alpha * Double(Self.buckets)))
            paths[bucket].addEllipse(in: CGRect(x: dot.x - dot.radius, y: dot.y - dot.radius, width: dot.radius * 2, height: dot.radius * 2))
            used[bucket] = true
        }
        for bucket in 0..<Self.buckets where used[bucket] {
            context.setFillColor(color.copy(alpha: (Double(bucket) + 0.5) / Double(Self.buckets)) ?? color)
            context.addPath(paths[bucket])
            context.fillPath()
        }
    }

    var drawnDots: [StageWaveField.Dot] { dots }
}

struct StageWaveform: NSViewRepresentable {
    let mode: StageWaveField.Mode
    let meter: WaveformMeter?
    let progress: Double
    var paused = false
    /// Snapshots only: seconds to run before the first frame is drawn, at a fixed level.
    var warmUp = 0.0
    var level: Double?

    func makeNSView(context: Context) -> StageWaveformView {
        let view = StageWaveformView(frame: .zero)
        view.warmUp = warmUp
        update(view)
        return view
    }

    func updateNSView(_ view: StageWaveformView, context: Context) {
        update(view)
        view.updateLink()
    }

    private func update(_ view: StageWaveformView) {
        view.meter = meter
        view.level = level
        view.mode = mode
        view.progress = progress
        view.paused = paused
    }

    static func dismantleNSView(_ view: StageWaveformView, coordinator: ()) {
        view.stop()
    }
}
