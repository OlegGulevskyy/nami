extension StudioView.Page {
    var help: (title: String, lines: [String])? {
        switch self {
        case .dictate: nil
        case .model: ("Models", [
            "Speech to text turns your voice into text. Text cleanup is a separate step after it, and works with either choice.",
            "Local Parakeet runs on this Mac. Download it once, about 630 MB; your audio stays on your Mac.",
            "Cloud Groq sends your audio and vocabulary to Groq with your API key. Groq bills usage to your account.",
            "Cleanup fixes punctuation, removes filler words and spells names and terms before Nami pastes.",
            "Groq cleanup sends the text, your vocabulary and the app you are dictating into to Groq, in about a quarter of a second. If Groq is slow or offline, Nami pastes the original text after at most 2.5 seconds.",
            "Local Qwen uses Qwen 3 4B on this Mac, about 2.3 GB. Nothing leaves your Mac.",
            "Your Groq API key is stored in the Keychain. Switching applies immediately.",
            "Screen context: with Groq cleanup, Nami reads the app and the text near your cursor when recording starts, to spell names and terms. It never reads password fields or password managers, uses the Accessibility permission, and isn't saved in history.",
            "Quote highlighted text replaces “this” or “that” with the text you highlight while recording. In Google Docs, Nami briefly copies the selection, then restores your clipboard.",
            "Translate: speak any language and Groq writes it in the one you pick. A panel opens instead of pasting; nothing is pasted until you choose Insert. Press ⇧⌥⌘ twice to turn it on or off.",
        ])
        case .vocabulary: ("Vocabulary", [
            "Add names and technical terms, separated by commas or new lines. Changes save automatically and apply to your next transcription.",
            "Keep the list short. Vocabulary provides recognition hints and consistent capitalization; it does not guarantee a spelling.",
        ])
        case .snippets: ("Snippets", [
            "Say a trigger word, one of a snippet’s phrases, then the details. Nami pastes the snippet’s text instead of your words.",
            "“free env snippet for Excel add-in, Users API”",
            "Phrases are separated by commas. In the text, {{ }} marks where details go, e.g. {{apps}}. One placeholder gets every detail, joined with commas; several are filled in order.",
            "Matching is word for word, not translated: for each language, add a trigger word and phrases as you say them, e.g. “snippet, сниппет”.",
            "Recordings without a trigger word are pasted as usual. Leave the trigger words empty to turn snippets off.",
        ])
        case .actions: ("Actions", [
            "Start a recording with one of an action’s phrases. Nami runs its steps in order instead of pasting your words.",
            "“Open Excel repo”",
            "A step can open a link, app, file, or folder, optionally in a chosen app, run a Shortcut, or run a shell command.",
            "Put {{ }} in a step to use the words said after the phrase, e.g. github.com/search?q={{query}}. Without it, the phrase must be all you say.",
            "Matching is word for word, not translated: add the phrases in each language you speak, e.g. “open Excel repo, открой репозиторий Excel”.",
            "Other recordings are pasted as usual. History shows which action ran.",
        ])
        case .settings: ("Settings", [
            "Setup lists what Nami needs: Microphone to record, Input Monitoring for shortcuts in other apps, and Accessibility to paste into your text field. Enable Nami in System Settings → Privacy & Security.",
            "Input volume also changes this microphone’s level in other apps.",
            "Recording history keeps every recording and transcript. Extra audio copies save another WAV of each recording in the folder you choose.",
            "Storage is what Nami keeps on this Mac: downloaded models, recording history, other app data (settings, snippets, actions and debugging data) and caches.",
            "Agent skills teach coding agents to use Nami’s command-line tools. They are installed into the folder your agent reads.",
            "Labs adds a page for experiments, below Settings in the rail. Nothing is collected until you turn it on there.",
        ])
        case .shortcuts: ("Shortcuts", [
            "Press and release Option–Command twice within half a second to record, then once to finish. Turn taps off to assign your own recording shortcuts.",
            "To pin a destination, focus a text field and use Pin / unpin input. Your next transcript goes there. Press again to unpin.",
            "Tap the right Command key twice, say what to do, then tap it once. A local model picks what to do: start, open, or message a T3 Code task, or run one of your actions. Your own words go to the agent.",
            "“New task in nami: … I’ll add screenshots” opens a draft instead of sending it.",
            "With Translate on, a translation panel opens instead of pasting: ↩ inserts, ⌘C copies, Esc closes. Record again to say how to change it.",
            "Click a shortcut to change its keys. Search, recording, and import shortcuts apply on the Dictate page.",
        ])
        case .labs: ("Labs", [
            "Labs collects your own dictations to fine-tune speech recognition on your voice. Nothing is collected until you turn on Collect training data.",
            "Each dictation keeps its audio (16 kHz mono) and Parakeet’s raw transcript, before cleanup, on this Mac.",
            "Sync to Ember sends the clips to your Ember server over Tailscale, so both Macs pool into one dataset. The totals then count every Mac. Clips wait on this Mac while Ember can’t be reached.",
            "Auto-observe reads the text field again when you leave it, or after a minute, through Accessibility. Small fixes become the transcript; bigger ones wait in Fix these. Password fields are never read.",
            "Fix these: listen (⌘L), correct the text to exactly what was said, then accept (⌘Return) or discard (⌘D). ⌘[ and ⌘] move between clips.",
            "Export writes WAV files and a NeMo manifest, manifest.jsonl, to a folder you choose. Delete all also removes the clips this Mac sent to Ember.",
            "Cleanup adds filler removal on this Mac before the cleanup chosen in Models. Hex CleanupTagger (30 MB) removes fillers, repeats and words you corrected, in English, in a few milliseconds; other languages pass through unchanged. Spokenly Cleanup 1 (645 MB) does the same in EN, RU, FR and four more languages in about a tenth of a second.",
            "Groq, or the cleanup chosen in Models, then formats the result with your vocabulary, screen context and saved corrections. If that cleanup is off, fails or times out, Nami pastes the text with fillers removed instead of what you said.",
            "Every dictation is logged on this Mac, never synced: what ran, how long each step took, and the text before and after. Compare replays a past dictation through Groq alone and with each filler removal side by side.",
        ])
        }
    }
}
