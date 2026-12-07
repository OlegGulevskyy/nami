import SwiftUI

/// The Groq API key, shared by Cloud Groq speech to text and Groq cleanup.
struct CloudDictationSettingsView: View {
    @Bindable var session: StudioSession
    @Binding var hasKey: Bool
    @Binding var error: String?
    @State private var draftKey = ""
    @State private var editing = false

    var body: some View {
        StudioSection(title: "Groq API key") {
            Link(destination: DictationProvider.groq.keyURL) {
                HStack(spacing: 2) {
                    Text("Get a key")
                    Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                }
                .font(.geist(12, .medium)).foregroundStyle(StudioStyle.quiet)
            }
            .help(DictationProvider.groq.keyURL.absoluteString)
        } content: {
            StudioCard {
                StudioRow(icon: "key", title: "API key") {
                    if hasKey && !editing { RowValue(text: "Saved", tone: .success) }
                    if hasKey {
                        Menu {
                            if editing {
                                Button("Cancel editing") { editing = false; draftKey = ""; error = nil }
                            } else {
                                Button("Change API key…") { editing = true }
                            }
                            Button("Remove API key", role: .destructive) { store("") }
                        } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.button).buttonStyle(.studioIcon).menuIndicator(.hidden).fixedSize()
                        .help("Manage Groq API key").accessibilityLabel("Manage Groq API key")
                    }
                }
                if !hasKey || editing {
                    HStack(spacing: 8) {
                        SecureField("gsk_…", text: $draftKey)
                            .studioInput(mono: true).accessibilityLabel("Groq API key")
                            .onSubmit(save)
                        Button("Save", action: save)
                            .buttonStyle(.studioPrimary)
                            .disabled(draftKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, StudioStyle.rowPadding).padding(.vertical, 10)
                    .cardRow()
                }
                if let error { ErrorLine(message: error).rowFrame().cardRow() }
            }
        }
        .disabled(session.busyForUpdate)
        .onStudioPageVisibility(appear: {}, disappear: { draftKey = ""; editing = false })
    }

    private func save() {
        let value = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        guard !value.contains(where: { $0.isWhitespace }) else {
            error = "The key contains whitespace. Paste the key again."; return
        }
        store(value)
    }

    private func store(_ value: String) {
        do {
            try session.saveDictationKey(value, provider: .groq)
            draftKey = ""; hasKey = !value.isEmpty; editing = false; error = nil
        } catch { self.error = error.localizedDescription }
    }
}
