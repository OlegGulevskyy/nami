import Foundation

/// What the user was looking at when a recording started, read through Accessibility.
/// It helps recognition and cleanup spell names and terms correctly; it is never pasted
/// or saved in history, and the prompt log keeps it without the text read from the app.
/// Password fields and password managers are never read.
public struct ScreenContext: Codable, Sendable, Equatable {
    public enum Category: String, Codable, Sendable, CaseIterable {
        case code, chat, email, browser, docs, other

        public var title: String {
            switch self {
            case .code: "code editor"
            case .chat: "chat"
            case .email: "email"
            case .browser: "web browser"
            case .docs: "document"
            case .other: "app"
            }
        }
    }

    /// Characters kept from the focused field around the insertion point.
    public static let nearbyTextLimit = 700
    public static let selectedTextLimit = 400
    public static let titleLimit = 200
    public static let termLimit = 40

    public var appName: String
    public var bundleID: String
    public var category: Category
    public var windowTitle: String
    /// Host of the page shown in a browser, when the browser exposes it.
    public var host: String
    /// Text around the insertion point in the focused field.
    public var nearbyText: String
    public var selectedText: String
    /// High-signal names and identifiers found on screen, nearest the cursor first.
    public var terms: [String]
    /// The terms distinctive enough to bias speech recognition. Ordinary dictionary words
    /// ("Slack", "Note") are left to cleanup, so recognition never rewrites common speech.
    public var recognitionTerms: [String]

