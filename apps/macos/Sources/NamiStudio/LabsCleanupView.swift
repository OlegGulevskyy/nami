import AppKit
import NamiCore
import SwiftUI

struct LabsCleanupView: View {
    @Bindable var session: StudioSession
    @State private var sourceIndex = 0
    @State private var deleting: LabsCleanupModel?

    private var service: CleanupService { session.cleanupService }
    private var lab: LabsCleanupLab { session.labsCleanup }
    private var sources: [LabsCleanupLab.Source] { lab.sources(runs: session.runs, clips: session.labs.clips) }

    var body: some View {
        VStack(alignment: .leading, spacing: StudioStyle.sectionSpacing) {
            cleanupSection
            compareSection
            if !lab.summary.rows.isEmpty { logSection }
            if let error = service.labError ?? lab.errorMessage {
                ErrorLine(message: error) {
                    Button { service.labError = nil; lab.errorMessage = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.studioIcon).help("Dismiss").accessibilityLabel("Dismiss error")
                }
            }
        }
        .task {
            service.refreshLabAvailability()
            await lab.loadLog()
        }
        .confirmationDialog("Delete \(deleting?.title ?? "the model")?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete model", role: .destructive) {
                guard let model = deleting else { return }
                Task { await session.deleteLabsCleanupModel(model) }
            }
        } message: {
            Text("Removes the downloaded model from this Mac. Download it again to use it.")
        }
    }

    private var cleanupSection: some View {
        let chosen = session.settings.labs.cleanupPrePass
        return StudioSection("Cleanup") {
            StudioCard {
                StudioRow(icon: "wand.and.stars", title: "Filler removal") {
                    StudioMenu(value: chosen.title) {
                        ForEach(CleanupPrePass.allCases) { prePass in
                            Button {
                                session.settings.labs.cleanupPrePass = prePass
                            } label: {
                                if chosen == prePass { Label(prePass.title, systemImage: "checkmark") } else { Text(prePass.title) }
                            }
                            .disabled(!session.labsCleanupReady(prePass))
                        }
                    }
                    .accessibilityLabel("Filler removal: \(chosen.title)")
                }
                StudioRow(icon: "text.badge.checkmark", "Then",
                          value: "\(session.standardCleanupTitle ?? "No cleanup") · set in Models")
                ForEach(LabsCleanupModel.allCases) { modelRow($0) }
            }
        }
    }

    private func modelRow(_ model: LabsCleanupModel) -> some View {
        StudioRow(icon: model.icon, title: model == .spokenly ? "\(model.title) by Spokenly" : model.title) {
            if let progress = service.labProgress[model] {
                ProgressView(value: progress).progressViewStyle(.linear).tint(StudioStyle.ink).frame(width: 96)
                    .accessibilityLabel("Downloading \(model.title)")
                Text("\(Int(progress * 100))%").font(.geistMono(12)).foregroundStyle(StudioStyle.quiet).monospacedDigit()
                    .frame(width: 34, alignment: .trailing)
                Button { service.cancelLabDownload(model) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.studioIcon).help("Cancel download").accessibilityLabel("Cancel download")
            } else if service.labInstalled.contains(model) {
                RowValue(text: model.detail, tone: .mono)
                Button { deleting = model } label: { Image(systemName: "trash") }
                    .buttonStyle(.studioIcon).help("Delete \(model.title)").accessibilityLabel("Delete \(model.title)")
                    .disabled(service.labBusy(model))
            } else {
                RowValue(text: model.detail, tone: .mono)
                Button("Download") { service.downloadLab(model) }
                    .buttonStyle(.studioSecondary)
                    .help("Download \(model.title), \(model.size)")
            }
        }
    }

    private var comparePrePasses: [CleanupPrePass] {
        CleanupPrePass.allCases.filter { session.labsCleanupReady($0) && ($0 != .off || session.cleanupMode != .off) }
    }

    private var compareSection: some View {
        let sources = sources
        let index = min(sourceIndex, max(0, sources.count - 1))
        return StudioSection(title: "Compare") {
            if !sources.isEmpty {
                Text("\(index + 1) of \(sources.count)").font(.geistMono(12)).foregroundStyle(StudioStyle.quiet).monospacedDigit()
            }
        } content: {
            StudioCard {
                if sources.indices.contains(index) {
                    let source = sources[index]
                    VStack(alignment: .leading, spacing: 6) {
                        Text(meta(source)).font(.geist(12)).foregroundStyle(StudioStyle.quiet).lineLimit(1)
                        Text(source.text).font(.geist(14)).foregroundStyle(StudioStyle.ink)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, StudioStyle.rowPadding).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .cardRow()
                    ForEach(comparePrePasses) { resultRow($0, source: source) }
                    HStack(spacing: 6) {
                        Button { sourceIndex = max(0, index - 1) } label: { Image(systemName: "chevron.left") }
                            .buttonStyle(.studioIcon).disabled(index == 0)
                            .help("Newer").accessibilityLabel("Newer dictation")
                        Button { sourceIndex = min(sources.count - 1, index + 1) } label: { Image(systemName: "chevron.right") }
                            .buttonStyle(.studioIcon).disabled(index >= sources.count - 1)
                            .help("Older").accessibilityLabel("Older dictation")
                        Spacer(minLength: 8)
                        Button(lab.running == nil ? "Run all" : "Running…") {
                            Task { await session.compareCleanup(source, prePasses: comparePrePasses) }
                        }
                        .buttonStyle(.studioPrimary)
                        .disabled(lab.running != nil || comparePrePasses.isEmpty || session.phase.busy)
                    }
                    .padding(.horizontal, StudioStyle.rowPadding).padding(.vertical, 8)
                    .cardRow()
                } else {
                    RowLabel(icon: "text.quote", title: "No dictations to compare yet").rowFrame().cardRow()
                }
            }
        }
    }

    private func resultRow(_ prePass: CleanupPrePass, source: LabsCleanupLab.Source) -> some View {
        let result = lab.comparedSourceID == source.id ? lab.results[prePass] : nil
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(session.labsCleanupTitle(prePass)).font(.geist(13, .medium)).foregroundStyle(StudioStyle.ink)
                Spacer(minLength: 8)
                if lab.running == prePass, lab.comparedSourceID == source.id {
                    ProgressView().controlSize(.small)
                } else if let result {
                    if !result.steps.isEmpty {
                        Text(result.steps.map { "\($0.title) \(Self.duration($0.seconds))" }.joined(separator: " + "))
                            .font(.geistMono(12)).foregroundStyle(StudioStyle.quiet).lineLimit(1)
                        Text("=").font(.geistMono(12)).foregroundStyle(StudioStyle.quiet)
                    }
                    Text(Self.duration(result.seconds)).font(.geistMono(12)).foregroundStyle(StudioStyle.ink)
                }
            }
            if let result {
                Text(result.text).font(.geist(14))
                    .foregroundStyle(result.changed ? StudioStyle.ink : StudioStyle.quiet)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if let reason = result.reason {
                    Text(reason).font(.geist(12)).foregroundStyle(StudioStyle.quiet).lineLimit(2)
                }
            }
        }
        .padding(.horizontal, StudioStyle.rowPadding).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: StudioStyle.rowHeight, alignment: .leading)
        .cardRow()
    }

    private var logSection: some View {
        StudioSection("Dictations") {
            StudioCard {
                ForEach(lab.summary.rows, id: \.engine) { row in
                    StudioRow(row.engine, value: "\(row.runs) · \(Self.duration(row.medianSeconds)) · \(row.changed * 100 / max(1, row.runs))% edited",
                              tone: .mono)
                }
                StudioRow(icon: "doc.text", title: "Cleanup log") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([lab.logURL]) }
                        .buttonStyle(.studioSecondary)
                }
            }
        }
    }

    private func meta(_ source: LabsCleanupLab.Source) -> String {
        [source.origin, source.language.uppercased(), source.date.formatted(.relative(presentation: .named))]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func duration(_ seconds: Double) -> String {
        seconds < 1 ? "\(Int((seconds * 1000).rounded())) ms" : String(format: "%.2f s", seconds)
    }
}
