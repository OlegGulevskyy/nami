import AppKit
import NamiCore
import NamiWhisperKit
import SwiftUI

/// Speech to text choices on the Models page. Text cleanup is a separate setting with its
/// own names, so no label appears in both pickers.
enum SpeechToText: CaseIterable {
    case localParakeet, cloudGroq

    var engineID: String { self == .localParakeet ? "fast" : DictationProvider.groq.engineID }
    var title: String { self == .localParakeet ? "Local Parakeet" : "Cloud Groq" }
}

struct ModelsView: View {
    @Bindable var session: StudioSession
    @State private var confirmDeletion = false
    @State private var error: String?
    @State private var installed = FastTranscriptionEngine.installed
    @State private var download: Task<Void, Never>?
    @State private var hasGroqKey = false
    @State private var keyError: String?
    @Environment(\.studioPageVisible) private var visible
    private var locked: Bool { session.busyForUpdate }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StudioStyle.sectionSpacing) {
                StudioSection("Speech to text") {
                    StudioSegmentedPicker(label: "Speech to text", selection: $session.settings.engine,
                                          options: SpeechToText.allCases.map(\.engineID),
                                          title: { id in SpeechToText.allCases.first { $0.engineID == id }?.title ?? id })
                        .disabled(locked)
                    StudioCard {
                        parakeet
                        if let error { ErrorLine(message: error).rowFrame().cardRow() }
                        StudioRow(icon: "cloud", "Cloud Groq", value: hasGroqKey ? "Ready" : "No key",
                                  tone: hasGroqKey ? .success : .muted)
                    }
                }
                CleanupSettingsView(session: session, hasGroqKey: hasGroqKey)
                CloudDictationSettingsView(session: session, hasKey: $hasGroqKey, error: $keyError)
                StudioSection("Language") {
                    StudioCard {
                        StudioRow(icon: "globe", title: "Language") {
                            StudioMenu(value: Self.languages.first { $0.code == session.settings.language }?.name ?? session.settings.language) {
                                ForEach(Self.languages, id: \.code) { language in
                                    Button {
                                        session.settings.language = language.code
                                    } label: {
                                        if session.settings.language == language.code { Label(language.name, systemImage: "checkmark") }
                                        else { Text(language.name) }
                                    }
                                }
                            }
                            .accessibilityLabel("Transcription language")
                        }
                        StudioRow(icon: "translate", title: "Translate") {
                            StudioMenu(value: LanguageNames.english(session.settings.translationTarget) ?? session.settings.translationTarget) {
                                ForEach(TranslationLanguages.targets, id: \.self) { code in
                                    Button {
                                        session.settings.translationTarget = code
                                    } label: {
                                        let name = LanguageNames.english(code) ?? code
                                        if session.settings.translationTarget == code { Label(name, systemImage: "checkmark") } else { Text(name) }
                                    }
                                }
                            }
                            .accessibilityLabel("Translate into")
                            Toggle("Translate", isOn: $session.settings.translateEnabled)
                                .labelsHidden().toggleStyle(StudioToggleStyle())
                                .accessibilityLabel("Translate")
                                .help("Needs a Groq key. Your words are sent to Groq; nothing is pasted until you choose Insert.")
                        }
                        StudioToggleRow(icon: "text.cursor", title: "Screen context", isOn: $session.settings.screenContextEnabled)
                        StudioToggleRow(icon: "quote.opening", title: "Quote highlighted text", isOn: $session.settings.quoteHighlights)
                    }
                }
                .disabled(session.phase.busy)
            }
            .studioPageColumn()
        }
        .onStudioPageVisibility(appear: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if visible { refresh() }
        }
        .alert("Delete Parakeet?", isPresented: $confirmDeletion) {
            Button("Delete model", role: .destructive) {
                Task {
                    do { try await session.deleteFastModel() }
                    catch { self.error = error.localizedDescription }
                    installed = FastTranscriptionEngine.installed
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes the downloaded model. Your recordings stay. Download Parakeet again or switch to Cloud Groq to continue dictating.")
        }
    }

    static let languages: [(code: String, name: String)] = [
        ("auto", "Auto-detect"), ("en", "English"), ("fr", "French"), ("uk", "Ukrainian"),
        ("ru", "Russian"), ("es", "Spanish"), ("de", "German"),
    ]

    /// Not downloaded → Downloading → Ready, or Removing while it is deleted.
    private var parakeet: some View {
        StudioRow(icon: "waveform", title: "Local Parakeet") {
            if download != nil {
                ProgressView().controlSize(.small)
                RowValue(text: "Downloading")
                Button { download?.cancel() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.studioIcon).help("Cancel download").accessibilityLabel("Cancel download")
            } else if session.modelMaintenance {
                ProgressView().controlSize(.small)
                RowValue(text: "Removing")
            } else if installed {
                RowValue(text: "Ready", tone: .success)
                Menu {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([FastTranscriptionEngine.modelDirectory])
                    }
                    Button("Delete model…", role: .destructive) { confirmDeletion = true }
                        .disabled(locked)
                } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).buttonStyle(.studioIcon).menuIndicator(.hidden).fixedSize()
                .help("Manage Parakeet").accessibilityLabel("Manage Parakeet")
            } else {
                Button("Download", action: downloadModel).buttonStyle(.studioSecondary).disabled(locked)
                    .help("Download Parakeet, approximately 630 MB")
            }
        }
    }

    private func refresh() {
        installed = FastTranscriptionEngine.installed
        do { hasGroqKey = try session.hasDictationKey(.groq); keyError = nil }
        catch { keyError = error.localizedDescription }
    }

    private func downloadModel() {
        error = nil
        download = Task {
            defer { download = nil; installed = FastTranscriptionEngine.installed }
            do {
                try await FastTranscriptionEngine.download()
                try Task.checkCancellation()
                if session.settings.engine == "fast" { session.prepareInstalledParakeet() }
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
    }
}
