import Foundation

public struct LabelWord: Equatable, Sendable {
    public let text: String
    public let body: String
    public let key: String
    public let utf16Start: Int
    public let utf16End: Int
    let leading: String
    let trailing: String
}

public enum LabelText {
    static let openers: Set<Character> = ["\"", "'", "“", "”", "‘", "’", "«", "»", "(", "[", "{", "¿", "¡", "„"]
    static let closers: Set<Character> = [".", ",", "!", "?", ";", ":", "…", "\"", "'", "“", "”", "‘", "’", "»", "«", ")", "]", "}"]
    static let dashes: Set<Character> = ["-", "–", "—"]

    public static func words(_ text: String) -> [LabelWord] {
        var result: [LabelWord] = []
        var offset = 0
        var start: Int?
        var token = ""
        func flush() {
            guard let begin = start else { return }
            if let word = make(token, start: begin, end: offset) { result.append(word) }
            start = nil
            token = ""
        }
        for character in text {
            if character.isWhitespace { flush() }
            else {
                if start == nil { start = offset }
                token.append(character)
            }
            offset += character.utf16.count
        }
        flush()
        return result
    }

    static func make(_ token: String, start: Int, end: Int) -> LabelWord? {
        var characters = Array(token)
        var leading = "", trailing = ""
        while let first = characters.first, openers.contains(first) || dashes.contains(first) {
            leading.append(first)
            characters.removeFirst()
        }
        while let last = characters.last, closers.contains(last) || dashes.contains(last) {
            trailing.insert(last, at: trailing.startIndex)
            characters.removeLast()
        }
        let body = String(characters)
        guard body.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        let normalized = body.replacingOccurrences(of: "’", with: "'")
        return LabelWord(text: token, body: normalized, key: normalized.lowercased(), utf16Start: start, utf16End: end,
                         leading: leading, trailing: trailing)
    }

    public static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

public enum WordAlignment {
    public enum Step: Equatable, Sendable {
        case equal(Int, Int), substitute(Int, Int), delete(Int), insert(Int)
    }

    static let cellLimit = 6_000_000

    public static func distance(_ a: [String], _ b: [String]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                current[j] = min(previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1), previous[j] + 1, current[j - 1] + 1)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    public static func align(_ a: [String], _ b: [String]) -> [Step]? {
        let m = a.count, n = b.count
        guard (m + 1) * (n + 1) <= cellLimit else { return nil }
        let width = n + 1
        var table = Array(repeating: 0, count: (m + 1) * width)
        for j in 0...n { table[j] = j }
        if m > 0 {
            for i in 1...m {
                table[i * width] = i
                guard n > 0 else { continue }
                for j in 1...n {
                    let diagonal = table[(i - 1) * width + j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                    table[i * width + j] = min(diagonal, table[(i - 1) * width + j] + 1, table[i * width + j - 1] + 1)
                }
            }
        }
        var steps: [Step] = []
        var i = m, j = n
        while i > 0 || j > 0 {
            let here = table[i * width + j]
            if i > 0, j > 0 {
                let same = a[i - 1] == b[j - 1]
                if here == table[(i - 1) * width + j - 1] + (same ? 0 : 1) {
                    steps.append(same ? .equal(i - 1, j - 1) : .substitute(i - 1, j - 1))
                    i -= 1; j -= 1
                    continue
                }
            }
            if i > 0, here == table[(i - 1) * width + j] + 1 {
                steps.append(.delete(i - 1))
                i -= 1
            } else {
                steps.append(.insert(j - 1))
                j -= 1
            }
        }
        return steps.reversed()
    }
}

public struct CorrectionRules: Equatable, Sendable {
    public var autoAcceptRatio = 0.25
    public var rewriteRatio = 0.6
    public init() {}
}

public enum CorrectionVerdict: Equatable, Sendable {
    case unchanged
    case accepted(label: String)
    case needsReview(suggestion: String)
    case rewrite
}

public enum TrainingLabel {
    public static func editDistance(inserted: String, corrected: String) -> (distance: Int, words: Int) {
        let a = LabelText.words(inserted).map(\.body), b = LabelText.words(corrected).map(\.body)
        return (WordAlignment.distance(a, b), a.count)
    }

