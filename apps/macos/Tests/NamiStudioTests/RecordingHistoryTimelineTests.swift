import AppKit
import SwiftUI
import Testing
@testable import NamiStudio

@MainActor struct RecordingHistoryTimelineTests {
    /// The history scrolls under the stage: its offset drives the stage, and even a short
    /// history can scroll far enough for the stage to become the header.
    @Test func scrollingTheHistoryDrivesTheStage() async throws {
        _ = NSApplication.shared
        let size = CGSize(width: 800, height: 600)
        let stage = StageModel()
        let content = RecordingHistoryTimeline(runs: [run(.now, "Only entry")], size: size, stage: stage) {
            EmptyView()
        } row: { run in
            Text(run.transcript).frame(maxWidth: .infinity, alignment: .leading).frame(height: 60)
        }
        .frame(width: size.width, height: size.height)
        let host = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let scrollView = try #require(stage.historyScroll)
        let range = size.height - StageLayout.peek - StageLayout.compact
        for offset in [120.0, range, 0] {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            #expect(abs(stage.offset - offset) < 0.5, "At offset \(offset)")
        }
        #expect(scrollView.documentView.map { $0.frame.height - size.height >= range } == true)
    }

    /// The hovered row comes from frames in the content's own coordinates plus the
    /// content's offset, never from rows observing the scroll.
    @Test func layoutFindsHoveredRowFromContentFrames() {
        let ids = (0..<4).map { _ in UUID() }
        let layout = HistoryLayout()
        for (index, y) in [0.0, 100, 218, 318].enumerated() {
            layout.rows[ids[index]] = CGRect(x: 0, y: y, width: 500, height: 100)
        }
        layout.shown = Set(ids)
        layout.contentTop = -205
        #expect(layout.hoveredRow == nil)
        layout.pointer = CGPoint(x: 10, y: 20)
        #expect(layout.hoveredRow == ids[2])
        // Rows scrolling under a pointer that stays put.
        layout.contentTop = -310
        #expect(layout.hoveredRow == ids[3])
        // A row the lazy stack let go of no longer counts, even though its frame is kept.
        layout.shown.remove(ids[3])
        #expect(layout.hoveredRow == nil)
        layout.shown.insert(ids[3])
        layout.pointer = nil
        #expect(layout.hoveredRow == nil)
    }

    @Test func groupsPreserveNewestFirstOrderByDay() {
        let calendar = Calendar(identifier: .gregorian)
        let day = { (d: Int, h: Int) in calendar.date(from: DateComponents(year: 2026, month: 1, day: d, hour: h))! }
        let runs = [run(day(2, 18), "c"), run(day(2, 9), "b"), run(day(1, 23), "a")]
        let groups = RecordingHistoryTimeline<EmptyView, EmptyView>.grouped(runs[...], calendar: calendar)
        #expect(groups.map(\.date) == [calendar.startOfDay(for: day(2, 0)), calendar.startOfDay(for: day(1, 0))])
        #expect(groups.map { $0.runs.map(\.transcript) } == [["c", "b"], ["a"]])
    }

    @Test func dayLabelsSayTodayAndYesterday() {
        let calendar = Calendar(identifier: .gregorian)
        let locale = Locale(identifier: "en_GB")
        let zone = TimeZone(identifier: "Europe/Paris")!
        var parisCalendar = calendar
        parisCalendar.timeZone = zone
        let now = parisCalendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12))!
        let title = { (date: Date) in HistoryDayLabel.title(date, now: now, calendar: parisCalendar, locale: locale, timeZone: zone) }
        #expect(title(now) == "Today")
        #expect(title(now.addingTimeInterval(-86_400)) == "Yesterday")
        #expect(title(parisCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1))!) == "Tue 1 December")
        #expect(title(parisCalendar.date(from: DateComponents(year: 2025, month: 12, day: 31))!) == "31 December 2025")
    }

    private func run(_ date: Date, _ transcript: String) -> RecordingRun {
        RecordingRun(id: UUID(), date: date, transcript: transcript, audioSeconds: 1,
                     latency: 0, averageDB: -20, peakDB: -6, input: "Test", savedURL: nil,
                     engine: "fake", model: "Test", prompt: "")
    }
}
