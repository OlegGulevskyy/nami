import AppKit
import AVFoundation
import Testing
@testable import NamiStudio

@MainActor struct StudioNavigationTests {
    typealias Page = StudioView.Page

    @Test func railAndSheetReachEveryPage() {
        #expect(Page.rail == [.model, .vocabulary, .snippets, .actions])
        #expect(Page.sheetSections == [.settings, .model, .vocabulary, .snippets, .actions, .shortcuts])
        #expect(Set(Page.sheetSections(labs: true) + [.dictate]) == Set(Page.allCases))
        #expect(Page.settings.railTitle == "General")
        #expect(Page.shortcuts.railTitle == "Shortcuts")
        #expect(Page.model.railTitle == "Models")
        for page in Page.allCases {
            #expect(NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil) != nil)
        }
    }

    /// ⌘1 to ⌘6 run down the sheet's list, and the rail labels each icon with the number that opens it.
    @Test func commandNumbersFollowTheSheetListTopToBottom() {
        #expect((1...6).map { Page.section(forShortcut: $0) } == Page.sheetSections)
        #expect(Page.section(forShortcut: 0) == nil && Page.section(forShortcut: 7) == nil)
        #expect(Page.sheetSections.map(\.shortcutLabel) == ["⌘1", "⌘2", "⌘3", "⌘4", "⌘5", "⌘6"])
        #expect(Page.settings.shortcutLabel == "⌘1" && Page.shortcuts.shortcutLabel == "⌘6")
        #expect(Page.dictate.shortcutLabel == nil)
        for item in Page.rail + [.settings] {
            #expect(item.shortcutNumber.flatMap { Page.section(forShortcut: $0) } == item)
        }
    }

    @Test func setupFoldsOnceEveryPermissionIsGranted() {
        func permissions(microphone: AVAuthorizationStatus = .authorized, input: Bool = true,
                         accessibility: Bool = true) -> StudioPermissions {
            StudioPermissions(microphoneStatus: { microphone }, inputMonitoringStatus: { input },
                              accessibilityStatus: { accessibility }, requestAccessibility: { false },
                              requestMicrophone: { false }, requestInputMonitoring: { false }, openSettings: { _ in false })
        }
        let folded = SetupFold(permissions: permissions(), expanded: false)
        #expect(folded.showsSummary && !folded.showsPermissions)
        let opened = SetupFold(permissions: permissions(), expanded: true)
        #expect(opened.showsSummary && opened.showsPermissions)
        let missing = [permissions(microphone: .denied), permissions(microphone: .notDetermined),
                       permissions(input: false), permissions(accessibility: false)]
        for permissions in missing {
            for expanded in [false, true] {
                let fold = SetupFold(permissions: permissions, expanded: expanded)
                #expect(!fold.showsSummary && fold.showsPermissions)
            }
        }
    }

    @Test func stageMorphsIntoTheHeaderAlongTheScroll() {
        let size = CGSize(width: 1080, height: 850)
        let start = StageLayout(size: size, offset: 0, button: .pill) { $0 ? 120 : 200 }
        #expect(start.progress == 0)
        #expect(start.stageHeight == 700)
        #expect(start.wave.width == 1080)
        #expect(start.wave.height == 230)
        #expect(start.wave.midX == 540)
        #expect(start.button.height == 54 && start.button.width == 200 && start.button.midX == 540)
        #expect(start.chipsCenter.x == 540 && start.chipsScale == 1)
        #expect(start.hintOpacity == 1 && start.cueOpacity == 1)
        // The waveform, button and chips stack in the middle of the window above the history's peek.
        #expect(start.wave.maxY + 26 == start.button.minY)
        #expect(start.button.maxY + 22 + 17 == start.chipsCenter.y)

        let end = StageLayout(size: size, offset: start.scrollRange, button: .pill) { $0 ? 120 : 200 }
        #expect(end.progress == 1 && end.stageHeight == 76)
        #expect(end.wave.width == 360 && end.wave.height == 42 && end.wave.midY == 38)
        #expect(end.wave.midX == 512)
        #expect(end.compactPill && end.button.height == 36 && end.button.width == 120)
        #expect(end.button.minX == end.wave.maxX + 18 && end.button.midY == 38)
        #expect(end.chipsCenter == CGPoint(x: 190, y: 38) && end.chipsScale == 0.92)
        #expect(end.hintOpacity == 0 && end.cueOpacity == 0)

        let past = StageLayout(size: size, offset: start.scrollRange + 500, button: .pill) { _ in 120 }
        #expect(past.progress == 1)
        let middle = StageLayout(size: size, offset: start.scrollRange / 2, button: .pill) { _ in 120 }
        #expect(middle.eased == 0.5 && middle.wave.width == (1080 + 360) / 2)
        let early = StageLayout(size: size, offset: start.scrollRange * 0.25, button: .pill) { _ in 120 }
        #expect(early.eased == 0.125 && !early.compactPill)
    }

