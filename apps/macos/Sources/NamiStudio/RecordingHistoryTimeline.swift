import SwiftUI

/// The history under the main screen's stage: a spacer the stage covers, then transcripts grouped
/// by day, newest first. Only a growing prefix of `runs` is laid out so long histories scroll smoothly.
///
/// Nothing in a row follows the scroll position. Rows are measured in the content's own coordinates,
/// and one observer follows the content offset for the stage and the hovered row. Frames observed in
/// the scroll view's coordinates, or a hover tracker per row, made SwiftUI update every row on every
/// scrolled frame.
struct RecordingHistoryTimeline<Header: View, Row: View>: View {
    static var pageSize: Int { 20 }

    let runs: [RecordingRun]
    let size: CGSize
    let stage: StageModel
    @ViewBuilder var header: Header
    @ViewBuilder var row: (RecordingRun) -> Row

    @Environment(\.calendar) private var calendar
    @State private var visibleCount = pageSize
    @State private var hoveredRunID: RecordingRun.ID?
    @State private var layout = HistoryLayout()
    @Namespace private var scrollSpace
    @Namespace private var contentSpace

    /// Groups consecutive runs by day, preserving the newest-first order.
    static func grouped(_ runs: ArraySlice<RecordingRun>, calendar: Calendar) -> [(date: Date, runs: [RecordingRun])] {
        var groups: [(date: Date, runs: [RecordingRun])] = []
        for run in runs {
            let day = calendar.startOfDay(for: run.date)
            if groups.last?.date == day { groups[groups.count - 1].runs.append(run) }
            else { groups.append((date: day, runs: [run])) }
        }
        return groups
    }

    var body: some View {
        let groups = Self.grouped(runs.prefix(visibleCount), calendar: calendar)
        let range = max(0, Double(size.height) - StageLayout.peek - StageLayout.compact)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).id(StageTarget.start)
                    Color.clear.frame(height: range)
                    Color.clear.frame(height: 0).id(StageTarget.history)
                    Color.clear.frame(height: StageLayout.compact)
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(groups, id: \.date) { group in
                                HistoryDayLabel(date: group.date)
                                ForEach(group.runs) { run in
                                    row(run)
                                        .environment(\.historyRowHovered, hoveredRunID == run.id)
                                        // Runs when the row is laid out, not when it scrolls. A row the lazy
                                        // stack brings back reports only a changed frame, so frames are kept.
                                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(contentSpace)) } action: { frame in
                                            layout.rows[run.id] = frame
                                            follow()
                                        }
                                        .onAppear { layout.shown.insert(run.id); follow() }
                                        .onDisappear { layout.shown.remove(run.id) }
                                }
                            }
                            if visibleCount < runs.count {
                                // A new identity per page so the sentinel fires again when
                                // the loaded rows still don't fill the viewport.
                                Color.clear.frame(height: 1)
                                    .id(visibleCount)
                                    .onAppear { visibleCount = min(visibleCount + Self.pageSize, runs.count) }
                            }
                        }
                    }
                    .frame(maxWidth: 704, alignment: .leading)
                    .padding(.horizontal, 72).padding(.bottom, 80)
                    .frame(maxWidth: .infinity, minHeight: max(0, Double(size.height) - StageLayout.compact), alignment: .top)
                }
                .background(ScrollViewFinder { stage.historyScroll = $0 })
                .coordinateSpace(name: contentSpace)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(scrollSpace)).minY } action: { top in
                    layout.contentTop = top
                    stage.offset = -Double(top)
                    follow()
                }
            }
            .coordinateSpace(name: scrollSpace)
            .scrollIndicators(.automatic)
            // On the scroll view, which stays put, rather than on rows that move under the pointer.
            .onContinuousHover { phase in
                if case .active(let location) = phase { layout.pointer = location } else { layout.pointer = nil }
                follow()
            }
            .onChange(of: stage.requests) {
                guard let target = stage.target else { return }
                withAnimation(.easeInOut(duration: 0.45)) { proxy.scrollTo(target, anchor: .top) }
            }
        }
    }

    /// Reads only the laid-out rows, so it is cheap enough for every scrolled frame.
    private func follow() {
        let hovered = layout.hoveredRow
        if hovered != hoveredRunID { hoveredRunID = hovered }
    }
}

/// Where the laid-out rows sit in the scrolled content, and where the content and
/// pointer are in the scroll view. Not observable: updating it redraws nothing.
@MainActor final class HistoryLayout {
    var rows: [RecordingRun.ID: CGRect] = [:]
    /// Rows the lazy stack currently lays out; only their frames are current.
    var shown: Set<RecordingRun.ID> = []
    /// The content's top edge in the scroll view; negative once scrolled down.
    var contentTop: CGFloat = 0
    /// In the scroll view's coordinates; nil while the pointer is elsewhere.
    var pointer: CGPoint?

    var hoveredRow: RecordingRun.ID? {
        guard let pointer else { return nil }
        let y = pointer.y - contentTop
        return shown.first { rows[$0].map { $0.minY <= y && y < $0.maxY } ?? false }
    }
}

extension EnvironmentValues {
    /// Whether the pointer is over this history row; the timeline tracks it for every row at once.
    @Entry var historyRowHovered = false
}

struct HistoryDayLabel: View {
    let date: Date
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone

    static func title(_ date: Date, now: Date = .now, calendar: Calendar, locale: Locale, timeZone: TimeZone) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return date.formatted(sameYear ? format.weekday(.abbreviated).day().month(.wide) : format.day().month(.wide).year())
    }

    var body: some View {
        Text(Self.title(date, calendar: calendar, locale: locale, timeZone: timeZone).uppercased(with: locale))
            .font(.geistMono(11, .semibold)).tracking(1.32)
            .foregroundStyle(StageStyle.dim)
            .padding(.top, 26).padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}
