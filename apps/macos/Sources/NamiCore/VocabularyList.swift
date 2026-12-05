import Foundation

public enum VocabularyList {
    /// Terms in the Settings → Vocabulary format: separated by commas or new lines.
    public static func parse(_ vocabulary: String) -> [String] {
        var seen = Set<String>()
        return vocabulary.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}
