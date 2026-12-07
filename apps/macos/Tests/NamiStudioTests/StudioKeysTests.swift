import AppKit
import KeyboardShortcuts
import NamiAudio
import NamiCore
import ObjectiveC
import Observation
import SwiftUI
import Testing
@testable import NamiStudio

/// Records AppKit's beep for a key nothing took, `noResponderFor(keyDown:)`, instead of playing it.
enum Beeps {
    nonisolated(unsafe) static var heard: [String] = []
    nonisolated(unsafe) private static var listening = false

    static func listen() {
        guard !listening else { return }
        listening = true
        let selector = NSSelectorFromString("noResponderFor:")
        for type in [NSResponder.self, NSWindow.self, NSApplication.self] as [AnyClass] {
            guard let method = class_getInstanceMethod(type, selector) else { continue }
            if let parent = class_getSuperclass(type), let inherited = class_getInstanceMethod(parent, selector),
               method_getImplementation(inherited) == method_getImplementation(method) { continue }
            let record: @convention(block) (AnyObject, Selector) -> Void = { _, event in
                if event == #selector(NSResponder.keyDown(with:)) { heard.append(NSStringFromSelector(event)) }
            }
            method_setImplementation(method, imp_implementationWithBlock(record))
        }
    }

    /// Sends the event the way AppKit does, through local monitors and the responder chain.
    @MainActor static func send(_ event: NSEvent) -> [String] {
        listen()
        heard = []
        NSApp.sendEvent(event)
        return heard
    }
}

@MainActor private final class NoCapture: AudioCapturing {
    let inputDescription = "Test"
    func start() async throws -> AsyncThrowingStream<AudioChunk, Error> { throw EngineError.noAudio }
    func stop() {}
}

@MainActor @Suite(.serialized) struct StudioKeysTests {
    typealias Page = StudioView.Page

    final class Recorded {
        var records = 0
        var escapes = 0
        var opened: [Page] = []
        var held: [Bool] = []
    }

