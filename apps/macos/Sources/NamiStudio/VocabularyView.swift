import SwiftUI

struct VocabularyView: View {
    @Bindable var session: StudioSession

    private var termCount: Int {
        session.settings.vocabulary
            .split(whereSeparator: { $0 == "," || $0.isNewline })
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StudioStyle.sectionSpacing) {
                StudioSection(title: "Terms") {
                    Text("\(termCount)").font(.geistMono(12)).foregroundStyle(StudioStyle.quiet)
                        .accessibilityLabel(termCount == 1 ? "1 term" : "\(termCount) terms")
                } content: {
                    TextEditor(text: $session.settings.vocabulary)
                        .studioEditor()
                        .frame(minHeight: 320)
                        .disabled(session.phase.busy)
                        .accessibilityLabel("Vocabulary")
                        .overlay(alignment: .topLeading) {
                            if session.settings.vocabulary.isEmpty {
                                Text("PostHog, Groq, Parakeet…").font(.geist(14)).foregroundStyle(StudioStyle.quiet)
                                    .padding(.top, 6).padding(.leading, 10).allowsHitTesting(false)
                            }
                        }
                }
                if let error = session.errorMessage { ErrorLine(message: error) }
            }
            .studioPageColumn()
        }
    }
}
