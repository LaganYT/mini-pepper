import SwiftUI
import CoreAudio

struct MenuBarView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var updaterController: UpdaterController

    @State private var inputDevices: [AudioInputDevice] = []
    @State private var selectedDeviceID: AudioDeviceID = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            shortcutRow

            Divider()

            quickControls

            if case .downloading(_, let progress) = appState.textCleanupManager.state {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Downloading cleanup model...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(.blueFire)
                }
            }

            if let error = appState.errorMessage {
                errorBanner(error)
            }

            Divider()

            footerActions
        }
        .padding(14)
        .frame(width: 276)
        .onAppear {
            refreshInputDevices()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image("MenuBarIcon")
                .renderingMode(.template)
                .foregroundStyle(Color.blueFire)
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text("MiniPepper")
                    .font(.system(size: 13, weight: .semibold))
                Text("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            statusBadge
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 6, height: 6)
            Text(statusText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }

    private var shortcutRow: some View {
        HStack(spacing: 8) {
            shortcutChip(label: "Hold", keys: appState.pushToTalkChord.displayString)
            shortcutChip(label: "Toggle", keys: appState.toggleToTalkChord.displayString)
        }
    }

    private func shortcutChip(label: String, keys: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(keys)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }

    private var quickControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Microphone")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Picker("Microphone", selection: $selectedDeviceID) {
                    if inputDevices.isEmpty {
                        Text("No microphone found").tag(AudioDeviceID(0))
                    } else {
                        ForEach(inputDevices) { device in
                            Text(device.name).tag(device.id)
                        }
                    }
                }
                .labelsHidden()
                .disabled(inputDevices.isEmpty)
                .onChange(of: selectedDeviceID) { _, newDeviceID in
                    guard newDeviceID != 0 else { return }
                    AudioDeviceManager.setSelectedInputDevice(newDeviceID)
                    appState.resetAudioEngine()
                }
            }

            Toggle(
                "Smart cleanup",
                isOn: Binding(
                    get: { appState.cleanupEnabled },
                    set: { appState.setCleanupEnabled($0) }
                )
            )
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(.blueFire)

            Toggle("Pause media while recording", isOn: $appState.pauseMediaWhileRecording)
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(.blueFire)
        }
    }

    private func errorBanner(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                if appState.canReloadAudioInput {
                    Button("Reload Audio") {
                        appState.resetAudioEngine()
                    }
                    .controlSize(.small)
                }
                if error.contains("Input Monitoring") {
                    Button("Open Settings") {
                        PermissionChecker.openInputMonitoringSettings()
                    }
                    .controlSize(.small)
                    Button("Retry") {
                        Task { await appState.startHotkeyMonitor() }
                    }
                    .controlSize(.small)
                } else if error.contains("Accessibility") {
                    Button("Open Settings") {
                        PermissionChecker.openAccessibilitySettings()
                    }
                    .controlSize(.small)
                    Button("Retry") {
                        Task { await appState.startHotkeyMonitor() }
                    }
                    .controlSize(.small)
                } else if error.contains("Microphone") {
                    Button("Open Settings") {
                        PermissionChecker.openMicrophoneSettings()
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.red.opacity(0.08))
        )
    }

    private var footerActions: some View {
        VStack(alignment: .leading, spacing: 2) {
            menuRowButton("Settings...", systemImage: "gearshape") {
                appState.showSettings()
            }

            menuRowButton(
                updaterController.updateAvailable ? "Update Available — Install" : "Check for Updates",
                systemImage: "arrow.triangle.2.circlepath",
                tint: updaterController.updateAvailable ? .blueFire : nil
            ) {
                updaterController.checkForUpdates()
            }

            menuRowButton("Quit", systemImage: "power", shortcut: "⌘Q") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }

    private func menuRowButton(
        _ title: String,
        systemImage: String,
        shortcut: String? = nil,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 12))
                    .foregroundStyle(tint ?? .secondary)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(tint ?? .primary)
                Spacer()
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(MenuRowButtonStyle())
    }

    private func refreshInputDevices() {
        let devices = AudioDeviceManager.listInputDevices()
        inputDevices = devices
        selectedDeviceID = AudioDeviceManager.preferredInputDeviceID(
            inputDevices: { devices }
        ) ?? 0
    }

    private var statusText: String {
        switch appState.status {
        case .ready: "Ready"
        case .loading: "Loading"
        case .recording: "Recording"
        case .transcribing: "Transcribing"
        case .cleaningUp: "Cleaning up"
        case .error: "Error"
        }
    }

    private var statusDotColor: Color {
        switch appState.status {
        case .ready: .green
        case .loading: .blueFire
        case .recording: .red
        case .transcribing, .cleaningUp: .blueFire
        case .error: .yellow
        }
    }
}

private struct MenuRowButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        configuration.isPressed
                            ? Color.blueFire.opacity(0.20)
                            : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .onHover { hovering in
                isHovered = hovering
            }
    }
}