    /// Terms are extracted from the title and text when not given.
    public init(appName: String = "", bundleID: String = "", category: Category? = nil, windowTitle: String = "",
                host: String = "", nearbyText: String = "", selectedText: String = "", terms: [String]? = nil) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = String(windowTitle.prefix(Self.titleLimit))
        self.host = host
        self.nearbyText = nearbyText
        self.selectedText = selectedText
        self.category = category ?? Self.classify(bundleID: bundleID, host: host)
        let terms = terms ?? ScreenTermExtractor.terms(in: [selectedText, nearbyText, windowTitle], limit: Self.termLimit)
        self.terms = terms
        recognitionTerms = Self.distinctive(terms)
    }

    public var isEmpty: Bool {
        appName.isEmpty && windowTitle.isEmpty && host.isEmpty && nearbyText.isEmpty && selectedText.isEmpty && terms.isEmpty
    }

    /// For the saved prompt log: text read from other apps is replaced by its length.
    public var redactingText: ScreenContext {
        var copy = self
        if !nearbyText.isEmpty { copy.nearbyText = "[\(nearbyText.count) characters, not saved]" }
        if !selectedText.isEmpty { copy.selectedText = "[\(selectedText.count) characters, not saved]" }
        return copy
    }

    public static func distinctive(_ terms: [String], isCommonWord: (String) -> Bool = CommonWords.contains) -> [String] {
        terms.filter { term in
            guard term.count >= 3 else { return false }
            let letters = term.filter(\.isLetter)
            // Identifiers with digits, underscores, dots or inner capitals are never ordinary words.
            if term.contains(where: { $0.isNumber || $0 == "_" || $0 == "." || $0 == "-" }) { return true }
            if letters.dropFirst().contains(where: \.isUppercase) && letters != letters.uppercased() { return true }
            return !isCommonWord(term.lowercased())
        }
    }

    /// A reference section for the cleanup prompt. Screen text is quoted data, never instructions.
    public func promptSection() -> String {
        var lines: [String] = []
        if !appName.isEmpty { lines.append("- App: \(appName) (\(category.title))") }
        if !windowTitle.isEmpty { lines.append("- Window title: \(Self.quoted(windowTitle))") }
        if !host.isEmpty { lines.append("- Website: \(host)") }
        if !nearbyText.isEmpty { lines.append("- Text near the cursor: \(Self.quoted(nearbyText))") }
        if !selectedText.isEmpty { lines.append("- Selected text: \(Self.quoted(selectedText))") }
        if !terms.isEmpty { lines.append("- Names and terms on screen: \(terms.joined(separator: ", "))") }
        guard !lines.isEmpty else { return "" }
        return "Screen context when the user started speaking (reference only, may be incomplete):\n" + lines.joined(separator: "\n")
    }

    private static func quoted(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data(), as: UTF8.self)
    }

    // MARK: - Categories

    private static let codeApps: Set<String> = [
        "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed",
        "dev.zed.Zed-Preview", "com.apple.dt.Xcode", "com.sublimetext.4", "com.sublimetext.3", "com.panic.Nova",
        "com.googlecode.iterm2", "com.apple.Terminal", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "com.github.GitHubClient", "com.exafunction.windsurf", "com.t3tools.t3code", "co.zeit.hyper",
        "com.barebones.bbedit", "net.kovidgoyal.kitty", "org.alacritty", "com.vscodium",
    ]
    private static let chatApps: Set<String> = [
        "com.tinyspeck.slackmacgap", "com.hnc.Discord", "ru.keepcoder.Telegram", "net.whatsapp.WhatsApp",
        "com.apple.MobileSMS", "com.microsoft.teams2", "com.microsoft.teams", "us.zoom.xos",
        "org.whispersystems.signal-desktop", "com.facebook.archon", "com.anthropic.claudefordesktop",
        "com.openai.chat", "com.apple.FaceTime", "com.readdle.Spark-Teams",
    ]
    private static let emailApps: Set<String> = [
        "com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac", "com.superhuman.electron",
        "com.mimestream.Mimestream", "it.bloop.airmail2", "com.freron.MailMate", "com.postbox-inc.postbox",
    ]
    private static let browserApps: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.canary",
        "company.thebrowser.Browser", "company.thebrowser.dia", "org.mozilla.firefox", "com.brave.Browser",
        "com.microsoft.edgemac", "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "app.zen-browser.zen",
        "com.kagi.kagimacOS", "org.chromium.Chromium",
    ]
    private static let docsApps: Set<String> = [
        "com.apple.iWork.Pages", "com.apple.iWork.Numbers", "com.apple.iWork.Keynote", "com.microsoft.Word",
        "com.microsoft.Excel", "com.microsoft.Powerpoint", "notion.id", "md.obsidian", "com.apple.Notes",
        "com.apple.TextEdit", "com.ulyssesapp.mac", "net.shinyfrog.bear", "com.linear", "com.figma.Desktop",
        "com.literatureandlatte.scrivener3", "com.craft.craft", "com.lukilabs.lukiapp",
    ]

    public static func classify(bundleID: String, host: String = "") -> Category {
        if codeApps.contains(bundleID) || bundleID.hasPrefix("com.jetbrains.") { return .code }
        if chatApps.contains(bundleID) { return .chat }
        if emailApps.contains(bundleID) { return .email }
        if docsApps.contains(bundleID) { return .docs }
        guard browserApps.contains(bundleID) else { return .other }
        // A browser showing a web app is used like that app.
        let host = host.lowercased()
        func on(_ domains: [String]) -> Bool { domains.contains { host == $0 || host.hasSuffix("." + $0) } }
        if on(["mail.google.com", "outlook.live.com", "outlook.office.com", "outlook.office365.com", "mail.proton.me", "app.fastmail.com"]) { return .email }
        if on(["slack.com", "discord.com", "web.whatsapp.com", "web.telegram.org", "teams.microsoft.com", "chatgpt.com", "claude.ai", "messenger.com"]) { return .chat }
        if on(["github.com", "gitlab.com", "bitbucket.org", "stackoverflow.com", "vercel.com", "codesandbox.io", "replit.com"]) { return .code }
        if on(["docs.google.com", "notion.so", "notion.site", "atlassian.net", "linear.app", "coda.io", "quip.com", "dropbox.com", "figma.com"]) { return .docs }
        return .browser
    }
}

