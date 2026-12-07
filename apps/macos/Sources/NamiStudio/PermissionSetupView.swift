import SwiftUI

/// Shown over Dictate until Nami can record.
struct PermissionSetupView: View {
    @Bindable var permissions: StudioPermissions
    let recheck: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Setup").font(.geist(15, .semibold)).foregroundStyle(StudioStyle.strong)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                StudioHelpButton(title: "Setup", lines: [
                    "Nami needs the microphone to record and Input Monitoring for its shortcuts in other apps. Accessibility lets it paste into your text field.",
                    "Enable Nami in System Settings → Privacy & Security. Follow any restart prompt from macOS.",
                    "Access still missing? Switch Nami off and on in System Settings, then quit and reopen Nami.",
                ])
            }
            StudioCard {
                checklistRow("Microphone", granted: permissions.microphone == .authorized) {
                    if permissions.microphone != .restricted {
                        Button(permissions.requestingMicrophone ? "Waiting…" :
                                permissions.microphone == .notDetermined ? "Allow…" : "Open Settings…") {
                            Task { await permissions.resolveMicrophone(); recheck() }
                        }
                        .buttonStyle(.studioPrimary)
                        .accessibilityLabel("Allow Microphone")
                    }
                }
                checklistRow("Input Monitoring", granted: permissions.inputMonitoring) {
                    Button("Allow…") {
                        permissions.resolveInputMonitoring()
                        recheck()
                    }
                    .buttonStyle(.studioPrimary)
                    .accessibilityLabel("Allow Input Monitoring")
                }
                checklistRow("Accessibility", granted: permissions.accessibility) {
                    Button("Allow…") {
                        permissions.resolveAccessibility()
                        recheck()
                    }
                    .buttonStyle(.studioSecondary)
                    .accessibilityLabel("Allow Accessibility")
                }
            }
            .disabled(permissions.requestingMicrophone)

            if let problem = microphoneProblem { ErrorLine(message: problem) }
            if let error = permissions.settingsError { ErrorLine(message: error) }

            Button("Check again", action: recheck)
                .buttonStyle(StudioSecondaryButtonStyle())
                .frame(maxWidth: .infinity, alignment: .trailing)
                .disabled(permissions.requestingMicrophone)
        }
        .padding(20).frame(width: 440)
        .background(StudioStyle.paper, in: RoundedRectangle(cornerRadius: StudioStyle.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: StudioStyle.cardRadius).strokeBorder(StudioStyle.lineStrong))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Permissions required")
    }

    private var microphoneProblem: String? {
        switch permissions.microphone {
        case .denied: "Microphone access is off. Enable Nami in System Settings."
        case .restricted: "Microphone access is restricted on this Mac. Ask your administrator to allow it."
        default: nil
        }
    }

    private func checklistRow<Action: View>(_ title: String, granted: Bool, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 14))
                .foregroundStyle(granted ? StudioStyle.success : StudioStyle.quiet)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(title).font(.geist(14)).foregroundStyle(StudioStyle.ink)
                .accessibilityValue(granted ? "Allowed" : "Not allowed")
            Spacer(minLength: 8)
            if granted { RowValue(text: "Allowed") } else { action() }
        }
        .rowFrame()
        .cardRow()
    }
}
