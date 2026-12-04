import SwiftUI

/// Off, Hybrid (Parakeet on this Mac, then Groq), or Qwen 3 4B on this Mac.
struct CleanupSettingsView: View {
    @Bindable var session: StudioSession
    @State private var showingHelp = false

    private var cleanup: CleanupService { session.cleanupService }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text("Cleanup").font(.system(size: 15, weight: .semibold))
                Spacer()
                Picker("Cleanup", selection: Binding(get: { session.cleanupMode }, set: { session.setCleanupMode($0) })) {
                    Text("Off").tag(StudioSession.CleanupMode.off)
                    Text("Hybrid").tag(StudioSession.CleanupMode.hybrid)
                    Text("On-device").tag(StudioSession.CleanupMode.local)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .accessibilityLabel("Cleanup")
                Button { showingHelp.toggle() } label: { Image(systemName: "questionmark.circle") }
                    .buttonStyle(.plain).foregroundStyle(StudioStyle.quiet)
                    .help("About cleanup").accessibilityLabel("About cleanup")
                    .popover(isPresented: $showingHelp, arrowEdge: .bottom) { help }
            }
            if session.cleanupMode == .local { localModel }
        }
        .font(.system(size: 13))
        .padding(20).background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(StudioStyle.line))
        .disabled(session.busyForUpdate)
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Cleanup").font(.system(size: 13, weight: .semibold))
            Text("Cleanup fixes punctuation, removes filler words and spells names and code terms before Nami pastes.")
            Text("Hybrid recognizes your speech on this Mac, then Groq polishes the text with your screen context in about a quarter of a second. It needs your Groq API key; Groq bills usage to your account.")
            Text("If Groq is slow or offline, Nami pastes the on-device text after at most 2.5 seconds.")
            Text("On-device uses Qwen 3 4B on this Mac. Nothing leaves your Mac.")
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
