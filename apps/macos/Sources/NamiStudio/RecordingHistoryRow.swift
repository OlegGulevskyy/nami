import AppKit
import NamiCore
import SwiftUI

struct RecordingHistoryRow: View {
    @Bindable var session: StudioSession
    let run: RecordingRun
    let fresh: Bool
    @Binding var pendingDeletion: RecordingRun.ID?
    @Environment(\.historyRowHovered) private var hovered
    @State private var copied = false
    @State private var showOriginal = false
    @State private var flash = false

    private var hasOriginal: Bool { run.rawTranscript != nil && (run.translatedTo != nil || run.snippetName != nil || run.cleanupResult != nil) }
    private var playingThis: Bool { session.playing && session.selectedRunID == run.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            meta
            RecordingHistoryText(run: run, transcriptFont: session.settings.transcriptFont.font,
                                 text: showOriginal ? run.rawTranscript : nil)
                .padding(.top, 9)
            actions
                .padding(.top, 8)
                .opacity(hovered || playingThis || copied ? 1 : 0)
                .animation(.easeInOut(duration: 0.15), value: hovered)
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(StageStyle.line).frame(height: 1) }
        .background(StageStyle.fresh.opacity(flash ? 1 : 0))
        .contentShape(Rectangle())
        .contextMenu { menu }
        .task(id: fresh) {
            guard fresh else { return }
            flash = true
            try? await Task.sleep(for: .milliseconds(30))
            withAnimation(.easeOut(duration: 1.4)) { flash = false }
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }

    private var meta: some View {
        HStack(spacing: 8) {
            Text("\(run.date.formatted(date: .omitted, time: .shortened)) · \(Int(run.audioSeconds.rounded())) sec")
            if let tag { HistoryTag(text: tag.text).help(tag.help) }
            if run.engine == "fake" { HistoryTag(text: "Demo") }
            if session.retranscribingRunID == run.id {
                ProgressView().controlSize(.mini).accessibilityLabel("Re-transcribing recording").help("Re-transcribing…")
            }
        }
        .font(.geistMono(12)).foregroundStyle(StageStyle.dim)
        .frame(minHeight: 18)
    }

    private var tag: (text: String, help: String)? {
        if let summary = run.commandSummary {
            return ("Command · \(summary)", "This recording was a command, carried out instead of being pasted.")
        }
        if let name = run.actionName { return ("Action · \(name)", "This recording ran the action instead of being pasted.") }
        if let language = run.translatedTo {
            return ("→ \(LanguageNames.english(language) ?? language)", "Groq translated what you said.")
        }
        if let name = run.snippetName {
            return ("Snippet · \(name)", "Your words were replaced by this snippet.")
        }
        if let result = run.cleanupResult, !result.succeeded {
            return ("Original kept", result.reason ?? "The original transcript was kept.")
        }
        return nil
    }

    private var actions: some View {
        HStack(spacing: 16) {
            Spacer(minLength: 0)
            if hasOriginal {
                RowAction(title: showOriginal ? (run.translatedTo != nil ? "Show translation" : "Hide original") : "Show original") {
                    showOriginal.toggle()
                }
            }
            if playingThis || hovered {
                RowAction(title: playingThis ? "Stop" : "Listen") {
                    if session.selectedRunID != run.id { session.stopPlayback(); session.selectedRunID = run.id }
                    session.togglePlayback()
                }
                .disabled(session.phase.busy)
            }
            RowAction(title: copied ? "Copied" : "Copy") {
                if showOriginal { copied = session.copyOriginalTranscript(run); return }
                if session.selectedRunID != run.id { session.stopPlayback() }
                session.selectedRunID = run.id
                copied = session.copyTranscript()
            }
            .disabled(!run.hasTranscript)
        }
        .font(.geist(12.5))
        .allowsHitTesting(hovered || playingThis || copied)
    }

    @ViewBuilder private var menu: some View {
        Button("Copy transcript") {
            if session.selectedRunID != run.id { session.stopPlayback() }
            session.selectedRunID = run.id; copied = session.copyTranscript()
        }.disabled(!run.hasTranscript)
        if hasOriginal {
            Button("Copy original") { copied = session.copyOriginalTranscript(run) }
        }
        Button("Listen to recording") {
            session.stopPlayback(); session.selectedRunID = run.id; session.togglePlayback()
        }.disabled(session.phase.busy)
        Button("Re-transcribe recording") { session.retranscribeRun(run.id) }
            .disabled(session.busyForUpdate)
        if let url = run.savedURL {
            Button("Show audio in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        Divider()
        Button("Delete recording…", role: .destructive) { pendingDeletion = run.id }
            .disabled(session.retranscribingRunID == run.id)
    }
}

private struct HistoryTag: View {
    let text: String

    var body: some View {
        Text(text)
            .lineLimit(1)
            .foregroundStyle(StageStyle.muted)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(StageStyle.tag))
    }
}

private struct RowAction: View {
    let title: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title).foregroundStyle(hovered ? StudioStyle.strong : StageStyle.muted).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
