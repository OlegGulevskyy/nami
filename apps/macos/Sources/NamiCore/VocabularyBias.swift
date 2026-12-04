import Foundation

/// A term speech recognition should favor, with spoken forms that should become it.
public struct VocabularyBiasTerm: Sendable, Hashable, Codable {
    public var text: String
    public var aliases: [String]

    public init(text: String, aliases: [String] = []) {
        self.text = text
        self.aliases = aliases
    }
}

public enum VocabularyBias {
    /// Terms in the Settings → Vocabulary format: separated by commas or new lines.
    public static func parse(_ vocabulary: String) -> [String] {
        var seen = Set<String>()
        return vocabulary.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// The user's vocabulary first, then saved corrections (the correction is the term and
    /// what was heard its alias), then distinctive words on screen, up to `limit` terms.
    public static func terms(vocabulary: String, corrections: [VocabularyCorrection] = [], language: String = "en",
                             screenTerms: [String] = [], limit: Int = 80) -> [VocabularyBiasTerm] {
        var result: [VocabularyBiasTerm] = []
        var index: [String: Int] = [:]
        func add(_ text: String, alias: String? = nil) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            let key = text.lowercased()
            let alias = alias?.trimmingCharacters(in: .whitespacesAndNewlines)
            let usableAlias = alias.flatMap { $0.isEmpty || $0.lowercased() == key ? nil : $0 }
            if let position = index[key] {
                if let usableAlias,
                   !result[position].aliases.contains(where: { $0.caseInsensitiveCompare(usableAlias) == .orderedSame }) {
                    result[position].aliases.append(usableAlias)
                }
                return
            }
            guard result.count < limit else { return }
            index[key] = result.count
            result.append(VocabularyBiasTerm(text: text, aliases: usableAlias.map { [$0] } ?? []))
        }
        parse(vocabulary).forEach { add($0) }
        for correction in corrections where correction.language == language || language == "auto" {
            add(correction.replacement, alias: correction.heard)
        }
        screenTerms.forEach { add($0) }
        return result
    }
}
