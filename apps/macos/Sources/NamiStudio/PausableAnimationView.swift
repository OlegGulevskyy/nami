import AppKit

/// Animates with the display only while it can be seen: an ordered-out or covered window,
/// a hidden view or, when asked, another app in front stops it.
class PausableAnimationView: NSView {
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

    private var link: CADisplayLink?
    var isAnimating: Bool { link != nil }

    var frameRate: CAFrameRateRange { CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60) }
    var canAnimate: Bool { true }
    func willStartAnimating() {}
    func animationFrame(at time: Double) {}

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let window { NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: window) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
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

    func updateLink() {
        let visible = window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false
        let active = !pausesWhenInactive || NSApp?.isActive == true
        if visible && active && !isHiddenOrHasHiddenAncestor && canAnimate { start() } else { stop() }
    }

    func start() {
        if let link {
            link.preferredFrameRateRange = frameRate
            return
        }
        willStartAnimating()
        let link = displayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.tick(_:)))
        link.preferredFrameRateRange = frameRate
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    func refreshFrameRate() { link?.preferredFrameRateRange = frameRate }

    fileprivate func tick() {
        guard window?.isVisible == true else { return stop() }
        animationFrame(at: Date().timeIntervalSinceReferenceDate)
    }
}

/// Holds the view weakly, so a forgotten link ends itself.
@MainActor private final class DisplayLinkTarget: NSObject {
    private weak var view: PausableAnimationView?

    init(_ view: PausableAnimationView) { self.view = view }

    @objc func tick(_ link: CADisplayLink) {
        guard let view else { return link.invalidate() }
        view.tick()
    }
}
