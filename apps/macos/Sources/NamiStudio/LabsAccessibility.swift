import AppKit
import ApplicationServices
import NamiCore
import SystemConfiguration

extension LabsEnvironment {
    public static func system() -> LabsEnvironment {
        LabsEnvironment(focusedField: { AccessibilityFieldProbe.focusedField() }, sync: .system())
    }
}

extension LabsSyncEnvironment {
    public static func system() -> LabsSyncEnvironment {
        let name = (SCDynamicStoreCopyComputerName(nil, nil) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return LabsSyncEnvironment(transport: .live, device: name?.isEmpty == false ? name! : "Mac", version: version ?? "dev")
    }
}

final class AccessibilityFieldProbe: FieldProbing, @unchecked Sendable {
    private let element: AXUIElement
    private let pid: pid_t

    private init(element: AXUIElement, pid: pid_t) {
        self.element = element
        self.pid = pid
        AXUIElementSetMessagingTimeout(element, 0.25)
    }

    static func focusedField() -> FocusedField {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.25)
        guard let application = element(systemWide, kAXFocusedApplicationAttribute) else { return FocusedField() }
        var pid: pid_t = 0
        guard AXUIElementGetPid(application, &pid) == .success else { return FocusedField() }
        let app = NSRunningApplication(processIdentifier: pid)
        let bundleID = app?.bundleIdentifier
        if ScreenContextPrivacy.isPasswordManager(bundleID: bundleID ?? "", appName: app?.localizedName ?? "") {
            return FocusedField(bundleID: bundleID, secure: true)
        }
        guard pid != ProcessInfo.processInfo.processIdentifier, AXIsProcessTrusted() else { return FocusedField(bundleID: bundleID) }
        AXUIElementSetMessagingTimeout(application, 0.25)
        guard let focused = element(application, kAXFocusedUIElementAttribute) else { return FocusedField(bundleID: bundleID) }
        if ScreenContextPrivacy.isSecureField(role: string(focused, kAXRoleAttribute), subrole: string(focused, kAXSubroleAttribute)) {
            return FocusedField(bundleID: bundleID, secure: true)
        }
        return FocusedField(bundleID: bundleID, probe: AccessibilityFieldProbe(element: focused, pid: pid))
    }

    func read() -> FieldReading {
        var role: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        guard status != .invalidUIElement else { return FieldReading(value: nil, focused: false, alive: false) }
        guard !ScreenContextPrivacy.isSecureField(role: role as? String, subrole: Self.string(element, kAXSubroleAttribute)) else {
            return FieldReading(value: nil, focused: false)
        }
        let focused = isFocused()
        if let count = Self.integer(element, kAXNumberOfCharactersAttribute), count > SpanLocator.fieldLimit {
            return FieldReading(value: nil, focused: focused)
        }
        return FieldReading(value: Self.string(element, kAXValueAttribute), focused: focused, cursor: cursor())
    }

    private func isFocused() -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.25)
        guard let application = Self.element(systemWide, kAXFocusedApplicationAttribute) else { return false }
        var focusedPID: pid_t = 0
        guard AXUIElementGetPid(application, &focusedPID) == .success, focusedPID == pid else { return false }
        AXUIElementSetMessagingTimeout(application, 0.25)
        guard let current = Self.element(application, kAXFocusedUIElementAttribute) else { return false }
        return CFEqual(current, element)
    }

    private func cursor() -> Int? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range.location + range.length
    }

    private static func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func integer(_ element: AXUIElement, _ attribute: String) -> Int? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? Int
    }
}
