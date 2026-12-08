import Foundation

public struct LocatedSpan: Equatable, Sendable {
    public let text: String
    public let utf16Start: Int
    public let utf16End: Int
    public let distance: Int
}

public enum SpanLocator {
    public static let windowRadius = 6_000
    public static let fieldLimit = 200_000

    public static func locate(_ inserted: String, in field: String, near hint: Int? = nil,
                              maximumRatio: Double = 0.6) -> LocatedSpan? {
        let needle = LabelText.words(inserted)
        guard !needle.isEmpty else { return nil }
        let utf16 = field.utf16
        guard utf16.count <= fieldLimit else { return nil }
        let insertedLength = inserted.utf16.count
        var lower = 0, upper = utf16.count
        if let hint, utf16.count > 2 * windowRadius + insertedLength {
            lower = max(0, min(utf16.count, hint) - windowRadius)
            upper = min(utf16.count, max(0, hint) + insertedLength + windowRadius)
        }
        let all = LabelText.words(field)
        let haystack = all.filter { $0.utf16Start >= lower && $0.utf16End <= upper }
        guard !haystack.isEmpty else { return nil }
        let m = needle.count, n = haystack.count
        guard m * n <= WordAlignment.cellLimit else { return nil }
        var previousCost = Array(repeating: 0, count: n + 1)
        var previousStart = Array(0...n)
        var cost = Array(repeating: 0, count: n + 1)
        var start = Array(repeating: 0, count: n + 1)
        for i in 1...m {
            cost[0] = i
            start[0] = 0
            for j in 1...n {
                let diagonal = previousCost[j - 1] + (needle[i - 1].key == haystack[j - 1].key ? 0 : 1)
                let up = previousCost[j] + 1
                let left = cost[j - 1] + 1
                if diagonal <= up && diagonal <= left {
                    cost[j] = diagonal; start[j] = previousStart[j - 1]
                } else if up <= left {
                    cost[j] = up; start[j] = previousStart[j]
                } else {
                    cost[j] = left; start[j] = start[j - 1]
                }
            }
            swap(&previousCost, &cost)
            swap(&previousStart, &start)
        }
        var best: (end: Int, cost: Int, gap: Int, start: Int)?
        for j in 1...n where previousStart[j] < j {
            let wordStart = haystack[previousStart[j]].utf16Start
            let gap = hint.map { abs(wordStart - $0) } ?? (n - previousStart[j])
            let cost = previousCost[j]
            if let current = best {
                guard cost < current.cost || (cost == current.cost && (gap < current.gap
                    || (gap == current.gap && previousStart[j] == current.start))) else { continue }
            }
            best = (j, cost, gap, previousStart[j])
        }
        guard let best, Double(best.cost) <= maximumRatio * Double(m) else { return nil }
        let first = haystack[previousStart[best.end]], last = haystack[best.end - 1]
        guard let range = Range(NSRange(location: first.utf16Start, length: last.utf16End - first.utf16Start), in: field) else {
            return nil
        }
        return LocatedSpan(text: String(field[range]), utf16Start: first.utf16Start, utf16End: last.utf16End, distance: best.cost)
    }
}

public struct FieldReading: Equatable, Sendable {
    public var value: String?
    public var focused: Bool
    public var alive: Bool
    public var cursor: Int?

    public init(value: String?, focused: Bool = true, alive: Bool = true, cursor: Int? = nil) {
        self.value = value
        self.focused = focused
        self.alive = alive
        self.cursor = cursor
    }
}

public enum ObservationOutcome: Equatable, Sendable {
    case notObserved
    case unreadable
    case lost
    case edited(String)
}

public struct CorrectionWatch: Sendable {
    public let inserted: String
    public let graceReadings: Int
    public private(set) var latest: String?
    private var hint: Int?
    private var misses = 0

    public init(inserted: String, graceReadings: Int = 4) {
        self.inserted = inserted
        self.graceReadings = graceReadings
    }

    public mutating func observe(_ reading: FieldReading) -> ObservationOutcome? {
        guard reading.alive, let value = reading.value else { return latest.map(ObservationOutcome.edited) ?? .unreadable }
        if hint == nil, let cursor = reading.cursor { hint = max(0, cursor - inserted.utf16.count) }
        if let span = SpanLocator.locate(inserted, in: value, near: hint) {
            latest = span.text
            hint = span.utf16Start
            return reading.focused ? nil : .edited(span.text)
        }
        let empty = value.allSatisfy(\.isWhitespace)
        guard let latest else {
            misses += 1
            if !reading.focused || misses >= graceReadings { return .unreadable }
            return nil
        }
        if empty { return .edited(latest) }
        return reading.focused ? nil : .lost
    }

    public func timedOut(_ reading: FieldReading?) -> ObservationOutcome {
        guard let latest else { return .unreadable }
        guard let reading, reading.alive, let value = reading.value else { return .edited(latest) }
        if let span = SpanLocator.locate(inserted, in: value, near: hint) { return .edited(span.text) }
        return value.allSatisfy(\.isWhitespace) ? .edited(latest) : .lost
    }
}
