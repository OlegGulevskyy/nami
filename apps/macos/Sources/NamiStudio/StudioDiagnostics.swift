import AppKit
import SwiftUI

extension RecordingRun {
    var diagnosticSummary: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var parts = [formatter.string(from: date), outcome.rawValue, "\(engine) \(model)",
                     String(format: "%.1f s audio", audioSeconds)]
        if let transcriptionSeconds { parts.append(String(format: "text after %.2f s", transcriptionSeconds)) }
        parts.append(String(format: "total %.2f s", latency))
        if let cleanupResult {
            parts.append("cleanup \(cleanupResult.provider) \(cleanupResult.outcome.rawValue)"
                         + (cleanupResult.reason.map { " (\($0))" } ?? ""))
        }
        if let snippetName { parts.append("snippet \(snippetName)") }
        if let actionName { parts.append("action \(actionName)") }
        if let commandSummary { parts.append("command \(commandSummary)") }
        parts.append("input \(input)")
        parts.append(String(format: "level %.0f dB, peak %.0f dB", averageDB, peakDB))
        return parts.joined(separator: " · ")
    }
}

/// Holding the version shows the diagnostics of the last ten recordings, as on Nami for iOS.
struct VersionRow: View {
    let runs: [RecordingRun]
    let copy: (String) -> Void
    @State private var showing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StudioRow(icon: "info.circle", "Version", value: Self.version, tone: .mono)
                .contentShape(Rectangle())
                .onLongPressGesture(minimumDuration: 0.8) { showing.toggle() }
                .accessibilityAction(named: "Show diagnostics") { showing.toggle() }
            if showing {
                diagnostics.padding(StudioStyle.rowPadding).cardRow()
            }
        }
    }

    private var recent: [RecordingRun] { Array(runs.prefix(10)) }

    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recording diagnostics").font(.geist(13, .semibold))
                Spacer()
                if !recent.isEmpty {
                    Button("Copy") { copy((["Nami recording diagnostics · \(Self.version)"] + recent.map(\.diagnosticSummary)).joined(separator: "\n\n")) }
                        .buttonStyle(.studioSecondary)
                }
            }
            if recent.isEmpty {
                Text("No recordings yet.").font(.geist(12)).foregroundStyle(StudioStyle.quiet)
            }
            ForEach(recent) { run in
                Text(run.diagnosticSummary)
                    .font(.geistMono(11))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .foregroundStyle(StudioStyle.ink)
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
}