    public static func evaluate(raw: String, inserted: String, corrected: String,
                                rules: CorrectionRules = CorrectionRules()) -> CorrectionVerdict {
        let (distance, count) = editDistance(inserted: inserted, corrected: corrected)
        guard distance > 0 else { return .unchanged }
        guard count > 0, !LabelText.words(corrected).isEmpty else { return .rewrite }
        let ratio = Double(distance) / Double(count)
        if distance >= 2 && ratio > rules.rewriteRatio { return .rewrite }
        let mapped = mapCorrection(raw: raw, inserted: inserted, corrected: corrected)
        if ratio <= rules.autoAcceptRatio, let mapped { return .accepted(label: mapped) }
        return .needsReview(suggestion: mapped ?? LabelText.collapsed(corrected))
    }

    public static func mapCorrection(raw: String, inserted: String, corrected: String) -> String? {
        let rawWords = LabelText.words(raw), insertedWords = LabelText.words(inserted), correctedWords = LabelText.words(corrected)
        guard let rawSteps = WordAlignment.align(rawWords.map(\.key), insertedWords.map(\.key)) else { return nil }
        let rawDistance = rawSteps.reduce(0) { total, step in
            if case .equal = step { return total } else { return total + 1 }
        }
        guard rawDistance <= max(3, max(rawWords.count, insertedWords.count) / 2) else { return nil }
        var rawFor = Array<Int?>(repeating: nil, count: insertedWords.count)
        for step in rawSteps {
            switch step {
            case .equal(let r, let i), .substitute(let r, let i): rawFor[i] = r
            default: break
            }
        }
        guard let edits = WordAlignment.align(insertedWords.map(\.body), correctedWords.map(\.body)) else { return nil }
        let hunks = Hunk.group(edits)
        guard !hunks.isEmpty else { return LabelText.collapsed(raw) }
        var replacements: [Int: (end: Int, words: [String])] = [:]
        var insertions: [Int: [String]] = [:]
        for hunk in hunks {
            let words = hunk.added.map { correctedWords[$0].body }
            let aligned = hunk.removed.compactMap { rawFor[$0] }
            if let low = aligned.min(), let high = aligned.max() {
                guard replacements[low] == nil else { return nil }
                replacements[low] = (high, words)
            } else if !words.isEmpty {
                let position = insertionPoint(for: hunk, rawFor: rawFor, rawCount: rawWords.count)
                insertions[position, default: []] += words
            }
        }
        var output: [String] = []
        var index = 0
        while index <= rawWords.count {
            if let inserted = insertions[index] { output += inserted }
            guard index < rawWords.count else { break }
            if let replacement = replacements[index] {
                guard replacement.end >= index else { return nil }
                if replacements.keys.contains(where: { $0 > index && $0 <= replacement.end }) { return nil }
                if insertions.keys.contains(where: { $0 > index && $0 <= replacement.end }) { return nil }
                var words = replacement.words
                if !words.isEmpty {
                    words[0] = rawWords[index].leading + words[0]
                    words[words.count - 1] += rawWords[replacement.end].trailing
                }
                output += words
                index = replacement.end + 1
            } else {
                output.append(rawWords[index].text)
                index += 1
            }
        }
        let label = output.joined(separator: " ")
        return label.isEmpty ? nil : label
    }

    static func insertionPoint(for hunk: Hunk, rawFor: [Int?], rawCount: Int) -> Int {
        var previous = hunk.start - 1
        while previous >= 0 {
            if let raw = rawFor[previous] { return raw + 1 }
            previous -= 1
        }
        var next = (hunk.removed.last ?? hunk.start - 1) + 1
        while next < rawFor.count {
            if let raw = rawFor[next] { return raw }
            next += 1
        }
        return hunk.start == 0 ? 0 : rawCount
    }

    struct Hunk {
        var start: Int
        var removed: [Int] = []
        var added: [Int] = []

        static func group(_ steps: [WordAlignment.Step]) -> [Hunk] {
            var hunks: [Hunk] = []
            var current: Hunk?
            var position = 0
            for step in steps {
                switch step {
                case .equal:
                    if let hunk = current { hunks.append(hunk); current = nil }
                    position += 1
                case .substitute(let a, let b):
                    if current == nil { current = Hunk(start: position) }
                    current?.removed.append(a); current?.added.append(b)
                    position += 1
                case .delete(let a):
                    if current == nil { current = Hunk(start: position) }
                    current?.removed.append(a)
                    position += 1
                case .insert(let b):
                    if current == nil { current = Hunk(start: position) }
                    current?.added.append(b)
                }
            }
            if let current { hunks.append(current) }
            return hunks
        }
    }
}
