import NamiCore
import SwiftUI

/// Snippets replace a spoken command with saved text, filling `{{…}}` with the details said after it.
struct SnippetsView: View {
    @Bindable var session: StudioSession
    @State private var pendingDelete: Snippet?
    /// The one snippet being edited. Changes apply only on Save; a new snippet is added then.
    @State private var draft: Snippet?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StudioStyle.sectionSpacing) {
                if session.snippetsLoadFailed, let error = session.errorMessage {
                    ErrorLine(message: error)
                }
                StudioSection("Trigger words") {
                    TextField("Off", text: $session.snippets.triggerWord)
                        .studioInput()
                        .accessibilityLabel("Trigger words")
                }
                StudioSection(title: "Snippets") {
                    Text("\(session.snippets.snippets.count)").font(.geistMono(12)).foregroundStyle(StudioStyle.quiet)
                        .accessibilityHidden(true)
                } content: {
                    StudioCard {
                        ForEach(session.snippets.snippets) { snippet in
                            if draft?.id == snippet.id { editor } else { row(snippet) }
                        }
                        if let draft, !session.snippets.snippets.contains(where: { $0.id == draft.id }) {
                            editor
                        }
                        Button { draft = Snippet() } label: {
                            RowLabel(icon: "plus", title: "Add snippet").rowFrame()
                        }
                        .buttonStyle(StudioRowButtonStyle())
                        .cardRow()
                        .disabled(draft != nil)
                    }
                }
            }
            .studioPageColumn()
        }
        .confirmationDialog("Delete this snippet?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { snippet in
            Button("Delete", role: .destructive) { session.snippets.snippets.removeAll { $0.id == snippet.id } }
        } message: { snippet in
            Text("“\(snippet.title)” will be removed. This can’t be undone.")
        }
    }

    private func row(_ snippet: Snippet) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(snippet.spokenPhrases.isEmpty ? snippet.title : snippet.spokenPhrases.joined(separator: ", "))
                    .font(.geist(14, .medium)).foregroundStyle(StudioStyle.ink)
                Text(snippet.template.isEmpty ? "No text" : snippet.template)
                    .font(.geist(13)).foregroundStyle(StudioStyle.quiet).lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 2) {
                Button { draft = snippet } label: { Image(systemName: "pencil") }
                    .help("Edit snippet").accessibilityLabel("Edit \(snippet.title)")
                Button { pendingDelete = snippet } label: { Image(systemName: "trash") }
                    .help("Delete snippet").accessibilityLabel("Delete \(snippet.title)")
            }
            .buttonStyle(.studioIcon)
            .disabled(draft != nil)
        }
        .padding(.horizontal, StudioStyle.rowPadding).padding(.vertical, 10)
        .cardRow()
    }

    private var editor: some View {
        let phrases = Binding { draft?.phrases ?? "" } set: { draft?.phrases = $0 }
        let template = Binding { draft?.template ?? "" } set: { draft?.template = $0 }
        return VStack(alignment: .leading, spacing: 8) {
            TextField("Phrases, separated by commas", text: phrases).studioInput()
                .accessibilityLabel("Phrases")
            TextEditor(text: template)
                .studioEditor()
                .frame(height: 76)
                .accessibilityLabel("Snippet text")
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { draft = nil }
                    .buttonStyle(.studioSecondary)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: saveDraft)
                    .buttonStyle(.studioPrimary)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft?.spokenPhrases.isEmpty != false)
                    .help("Save (⌘Return)")
            }
        }
        .padding(StudioStyle.rowPadding)
        .background(StudioStyle.paper)
        .cardRow()
    }

    private func saveDraft() {
        guard let draft, !draft.spokenPhrases.isEmpty else { return }
        session.refreshSnippetsIfChanged()
        if let index = session.snippets.snippets.firstIndex(where: { $0.id == draft.id }) {
            session.snippets.snippets[index] = draft
        } else {
            session.snippets.snippets.append(draft)
        }
        self.draft = nil
    }
}
