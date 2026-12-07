import CoreGraphics

/// Recognizes complete, modifier-only taps. No key characters are inspected.
struct ModifierTapGesture {
    enum Action: Equatable { case start, stop }
    /// Dictation: Option and Command together, on either side.
    static let chord: CGEventFlags = [.maskAlternate, .maskCommand]
    static let relevant: CGEventFlags = [.maskAlternate, .maskCommand, .maskControl, .maskShift, .maskSecondaryFn]
    /// Device-dependent bits from IOLLEvent.h that tell the two Command keys apart.
    static let rightCommandKey = CGEventFlags(rawValue: 0x10)
    static let leftCommandKey = CGEventFlags(rawValue: 0x08)
    /// Commands: the right Command key alone. Neither macOS nor apps use it by itself.
    static var command: Self { Self(target: .maskCommand, requiredKeys: rightCommandKey, excludedKeys: leftCommandKey) }
    /// Translate on or off: the dictation chord with Shift, tapped twice even while recording.
    static var translate: Self { Self(target: [.maskShift, .maskAlternate, .maskCommand], stopsWithOneTap: false) }

    let target: CGEventFlags
    let requiredKeys: CGEventFlags
    let excludedKeys: CGEventFlags
    let stopsWithOneTap: Bool
    private var firstTap: Double?
    private var pressedAt: Double?
    private var sawChord = false
    private var interrupted = false
    private var phase: StudioPhase?

    init(target: CGEventFlags = Self.chord, requiredKeys: CGEventFlags = [], excludedKeys: CGEventFlags = [],
         stopsWithOneTap: Bool = true) {
        self.target = target
        self.requiredKeys = requiredKeys
        self.excludedKeys = excludedKeys
        self.stopsWithOneTap = stopsWithOneTap
    }

    mutating func reset() {
        self = Self(target: target, requiredKeys: requiredKeys, excludedKeys: excludedKeys, stopsWithOneTap: stopsWithOneTap)
    }

    mutating func handle(type: CGEventType, flags: CGEventFlags, time: Double, phase: StudioPhase) -> Action? {
        if self.phase != phase {
            reset()
            self.phase = phase
        }
        guard phase == .idle || phase == .failed || phase == .recording else { return nil }
        guard type == .flagsChanged else {
            // A key or mouse click makes this an ordinary shortcut, not a tap.
            firstTap = nil
            interrupted = pressedAt != nil || !flags.intersection(Self.relevant).isEmpty
            return nil
        }
        let modifiers = flags.intersection(Self.relevant)
        if !modifiers.isEmpty {
            if pressedAt == nil { pressedAt = time }
            if !modifiers.subtracting(target).isEmpty {
                interrupted = true
                firstTap = nil
            }
            if modifiers == target && flags.contains(requiredKeys) && flags.isDisjoint(with: excludedKeys) { sawChord = true }
            return nil
        }

        let valid = sawChord && !interrupted && pressedAt.map { time - $0 <= 0.6 } == true
        pressedAt = nil
        sawChord = false
        interrupted = false
        guard valid else { firstTap = nil; return nil }
        if phase == .recording && stopsWithOneTap { firstTap = nil; return .stop }
        if let firstTap, time - firstTap <= 0.5 {
            self.firstTap = nil
            return .start
        }
        firstTap = time
        return nil
    }
}
