import Foundation

public enum CleanupEngine: String, Codable, CaseIterable, Sendable, Identifiable {
    case automatic, qwen, qwen17, qwen4, server, vocabulary
    /// On-device recognition, then Groq's fast cloud model with screen context.
    case groq
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .automatic: "Automatic"
        case .qwen: "Qwen 3 · 0.6B"
        case .qwen17: "Qwen 3 · 1.7B"
        case .qwen4: "Qwen 3 · 4B Instruct"
        case .server: "Nami server"
        case .vocabulary: "Vocabulary only"
        case .groq: "Hybrid · Groq"
        }
    }
    public static func title(for provider: String) -> String {
        // Recordings cleaned up before Apple Intelligence support was removed.
        if provider.hasPrefix("apple-") { return "Apple Intelligence" }
        if provider.hasPrefix("qwen3-1.7b") { return Self.qwen17.title }
        if provider.hasPrefix("qwen3-4b") { return Self.qwen4.title }
        if provider.hasPrefix("qwen") { return Self.qwen.title }
        if provider == "nami-server" { return Self.server.title }
        if provider == "vocabulary-v1" { return Self.vocabulary.title }
        if provider.hasPrefix("groq") { return Self.groq.title }
        return provider
    }
}