    /// Every scroll position between the ends, not only the ends: everything moves one way, and the
    /// waveform, button and chips stay on the stage's background, never over the history below it.
    @Test(arguments: [RecordButtonStyle.pill, .solid], [CGSize(width: 1080, height: 850), CGSize(width: 760, height: 600)])
    func stageGlidesThroughEveryScrollPosition(style: RecordButtonStyle, size: CGSize) {
        let range = Double(size.height) - StageLayout.peek - StageLayout.compact
        var previous: StageLayout?
        for step in 0...Int(range) {
            let layout = StageLayout(size: size, offset: Double(step), button: style) { $0 ? 110 : 190 }
            #expect(layout.button.maxY <= layout.stageHeight)
            #expect(layout.wave.maxY <= layout.stageHeight)
            #expect(layout.chipsCenter.y + 17 * layout.chipsScale <= layout.stageHeight)
            #expect(layout.button.minX >= 0 && layout.button.maxX <= size.width)
            if let previous {
                #expect(layout.eased >= previous.eased)
                #expect(layout.stageHeight <= previous.stageHeight)
                #expect(layout.wave.width <= previous.wave.width && layout.wave.height <= previous.wave.height)
                #expect(layout.button.height <= previous.button.height)
                #expect(layout.button.midY <= previous.button.midY)
                #expect(layout.chipsScale <= previous.chipsScale && layout.chipsCenter.y <= previous.chipsCenter.y)
            }
            previous = layout
        }
        let end = StageLayout(size: size, offset: range, button: style) { $0 ? 110 : 190 }
        #expect(end.button.height == (style == .pill ? 36 : 40) && end.button.midY == 38)
        #expect(end.button.minX >= end.wave.maxX + 18 - 0.001 && end.chipsScale == 0.92)
    }

    @Test func translateGlyphStaysInsideItsBox() {
        let bounds = TranslateGlyph().path(in: CGRect(x: 0, y: 0, width: 14, height: 14)).boundingRect
        #expect(bounds.minX >= 0 && bounds.minY >= 0 && bounds.maxX <= 14 && bounds.maxY <= 14)
        #expect(bounds.width > 9 && bounds.height > 9)
    }

    @Test func solidButtonIsARoundDiscThatShrinksToFortyPoints() {
        let size = CGSize(width: 1080, height: 850)
        let start = StageLayout(size: size, offset: 0, button: .solid) { _ in 999 }
        #expect(start.button.width == 88 && start.button.height == 88)
        let end = StageLayout(size: size, offset: start.scrollRange, button: .solid) { _ in 999 }
        #expect(end.button.width == 40 && end.button.height == 40 && !end.compactPill)
        let narrow = StageLayout(size: CGSize(width: 600, height: 700), offset: 0, button: .solid) { _ in 999 }
        #expect(narrow.narrow && narrow.button.width == 76 && narrow.wave.height == 160)
    }

    @Test func pillSaysWhatTheSessionIsDoing() {
        #expect(PillContent.of(phase: .idle, awaitingMicrophone: false) == .dictate)
        #expect(PillContent.of(phase: .failed, awaitingMicrophone: false) == .dictate)
        #expect(PillContent.of(phase: .recording, awaitingMicrophone: false) == .listening)
        #expect(PillContent.of(phase: .recording, awaitingMicrophone: true) == .working("Getting ready"))
        #expect(PillContent.of(phase: .processing, awaitingMicrophone: false) == .working("Thinking"))
        #expect(PillContent.of(phase: .processing, awaitingMicrophone: false).waveMode == .thinking)
        #expect(PillContent.listening.waveMode == .listening)
        #expect(PillContent.dictate.waveMode == .idle)
        let key = "⌥⌘ ×2"
        let full = PillMetrics.width(.dictate, compact: false, key: key)
        #expect(full > PillMetrics.width(.dictate, compact: false, key: nil))
        #expect(PillMetrics.width(.dictate, compact: true, key: key) == PillMetrics.width(.dictate, compact: true, key: nil))
        #expect(PillMetrics.width(.listening, compact: false, key: key) > PillMetrics.width(.working("Thinking"), compact: false, key: key) - 20)
        #expect(LanguageChips.sourceLabel("auto") == "Auto" && LanguageChips.sourceLabel("fr") == "FR")
    }
}