/// What must never be read, decided before any Accessibility request is made.
public enum ScreenContextPrivacy {
    public static let passwordManagerBundleIDs: Set<String> = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.agilebits.onepassword-osx",
        "com.agilebits.onepassword4", "com.apple.keychainaccess", "com.apple.Passwords",
        "com.bitwarden.desktop", "com.lastpass.LastPass", "com.lastpass.lastpassmacdesktop",
        "com.dashlane.Dashlane", "com.dashlane.dashlanephonefinal", "org.keepassxc.keepassxc",
        "com.keepassxc.keepassxc", "in.sinew.Enpass-Desktop", "com.sinew.Enpass-Desktop",
        "com.nordpass.macos.NordPass", "me.proton.pass.electron", "com.callpod.keepermac.lite",
        "com.keepersecurity.keepermac", "com.siber.roboform", "com.markmcguill.strongbox.mac",
        "com.maxchan.secrets-macos", "org.gpgtools.gpgkeychain",
    ]
    private static let passwordManagerNames = [
        "1password", "bitwarden", "lastpass", "dashlane", "keepass", "enpass", "nordpass",
        "proton pass", "roboform", "keeper password", "keychain access", "strongbox",
    ]
    private static let passwordManagerHosts = [
        "1password.com", "1password.eu", "1password.ca", "bitwarden.com", "bitwarden.eu", "lastpass.com",
        "dashlane.com", "keepersecurity.com", "keepersecurity.eu", "nordpass.com", "pass.proton.me", "roboform.com",
        "passwords.google.com",
    ]

    public static func isPasswordManager(bundleID: String, appName: String) -> Bool {
        if passwordManagerBundleIDs.contains(bundleID) { return true }
        let name = appName.lowercased()
        return name == "passwords" || passwordManagerNames.contains { name.contains($0) }
    }

    public static func isPasswordManager(host: String) -> Bool {
        let host = host.lowercased()
        return passwordManagerHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Secure text fields hold passwords; their value and selection are never requested.
    public static func isSecureField(role: String?, subrole: String?) -> Bool {
        role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }
}

/// One Accessibility element as the harvester sees it. The app wraps `AXUIElement`;
/// tests pass fakes that record which attributes were requested.
public protocol ScreenContextElement {
    func string(_ attribute: String) -> String?
    func element(_ attribute: String) -> Self?
    func url(_ attribute: String) -> URL?
    func integer(_ attribute: String) -> Int?
    /// `AXSelectedTextRange`, in UTF-16 units.
    func range(_ attribute: String) -> NSRange?
    /// `AXStringForRange`, which reads part of a long document without copying it all.
    func string(for range: NSRange) -> String?
}

/// Reads a lightweight, capped snapshot of the frontmost app. Pure apart from the
/// element it is given, so the privacy rules can be tested without Accessibility.
public enum ScreenContextHarvester {
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    /// Longer fields are read around the cursor only, never copied whole.
    static let wholeValueLimit = 20_000

    /// `application` is only called once the app is known not to be a password manager.
    public static func harvest<Element: ScreenContextElement>(appName: String, bundleID: String,
                                                              application: () -> Element?) -> ScreenContext? {
        guard !ScreenContextPrivacy.isPasswordManager(bundleID: bundleID, appName: appName) else { return nil }
        guard let app = application() else { return ScreenContext(appName: appName, bundleID: bundleID) }
        let window = app.element("AXFocusedWindow")
        let title = window?.string("AXTitle") ?? ""
        let focused = app.element("AXFocusedUIElement")
        let role = focused?.string("AXRole"), subrole = focused?.string("AXSubrole")
        let secure = ScreenContextPrivacy.isSecureField(role: role, subrole: subrole)
        let host = (window.flatMap { documentURL($0) } ?? (secure ? nil : focused.flatMap { webAreaURL(from: $0) }))?
            .host()?.lowercased() ?? ""
        if ScreenContextPrivacy.isPasswordManager(host: host) {
            // A web vault: keep only which app was in front.
            return ScreenContext(appName: appName, bundleID: bundleID, category: .browser, terms: [])
        }
        var nearby = "", selected = ""
        if let focused, !secure {
            selected = focused.string("AXSelectedText").map { clip($0, limit: ScreenContext.selectedTextLimit) } ?? ""
            nearby = nearbyText(focused, role: role)
        }
        return ScreenContext(appName: appName, bundleID: bundleID, windowTitle: clean(title), host: host,
                             nearbyText: nearby, selectedText: selected)
    }

