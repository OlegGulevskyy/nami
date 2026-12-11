import Foundation

public enum SelfCorrection {
    static let fillers: Set<String> = [
        "um", "umm", "uh", "uhh", "uhm", "erm", "er", "ah", "eh", "hmm", "hm", "mm", "mhm",
        "euh", "heu", "bah", "ben", "hein",
        "э", "ээ", "эээ", "эм", "мм", "ммм", "хм", "ну",
    ]

    static let phrases: [[String]] = [
        "scratch that", "strike that", "cancel that", "delete that", "i mean", "i meant", "no wait", "wait no",
        "actually no", "no actually", "no sorry", "sorry no", "or rather", "let me rephrase", "start over",
        "make that", "never mind", "nevermind", "my bad",
        "то есть", "в смысле", "я имею в виду", "вернее", "точнее", "или нет", "хотя нет", "а нет", "ой нет",
        "не так", "нет стоп", "нет подожди", "нет погоди",
        "je veux dire", "je voulais dire", "ou plutôt", "c'est-à-dire", "enfin non", "non enfin", "non attends",
        "attends non", "non pardon", "pardon non", "je me suis trompé", "je me suis trompée", "je recommence",
    ].map { $0.split(separator: " ").map { key(String($0)) } }

    static let interjections: Set<String> = [
        "no", "nope", "sorry", "wait", "actually", "oops", "rather", "correction",
        "нет", "извини", "извините", "прости", "простите", "стоп", "погоди", "подожди", "ой", "отмена",
        "non", "pardon", "désolé", "désolée", "enfin", "attends", "attendez", "plutôt", "oups",
    ]

    struct Word {
        let key: String
        let pausedAfter: Bool
        let sentence: Int
        let startsSentence: Bool
        var filler: Bool { SelfCorrection.fillers.contains(key) }
    }

    static func key(_ token: String) -> String {
        String(String.UnicodeScalarView(token.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    static func words(_ text: String) -> [Word] {
        let spaced = text.replacingOccurrences(of: "—", with: "— ").replacingOccurrences(of: "–", with: "– ")
        let tokens = spaced.split(whereSeparator: \.isWhitespace).map(String.init)
        let pause = CharacterSet(charactersIn: ",.;:!?…—–-")
        let closers = CharacterSet(charactersIn: "\"'”’»)]")
        let terminals = CharacterSet(charactersIn: ".!?…")
        var words: [Word] = []
        var sentence = 0, startsSentence = true
        for (index, token) in tokens.enumerated() {
            let trimmed = token.unicodeScalars.reversed().drop { closers.contains($0) }
            let last = trimmed.first
            let key = key(token)
            if key.isEmpty {
                if let previous = words.popLast() {
                    words.append(Word(key: previous.key, pausedAfter: true, sentence: previous.sentence, startsSentence: previous.startsSentence))
                }
            } else {
                words.append(Word(key: key, pausedAfter: last.map(pause.contains) ?? false, sentence: sentence, startsSentence: startsSentence))
                startsSentence = false
            }
            guard let last, terminals.contains(last) else { continue }
            let next = tokens.dropFirst(index + 1).first?.first
            if next.map({ $0.isUppercase || !$0.isLetter }) ?? true, !words.isEmpty, !startsSentence {
                sentence += 1
                startsSentence = true
            }
        }
        return words
    }

    static func cueSpans(_ words: [Word]) -> [Range<Int>] {
        var cue = [Bool](repeating: false, count: words.count)
        for start in words.indices {
            for phrase in phrases where start + phrase.count <= words.count
                && words[start..<(start + phrase.count)].map(\.key).elementsEqual(phrase) {
                for index in start..<(start + phrase.count) { cue[index] = true }
            }
        }
        func neighbor(_ index: Int, _ step: Int) -> Int? {
            var next = index + step
            while words.indices.contains(next), words[next].filler { next += step }
            return words.indices.contains(next) ? next : nil
        }
        for index in words.indices where !cue[index] && interjections.contains(words[index].key) {
            let paired = [neighbor(index, -1), neighbor(index, 1)].compactMap { $0 }.contains {
                cue[$0] || interjections.contains(words[$0].key)
            }
            if words[index].pausedAfter || paired { cue[index] = true }
        }
        var spans: [Range<Int>] = []
        var index = 0
        while index < words.count {
            guard cue[index] else { index += 1; continue }
            var end = index + 1
            while let next = neighbor(end - 1, 1), cue[next] { end = next + 1 }
            spans.append(index..<end)
            index = end
        }
        return spans
    }

    /// Whether a much shorter cleanup only removed repetition or applied a spoken self-correction,
    /// keeping its words from the original rather than inventing an answer.
    public static func explainsShortening(_ output: String, original: String) -> Bool {
        let source = words(original)
        let kept = words(output).map(\.key)
        let keptSet = Set(kept)
        let sourceSet = Set(source.map(\.key))
        guard kept.count >= 2, kept.filter({ !sourceSet.contains($0) }).count * 5 <= kept.count else { return false }
        let spans = cueSpans(source)
        let cueIndices = Set(spans.flatMap { $0 })
        func content(_ range: Range<Int>) -> Set<String> {
            Set(range.filter { !cueIndices.contains($0) && !source[$0].filler }.map { source[$0].key })
        }
        if content(source.indices).isSubset(of: keptSet) { return true }
        for span in spans.reversed() {
            let repair = content(span.upperBound..<source.count)
            guard !repair.isEmpty, repair.subtracting(keptSet).count <= (repair.count >= 5 ? 1 : 0) else { continue }
            let cue = source[span.lowerBound]
            let scope = cue.startsSentence ? cue.sentence - 1 : cue.sentence
            var remaining = kept.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
            let earlier = source.prefix { $0.sentence < scope }.filter { !$0.filler }
            var missing = 0
            for word in earlier {
                if let count = remaining[word.key], count > 0 { remaining[word.key] = count - 1 } else { missing += 1 }
            }
            if missing * 10 <= earlier.count { return true }
        }
        return false
    }

    static func spokenWordCount(_ text: String) -> Int {
        words(text).filter { !$0.filler }.count
    }
}
