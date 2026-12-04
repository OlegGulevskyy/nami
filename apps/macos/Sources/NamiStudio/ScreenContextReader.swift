import AppKit
@preconcurrency import ApplicationServices
import NamiCore
import os

/// Screen context for a recording: read once when it starts, in parallel with the microphone.
public struct ScreenContextReading: Sendable {
    public var capture: @MainActor @Sendable () async -> ScreenContext?

    public init(capture: @escaping @MainActor @Sendable () async -> ScreenContext?) { self.capture = capture }

    public static var unavailable: Self { ScreenContextReading(capture: { nil }) }

    /// Live Accessibility access for the app only; tests must never pass this.
    @MainActor public static func system(timeout: Duration = ScreenContextReader.timeout) -> Self {
        ScreenContextReading(capture: { await ScreenContextReader.capture(timeout: timeout) })
    }
}

/// Reads the frontmost app through the Accessibility permission Nami already has for pasting.
/// Password managers are never inspected and secure text fields never read. The result is
/// used for this recording only and never saved.
public enum ScreenContextReader {
    /// Reading runs while the microphone starts, so it never adds time after Stop.
    public static let timeout: Duration = .milliseconds(150)
    private static let log = Logger(subsystem: "local.nami.studio", category: "ScreenContext")
    nonisolated private static let exposed = OSAllocatedUnfairLock(initialState: Set<pid_t>())

    @MainActor static func capture(timeout: Duration) async -> ScreenContext? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let name = app.localizedName ?? "", bundleID = app.bundleIdentifier ?? "", pid = app.processIdentifier
        guard !ScreenContextPrivacy.isPasswordManager(bundleID: bundleID, appName: name) else { return nil }
        let started = ContinuousClock.now
        let context = await firstResult(within: timeout) {
            ScreenContextHarvester.harvest(appName: name, bundleID: bundleID) { AXScreenElement.application(pid) }
        }
        log.debug("Screen context in \(started.secondsElapsed * 1_000, privacy: .public) ms: \(context?.terms.count ?? -1, privacy: .public) terms")
        return context
    }

    /// Accessibility calls block until the app answers and cannot be cancelled, so they run
    /// on a background queue and a slow app simply yields no context.
    static func firstResult(within timeout: Duration, _ work: @escaping @Sendable () -> ScreenContext?) async -> ScreenContext? {
        await withCheckedContinuation { (continuation: CheckedContinuation<ScreenContext?, Never>) in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (ScreenContext?) -> Void = { value in
                guard resumed.withLock({ done in defer { done = true }; return !done }) else { return }
                continuation.resume(returning: value)
            }
            DispatchQueue.global(qos: .userInitiated).async { finish(work()) }
            let parts = timeout.components
            let nanoseconds = Int(parts.seconds) * 1_000_000_000 + Int(parts.attoseconds / 1_000_000_000)
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .nanoseconds(nanoseconds)) { finish(nil) }
        }
    }

    /// Electron and Chromium apps build their Accessibility tree only once asked.
    nonisolated static func expose(_ application: AXUIElement, pid: pid_t) {
        if exposed.withLock({ $0.insert(pid).inserted }) {
            AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
    }
}

/// `AXUIElement` as a `ScreenContextElement`, with a short per-call timeout.
struct AXScreenElement: ScreenContextElement {
    let element: AXUIElement
    static let messagingTimeout: Float = 0.1

    init(_ element: AXUIElement) {
        self.element = element
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
    }

    static func application(_ pid: pid_t) -> AXScreenElement {
        let application = AXUIElementCreateApplication(pid)
        ScreenContextReader.expose(application, pid: pid)
        return AXScreenElement(application)
    }

    func string(_ attribute: String) -> String? { value(attribute) as? String }

    func element(_ attribute: String) -> AXScreenElement? {
        guard let found = value(attribute), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        return AXScreenElement(found as! AXUIElement)
    }

    func url(_ attribute: String) -> URL? {
        guard let found = value(attribute) else { return nil }
        if let url = found as? URL { return url }
        return (found as? String).flatMap(URL.init(string:))
    }

    func integer(_ attribute: String) -> Int? { (value(attribute) as? NSNumber)?.intValue }

    func range(_ attribute: String) -> NSRange? {
        guard let found = value(attribute), CFGetTypeID(found) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(found as! AXValue, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    func string(for range: NSRange) -> String? {
        var cfRange = CFRange(location: range.location, length: range.length)
        guard let parameter = AXValueCreate(.cfRange, &cfRange) else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         parameter, &result) == .success else { return nil }
        return result as? String
    }

    private func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }
}