    private static func nearbyText<Element: ScreenContextElement>(_ field: Element, role: String?) -> String {
        let selection = field.range("AXSelectedTextRange")
        // Buttons and lists also have values; only editable text is read.
        guard role.map(textRoles.contains) == true || selection != nil else { return "" }
        let limit = ScreenContext.nearbyTextLimit
        if let count = field.integer("AXNumberOfCharacters"), count > limit {
            let location = min(max(0, selection?.location ?? count), count)
            let start = max(0, min(location - limit * 7 / 10, count - limit))
            if let part = field.string(for: NSRange(location: start, length: min(limit, count - start))) {
                return excerpt(part, around: location - start, limit: limit, clippedStart: start > 0,
                               clippedEnd: start + limit < count)
            }
            guard count <= wholeValueLimit else { return "" }
        }
        guard let value = field.string("AXValue"), value.utf16.count <= wholeValueLimit else { return "" }
        return excerpt(value, around: selection?.location, limit: limit)
    }

    private static func documentURL<Element: ScreenContextElement>(_ window: Element) -> URL? {
        guard let url = window.url("AXDocument"), url.scheme == "http" || url.scheme == "https" else { return nil }
        return url
    }

    /// Browsers expose the page address on the web area that contains the focused element.
    private static func webAreaURL<Element: ScreenContextElement>(from focused: Element) -> URL? {
        var current: Element? = focused
        for _ in 0..<12 {
            guard let element = current else { return nil }
            if element.string("AXRole") == "AXWebArea" {
                guard let url = element.url("AXURL"), url.scheme == "http" || url.scheme == "https" else { return nil }
                return url
            }
            current = element.element("AXParent")
        }
        return nil
    }

    /// Up to `limit` characters around `location` (UTF-16), cut at word boundaries.
    /// `clippedStart`/`clippedEnd` say the text is itself part of a longer field.
    public static func excerpt(_ text: String, around location: Int?, limit: Int,
                               clippedStart: Bool = false, clippedEnd: Bool = false) -> String {
        let string = text as NSString
        var start = 0, end = string.length
        if string.length > limit {
            let cursor = min(max(0, location ?? string.length), string.length)
            start = max(0, min(cursor - limit * 7 / 10, string.length - limit))
            end = min(string.length, start + limit)
            // Never split a composed character such as an emoji.
            start = string.rangeOfComposedCharacterSequence(at: start).location
            if end < string.length { end = string.rangeOfComposedCharacterSequence(at: end).location }
        }
        var part = string.substring(with: NSRange(location: start, length: end - start))
        let leading = start > 0 || clippedStart, trailing = end < string.length || clippedEnd
        // Drop the partial words at a cut.
        if leading, let space = part.firstIndex(where: \.isWhitespace) { part = String(part[space...]) }
        if trailing, let space = part.lastIndex(where: \.isWhitespace) { part = String(part[..<space]) }
        return wrap(clean(part), leading, trailing)
    }

    private static func wrap(_ text: String, _ leading: Bool, _ trailing: Bool) -> String {
        guard !text.isEmpty else { return "" }
        return (leading ? "…" : "") + text + (trailing ? "…" : "")
    }

    private static func clip(_ text: String, limit: Int) -> String {
        let text = clean(text)
        guard text.count > limit else { return text }
        let part = String(text.prefix(limit))
        return (part.lastIndex(where: \.isWhitespace).map { String(part[..<$0]) } ?? part) + "…"
    }

