import AppKit
import SwiftUI
import Testing
@testable import NamiStudio

/// Scrolls the real main screen in a window and looks for the record button where the layout puts it,
/// so a button left behind by an animation fails here and not only in screenshots.
@Test @MainActor func recordButtonFollowsTheScrollIntoTheHeader() async throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nami-stage-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let session = StudioSession(project: directory, historyDirectory: directory.appendingPathComponent("History"),
        permissions: StudioPermissions(microphoneStatus: { .authorized }, inputMonitoringStatus: { true },
            accessibilityStatus: { true }, requestAccessibility: { false },
            requestMicrophone: { false }, requestInputMonitoring: { false }, openSettings: { _ in false }),
        pastePreparer: { { _, _ in .targetUnavailable } }, modelDirectory: directory.appendingPathComponent("Models"),
        captureBuilder: { _ in fatalError("Scrolling must not open the microphone") },
        inputDevicesProvider: { [] }, clipboardWriter: { _ in true })
    let size = CGSize(width: 1080, height: 850)
    let host = NSHostingView(rootView: StudioView(session: session, page: .constant(.dictate)).frame(width: size.width, height: size.height))
    host.appearance = NSAppearance(named: .darkAqua)
    let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.orderOut(nil); window.contentView = nil }

    func settle() async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        host.layoutSubtreeIfNeeded()
    }
    /// Bright pixels, the pill's label, inside a rect given in top-down window points.
    func brightPixels(in rect: CGRect) throws -> Int {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = Double(bitmap.pixelsWide) / size.width
        var count = 0
        for y in stride(from: Int(rect.minY * scale), to: Int(rect.maxY * scale), by: 1) {
            for x in stride(from: Int(rect.minX * scale), to: Int(rect.maxX * scale), by: 1) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.brightnessComponent > 0.6 { count += 1 }
            }
        }
        return count
    }
    func scrollView(in view: NSView) -> NSScrollView? {
        view.subviews.lazy.compactMap { ($0 as? NSScrollView) ?? scrollView(in: $0) }.first
    }

    try await settle()
    let range = size.height - StageLayout.peek - StageLayout.compact
    let history = try #require(scrollView(in: host))
    for fraction in [0.0, 0.3, 0.6, 1.0] {
        history.contentView.scroll(to: NSPoint(x: 0, y: range * fraction))
        history.reflectScrolledClipView(history.contentView)
        try await settle()
        let expected = StageLayout(size: size, offset: range * fraction, button: .pill) { compact in
            PillMetrics.width(.dictate, compact: compact, key: session.modifierShortcut.enabled ? "⌥⌘ ×2" : nil)
        }
        #expect(try brightPixels(in: expected.button.insetBy(dx: 4, dy: 4)) > 80, "At \(fraction)")
    }
}
