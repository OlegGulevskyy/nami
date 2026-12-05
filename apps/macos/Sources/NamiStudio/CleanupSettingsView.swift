import SwiftUI

/// Text cleanup after speech to text: Off, Groq in the cloud, or Qwen 3 4B on this Mac.
struct CleanupSettingsView: View {
    @Bindable var session: StudioSession
    @State private var showingHelp = false

    private var cleanup: CleanupService { session.cleanupService }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text("Text cleanup").font(.system(size: 15, weight: .semibold))
                Spacer()
                Picker("Text cleanup", selection: Binding(get: { session.cleanupMode }, set: { session.setCleanupMode($0) })) {
                    ForEach(StudioSession.CleanupMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .accessibilityLabel("Text cleanup")
                Button { showingHelp.toggle() } label: { Image(systemName: "questionmark.circle") }
                    .buttonStyle(.plain).foregroundStyle(StudioStyle.quiet)
                    .help("About text cleanup").accessibilityLabel("About text cleanup")
                    .popover(isPresented: $showingHelp, arrowEdge: .bottom) { help }
            }
            if session.cleanupMode == .localQwen { localModel }
        }
        .font(.system(size: 13))
        .padding(20).background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(StudioStyle.line))
        .disabled(session.busyForUpdate)
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Text cleanup").font(.system(size: 13, weight: .semibold))
            Text("After speech to text, cleanup fixes punctuation, removes filler words and spells names and terms before Nami pastes. It works with either speech to text choice.")
            Text("Groq sends the text, your vocabulary and the app you are dictating into to Groq with your API key, in about a quarter of a second. If Groq is slow or offline, Nami pastes the original text after at most 2.5 seconds. Groq bills usage to your account.")
            Text("Local Qwen uses Qwen 3 4B on this Mac. Nothing leaves your Mac.")
        }
        .font(.system(size: 12)).frame(width: 320, alignment: .leading).padding(16)
    }

    @ViewBuilder private var localModel: some View {
        HStack(spacing: 10) {
            Text("Qwen 3 4B")
            Spacer()
            if cleanup.downloadingEngine == .qwen4 {
                ProgressView().controlSize(.small)
                Text("Downloading…").foregroundStyle(StudioStyle.quiet)
                Button { cleanup.cancelDownload() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).help("Cancel download").accessibilityLabel("Cancel download")
            } else if cleanup.isInstalled(.qwen4) {
                Label("Ready", systemImage: "checkmark.circle").foregroundStyle(StudioStyle.quiet)
            } else {
                Button("Download") { cleanup.downloadQwen(.qwen4) }
                    .studioProminentButton().disabled(cleanup.managingModels)
                    .help("Download Qwen 3 4B, about 2.3 GB")
            }
        }
        if let error = cleanup.downloadError {
            Text(error).font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
    }
}