    private func setUp(_ extra: [NSView] = []) -> (NSWindow, StudioKeys.MonitorView, Recorded) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let monitor = StudioKeys.MonitorView()
        let recorded = Recorded()
        monitor.record = { recorded.records += 1 }
        monitor.escape = { recorded.escapes += 1 }
        monitor.open = { recorded.opened.append($0) }
        monitor.commandHeld = { recorded.held.append($0) }
        window.contentView?.addSubview(monitor)
        extra.forEach { window.contentView?.addSubview($0) }
        return (window, monitor, recorded)
    }

    private func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [],
                     repeated: Bool = false, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: characters,
                                      charactersIgnoringModifiers: characters, isARepeat: repeated, keyCode: code))
    }

    private func escape(in window: NSWindow) throws -> NSEvent { try key(53, "\u{1b}", in: window) }

    private func editing(_ window: NSWindow) -> Bool { (window.firstResponder as? NSText)?.isEditable ?? false }

    @Test func spaceRecordsOnlyWhileNothingTakesTyping() throws {
        let field = NSTextView()
        let (window, monitor, recorded) = setUp([field])
        defer { monitor.remove(); window.close() }
        monitor.spaceRecords = true
        window.makeFirstResponder(nil)
        #expect(monitor.handle(try key(49, " ", in: window)) == nil)
        #expect(monitor.handle(try key(49, " ", .command, in: window)) != nil)
        #expect(monitor.handle(try key(49, " ", repeated: true, in: window)) != nil)
        window.makeFirstResponder(field)
        #expect(monitor.handle(try key(49, " ", in: window)) != nil)
        window.makeFirstResponder(nil)
        monitor.spaceRecords = false
        #expect(monitor.handle(try key(49, " ", in: window)) != nil)
        #expect(recorded.records == 1)
    }

    @Test func escapeLeavesATextFieldBeforeClosingTheSheet() throws {
        let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
        let (window, monitor, recorded) = setUp([field])
        defer { monitor.remove(); window.close() }
        monitor.sheetOpen = true
        #expect(window.makeFirstResponder(field) && editing(window))
        #expect(monitor.handle(try escape(in: window)) == nil)
        #expect(!editing(window) && recorded.escapes == 0)
        #expect(monitor.handle(try escape(in: window)) == nil)
        #expect(recorded.escapes == 1)

        // On the main screen a focused field, such as search, keeps its own Esc.
        monitor.sheetOpen = false
        #expect(window.makeFirstResponder(field) && editing(window))
        #expect(monitor.handle(try escape(in: window)) != nil)
        #expect(editing(window) && recorded.escapes == 1)
        window.makeFirstResponder(nil)
        #expect(monitor.handle(try escape(in: window)) == nil)
        #expect(recorded.escapes == 2)
    }

    @Test func aCancelButtonOnTheOpenPageTakesEscapeFirst() throws {
        final class Flag { var cancelled = false }
        let flag = Flag()
        let page = NSHostingView(rootView: Button("Cancel") { flag.cancelled = true }.keyboardShortcut(.cancelAction))
        page.frame = NSRect(x: 0, y: 0, width: 200, height: 60)
        let (window, monitor, recorded) = setUp([page])
        defer { monitor.remove(); window.close() }
        page.layoutSubtreeIfNeeded()
        monitor.sheetOpen = true
        #expect(monitor.handle(try escape(in: window)) == nil)
        #expect(flag.cancelled && recorded.escapes == 0)
    }

    @Test func commandNumbersOpenEverySectionEvenFromATextField() throws {
        let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
        let (window, monitor, recorded) = setUp([field])
        defer { monitor.remove(); window.close() }
        let keys: [(UInt16, String)] = [(18, "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"), (22, "6")]
        for (code, digit) in keys {
            #expect(monitor.handle(try key(code, digit, .command, in: window)) == nil)
        }
        #expect(recorded.opened == Page.sheetSections)
        window.makeFirstResponder(field)
        #expect(monitor.handle(try key(19, "2", .command, in: window)) == nil)
        #expect(recorded.opened.last == .model)
        #expect(monitor.handle(try key(26, "7", .command, in: window)) != nil)
        #expect(monitor.handle(try key(18, "1", [.command, .shift], in: window)) != nil)
        #expect(monitor.handle(try key(18, "1", in: window)) != nil)
        #expect(recorded.opened.count == 7)
    }

    @Test func holdingCommandAloneShowsTheNumbers() throws {
        let (window, monitor, recorded) = setUp()
        defer { monitor.remove(); window.close() }
        func flags(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, characters: "",
                                          charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55))
        }
        #expect(monitor.handle(try flags(.command)) != nil)
        #expect(monitor.handle(try flags([.command, .shift])) != nil)
        #expect(monitor.handle(try flags([])) != nil)
        #expect(recorded.held == [true, false, false])
    }

    @Test func handledKeysAreConsumedWithoutABeep() throws {
        let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
        let (window, monitor, recorded) = setUp([field])
        window.orderBack(nil)
        window.makeKey()
        defer { monitor.remove(); window.orderOut(nil); window.close() }
        func flags(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, characters: "",
                                          charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55))
        }
        monitor.spaceRecords = true
        monitor.sheetOpen = true
        window.makeFirstResponder(nil)
        #expect(Beeps.send(try key(49, " ", in: window)).isEmpty)
        for (code, digit) in [(UInt16(18), "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"), (22, "6")] {
            #expect(Beeps.send(try key(code, digit, .command, in: window)).isEmpty, "⌘\(digit)")
        }
        #expect(Beeps.send(try escape(in: window)).isEmpty)
        #expect(window.makeFirstResponder(field))
        #expect(Beeps.send(try escape(in: window)).isEmpty)
        #expect(!editing(window))
        #expect(Beeps.send(try flags(.command)).isEmpty)
        #expect(Beeps.send(try flags([])).isEmpty)
        #expect(recorded.records == 1 && recorded.opened == Page.sheetSections && recorded.escapes == 1)
        #expect(recorded.held == [true, false])

        // Keys it doesn't use go on unchanged: a field still types, and an unused shortcut reaches AppKit.
        #expect(window.makeFirstResponder(field))
        #expect(Beeps.send(try key(0, "a", in: window)).isEmpty)
        #expect(field.currentEditor()?.string == "a")
        window.makeFirstResponder(nil)
        #expect(Beeps.send(try key(26, "7", .command, in: window)) == ["keyDown:"])
    }

    @Test func aListeningShortcutRecorderGetsEveryKey() throws {
        let recorder = KeyboardShortcuts.RecorderCocoa(shortcut: nil)
        let (window, monitor, recorded) = setUp([recorder])
        defer { window.makeFirstResponder(nil); monitor.remove(); window.close() }
        monitor.sheetOpen = true
        monitor.spaceRecords = true
        #expect(window.makeFirstResponder(recorder))
        #expect(monitor.handle(try key(18, "1", .command, in: window)) != nil)
        #expect(monitor.handle(try escape(in: window)) != nil)
        #expect(monitor.handle(try key(49, " ", in: window)) != nil)
        #expect(recorded.opened.isEmpty && recorded.escapes == 0 && recorded.records == 0)
    }

    @Observable final class PageBox { var page: Page = .dictate }

    /// The real window, keys sent as AppKit sends them: each shortcut acts and nothing beeps.
    @Test func keysDriveTheRealWindowWithoutABeep() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nami-keys-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = StudioSession(project: directory, historyDirectory: directory.appendingPathComponent("History"),
            permissions: StudioPermissions(microphoneStatus: { .authorized }, inputMonitoringStatus: { true },
                accessibilityStatus: { true }, requestAccessibility: { false },
                requestMicrophone: { false }, requestInputMonitoring: { false }, openSettings: { _ in false }),
            pastePreparer: { { _, _ in .targetUnavailable } }, modelDirectory: directory.appendingPathComponent("Models"),
            captureBuilder: { _ in NoCapture() },
            inputDevicesProvider: { [] }, clipboardWriter: { _ in true })
        let box = PageBox()
        let host = NSHostingView(rootView: StudioView(session: session, page: Bindable(box).page).frame(width: 1080, height: 850))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 1080, height: 850),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        window.makeKey()
        defer { window.orderOut(nil); window.contentView = nil }
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
            host.layoutSubtreeIfNeeded()
        }
        func find(_ view: NSView) -> StudioKeys.MonitorView? {
            (view as? StudioKeys.MonitorView) ?? view.subviews.lazy.compactMap(find).first
        }
        try await settle()
        let monitor = try #require(find(host))

        for (code, digit, section) in [(UInt16(22), "6", Page.shortcuts), (18, "1", .settings), (19, "2", .model)] {
            #expect(Beeps.send(try key(code, digit, .command, in: window)).isEmpty, "⌘\(digit)")
            #expect(box.page == section)
            try await settle()
        }
        #expect(monitor.sheetOpen)
        #expect(Beeps.send(try escape(in: window)).isEmpty)
        #expect(box.page == .dictate)
        try await settle()
        #expect(!monitor.sheetOpen)

        #expect(Beeps.send(try key(3, "f", .command, in: window)).isEmpty, "⌘F")
        try await settle()
        try await Task.sleep(for: .milliseconds(100))
        #expect(Beeps.send(try escape(in: window)).isEmpty, "Esc in search")
        try await settle()
        window.makeFirstResponder(nil)
        #expect(Beeps.send(try escape(in: window)).isEmpty, "Esc on the main screen")
        for (code, character, flags) in [(UInt16(15), "r", NSEvent.ModifierFlags.command), (49, " ", [])] {
            #expect(Beeps.send(try key(code, character, flags, in: window)).isEmpty, "\(character)")
            #expect(session.phase != .idle)
            session.cancel()
            try await settle()
        }
        #expect(box.page == .dictate)
    }

    /// The Translate panel takes its own keys: Return, Esc, arrows, Tab and ⌘C.
    @Test func translatePanelKeysDoNotBeep() throws {
        _ = NSApplication.shared
        let panel = TranslationPanelWindow(contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 200),
                                           styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = NSView()
        panel.acceptsKeys = true
        var taken: [TranslationKey] = []
        panel.onKey = { taken.append($0); return true }
        panel.orderBack(nil)
        panel.makeKey()
        defer { panel.orderOut(nil); panel.close() }
        let keys: [(UInt16, String, NSEvent.ModifierFlags)] = [(36, "\r", []), (53, "\u{1b}", []), (123, "", []), (124, "", []),
                                                               (48, "\t", []), (8, "c", .command)]
        for (code, character, flags) in keys {
            #expect(Beeps.send(try key(code, character, flags, in: panel)).isEmpty, "\(character)")
        }
        #expect(taken == [.insert, .dismiss, .previous, .next, .flip, .copy])
    }
}
