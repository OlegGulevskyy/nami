import SwiftUI

/// Text cleanup after speech to text: Off, Groq in the cloud, or Qwen 3 4B on this Mac.
struct CleanupSettingsView: View {
    @Bindable var session: StudioSession
    let hasGroqKey: Bool

    private var cleanup: CleanupService { session.cleanupService }

    var body: some View {
        StudioSection("Text cleanup") {
            StudioSegmentedPicker(label: "Text cleanup", selection: Binding(get: { session.cleanupMode }, set: { session.setCleanupMode($0) }),
                                  options: StudioSession.CleanupMode.allCases, title: \.title)
            switch session.cleanupMode {
            case .off: EmptyView()
            case .groq:
                if !hasGroqKey {
                    StudioCard { StudioRow(icon: "cloud", "Groq", value: "No key") }
                }
            case .localQwen:
                StudioCard {
                    localModel
                    if let error = cleanup.downloadError { ErrorLine(message: error).rowFrame().cardRow() }
                }
            }
        }
        .disabled(session.busyForUpdate)
    }

    private var localModel: some View {
        StudioRow(icon: "laptopcomputer", title: "Qwen 3 4B") {
            if cleanup.downloadingEngine == .qwen4 {
                ProgressView().controlSize(.small)
                RowValue(text: "Downloading")
                Button { cleanup.cancelDownload() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.studioIcon).help("Cancel download").accessibilityLabel("Cancel download")
            } else if cleanup.isInstalled(.qwen4) {
                RowValue(text: "Ready", tone: .success)
            } else {
                Button("Download") { cleanup.downloadQwen(.qwen4) }
                    .buttonStyle(.studioSecondary).disabled(cleanup.managingModels)
                    .help("Download Qwen 3 4B, about 2.3 GB")
            }
        }
    }
}