    /// Collapses whitespace runs so line breaks and indentation don't waste prompt space.
    static func clean(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// Finds names and identifiers worth spelling exactly: proper nouns, camelCase and
/// PascalCase symbols, snake_case, acronyms, file names and ticket keys.
public enum ScreenTermExtractor {
    private static let token = try! NSRegularExpression(pattern: #"[\p{L}\p{N}][\p{L}\p{N}_.\-+#]*[\p{L}\p{N}+#]|[\p{L}\p{N}]"#)
    private static let ticket = try! NSRegularExpression(pattern: #"^[A-Z][A-Z0-9]{1,9}-\d+$"#)
    private static let file = try! NSRegularExpression(pattern:
        #"^[\p{L}\p{N}_\-.]*[\p{L}\p{N}_\-]\.(md|mdx|swift|ts|tsx|js|jsx|mjs|json|py|rb|go|rs|java|kt|kts|yml|yaml|toml|txt|sh|zsh|html|css|scss|c|h|cc|cpp|hpp|m|mm|plist|xml|sql|lock|env|csv|pdf|docx|xlsx|pptx|png|jpg|jpeg|svg|gif|ipynb|gradle|tf|proto|vue|svelte|php|cs|dart|lua|ex|exs|r)$"#,
        options: [.caseInsensitive])
    private static let camel = try! NSRegularExpression(pattern: #"^[a-z][a-z0-9]*(?:[A-Z][a-z0-9]*)+$"#)
    private static let pascal = try! NSRegularExpression(pattern: #"^[A-Z][a-z0-9]+(?:[A-Z][A-Za-z0-9]*)+$"#)
    private static let snake = try! NSRegularExpression(pattern: #"^[A-Za-z0-9]*[A-Za-z][A-Za-z0-9]*(?:_[A-Za-z0-9]+)+$"#)
    private static let acronym = try! NSRegularExpression(pattern: #"^[A-Z][A-Z0-9]{1,5}$"#)
    private static let alphanumeric = try! NSRegularExpression(pattern: #"^[A-Za-z]+[0-9]+[A-Za-z0-9]*$|^[A-Za-z]+[0-9]*(?:-[A-Za-z0-9]+)*-[A-Za-z]*[0-9]+[A-Za-z0-9]*$"#)
    private static let properNoun = try! NSRegularExpression(pattern: #"^\p{Lu}\p{Ll}{2,}$"#)

    /// Common capitalized words that are not names on their own.
    static let ordinaryCapitalized: Set<String> = [
        "the", "this", "that", "these", "those", "there", "then", "they", "their", "what", "when", "where", "which",
        "who", "why", "how", "and", "but", "for", "not", "you", "your", "our", "with", "from", "into", "about", "after",
        "before", "also", "just", "here", "have", "has", "had", "was", "were", "are", "will", "would", "could",
        "should", "can", "may", "might", "must", "let", "yes", "okay", "hello", "hey", "thanks", "thank", "please",
        "sorry", "dear", "best", "regards", "cheers", "today", "tomorrow", "yesterday", "monday", "tuesday",
        "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march", "april", "june",
        "july", "august", "september", "october", "november", "december", "new", "untitled", "inbox", "home",
        "settings", "search", "edit", "view", "file", "window", "help", "open", "close", "save", "cancel", "done",
        "draft", "drafts", "sent", "reply", "forward", "message", "messages", "chat", "chats", "channel", "channels",
        "thread", "threads", "page", "pages", "document", "documents", "tab", "tabs", "notes", "note", "loading",
        "welcome", "sign", "login", "log", "menu", "back", "next", "previous", "more", "all", "none", "other", "some",
        "any", "each", "every", "one", "two", "three", "first", "last", "todo", "fwd", "mrs", "inc", "ltd",
        "if", "so", "we", "it", "is", "in", "on", "at", "to", "of", "or", "an", "as", "by", "be", "do", "no",
        "my", "me", "he", "she", "his", "her", "its", "i'm", "don't", "now", "only", "very", "still", "maybe",
    ]
    /// All-caps words that are emphasis or labels rather than acronyms.
    static let ordinaryCapitals: Set<String> = [
        "OK", "AM", "PM", "TODO", "NOTE", "FIXME", "WIP", "NEW", "FREE", "SALE", "LIVE", "BETA", "ALL", "AND",
        "THE", "FOR", "NOT", "YOU", "ARE", "WAS", "CAN", "HOW", "WHY", "WHO", "RE", "FW", "FWD", "CC", "BCC",
        "YES", "NO", "IS", "IT", "IN", "ON", "AT", "TO", "OF", "OR", "AN", "AS", "BY", "BE", "DO", "IF", "SO",
        "WE", "MY", "ME", "HE", "UP", "US", "DONE", "STOP", "HELP", "INFO", "WARN", "ERROR", "DEBUG", "SEND",
    ]

    public static func terms(in texts: [String], limit: Int = ScreenContext.termLimit,
                             isCommonWord: (String) -> Bool = CommonWords.contains) -> [String] {
        var seen = Set<String>(), result: [String] = []
        for text in texts where !text.isEmpty {
            let string = text as NSString
            let matches = token.matches(in: text, range: NSRange(location: 0, length: string.length))
            for (index, match) in matches.enumerated() {
                let word = string.substring(with: match.range)
                guard word.count <= 64 else { continue }
                // A run of three or more capitalized words is a shouted heading, not acronyms.
                guard !isShouting(matches, index, string), isTerm(word, sentenceStart: startsSentence(string, at: match.range.location),
                                        isCommonWord: isCommonWord) else { continue }
                if seen.insert(word.lowercased()).inserted {
                    result.append(word)
                    if result.count == limit { return result }
                }
            }
        }
        return result
    }

    static func isTerm(_ word: String, sentenceStart: Bool, isCommonWord: (String) -> Bool) -> Bool {
        func matches(_ regex: NSRegularExpression) -> Bool {
            regex.firstMatch(in: word, range: NSRange(location: 0, length: (word as NSString).length)) != nil
        }
        if matches(ticket) || matches(file) || matches(camel) || matches(pascal) { return true }
        if matches(snake) { return true }
        if matches(acronym) { return !ordinaryCapitals.contains(word) }
        if matches(alphanumeric) { return word.count >= 3 }
        guard matches(properNoun), !ordinaryCapitalized.contains(word.lowercased()) else { return false }
        // Capitalized mid-sentence means a name; at a sentence start only uncommon words count.
        return !sentenceStart || !isCommonWord(word.lowercased())
    }

    private static func isShouting(_ matches: [NSTextCheckingResult], _ index: Int, _ string: NSString) -> Bool {
        guard isCapitals(matches, index, string) else { return false }
        var run = 1, before = index - 1, after = index + 1
        while isCapitals(matches, before, string) { run += 1; before -= 1 }
        while isCapitals(matches, after, string) { run += 1; after += 1 }
        return run >= 3
    }

    private static func isCapitals(_ matches: [NSTextCheckingResult], _ index: Int, _ string: NSString) -> Bool {
        guard matches.indices.contains(index) else { return false }
        let word = string.substring(with: matches[index].range)
        // Plain capitalized words only; ticket keys and constants are listed, not shouted.
        return word.count >= 2 && word.allSatisfy(\.isLetter) && word == word.uppercased()
    }

    /// The first word of a text, sentence, line, or title segment ("Nami — Slack").
    private static func startsSentence(_ string: NSString, at location: Int) -> Bool {
        var index = location - 1
        while index >= 0 {
            guard let scalar = Unicode.Scalar(string.character(at: index)) else { return true }
            if CharacterSet.whitespaces.contains(scalar) || "\"'“‘([{".unicodeScalars.contains(scalar) { index -= 1; continue }
            return CharacterSet.newlines.contains(scalar) || ".!?:;|—–-·•>#".unicodeScalars.contains(scalar)
        }
        return true
    }
}

/// Lowercase English words from the system word list, used to keep ordinary
/// words out of recognition biasing. Empty when the list is unavailable.
public enum CommonWords {
    private static let words: Set<String> = {
        guard let text = try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8) else { return [] }
        var words = Set<String>()
        words.reserveCapacity(240_000)
        for line in text.split(separator: "\n") where line.first?.isLowercase == true { words.insert(String(line)) }
        return words
    }()

    public static func contains(_ word: String) -> Bool { words.contains(word) }
}
