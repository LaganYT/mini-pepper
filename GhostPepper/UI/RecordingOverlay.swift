import SwiftUI
import AppKit
import Combine

enum OverlayMessage: Equatable {
    case recording
    case modelLoading
    case cleaningUp
    case transcribing
    case clipboardFallback(appName: String?)
    case noSoundDetected
    case learnedCorrection(MisheardReplacement)

    var primaryText: String {
        switch self {
        case .recording:
            return "Recording..."
        case .modelLoading:
            return "Loading models..."
        case .cleaningUp:
            return "Cleaning up..."
        case .transcribing:
            return "Transcribing..."
        case .clipboardFallback:
            return "Copied to clipboard"
        case .noSoundDetected:
            return "No sound detected"
        case .learnedCorrection:
            return "Learned correction"
        }
    }

    var secondaryText: String? {
        switch self {
        case .clipboardFallback:
            return "⌘V to paste"
        case .noSoundDetected:
            return "Check your mic in Settings → Recording"
        case .learnedCorrection(let replacement):
            return "\(replacement.wrong) -> \(replacement.right)"
        default:
            return nil
        }
    }
}

@MainActor
final class RecordingOverlayModel: ObservableObject {
    static let barCount = 16

    @Published var message: OverlayMessage = .recording
    @Published var isVisible: Bool = false
    @Published var barLevels: [CGFloat] = Array(repeating: 0.08, count: barCount)
    @Published var recordingStartedAt: Date?

    private var smoothedLevel: Float = 0

    func update(message: OverlayMessage) {
        let wasRecording = self.message == .recording && isVisible
        self.message = message

        if message == .recording {
            if !wasRecording {
                recordingStartedAt = Date()
                smoothedLevel = 0
                barLevels = Array(repeating: 0.08, count: Self.barCount)
            }
        } else {
            recordingStartedAt = nil
        }
    }

    func pushAudioLevel(_ rawLevel: Float) {
        guard message == .recording else { return }

        let clamped = max(0, min(1, rawLevel))
        // Fast attack on voice onset, smoother release on silence.
        if clamped > smoothedLevel {
            smoothedLevel = smoothedLevel * 0.35 + clamped * 0.65
        } else {
            smoothedLevel = smoothedLevel * 0.72 + clamped * 0.28
        }

        // Shift the history outward slightly with a live center-weighted wave so
        // speech produces an organic rolling silhouette instead of flat bars.
        var next = barLevels
        let mid = Self.barCount / 2
        let centerValue = CGFloat(max(0.08, smoothedLevel))

        for i in 0..<(mid - 1) {
            next[i] = max(0.08, next[i + 1] * 0.94)
        }
        for i in stride(from: Self.barCount - 1, to: mid, by: -1) {
            next[i] = max(0.08, next[i - 1] * 0.94)
        }

        let jitter = CGFloat(Float.random(in: 0.88...1.0))
        next[mid - 1] = min(1.0, centerValue * jitter)
        next[mid] = min(1.0, centerValue * (0.92 + (1.0 - jitter) * 0.5))

        barLevels = next
    }
}

@MainActor
final class RecordingOverlayController {
    private var panel: NSPanel?
    private var hostingView: NSHostingView<OverlayPillView>?
    private var dismissWorkItem: DispatchWorkItem?
    private var hidePanelWorkItem: DispatchWorkItem?
    private var currentMessage: OverlayMessage?
    private let model = RecordingOverlayModel()

    var onNoSoundSettingsTapped: (() -> Void)?
    var onAlwaysAllowPaste: (() -> Void)?

    func show(message: OverlayMessage = .recording) {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        hidePanelWorkItem?.cancel()
        hidePanelWorkItem = nil

        let size = panelSize(for: message)
        model.update(message: message)

        if let hostingView = hostingView, let panel = panel {
            hostingView.rootView = makePillView()
            panel.ignoresMouseEvents = !isInteractive(message)
            resizeAndPosition(panel: panel, hostingView: hostingView, size: size)
            panel.orderFrontRegardless()
            currentMessage = message
            withAnimation(showAnimation) {
                model.isVisible = true
            }
            scheduleDismissIfNeeded(for: message)
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hasShadow = true
        panel.ignoresMouseEvents = !isInteractive(message)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        let hosting = NSHostingView(rootView: makePillView())
        hosting.sizingOptions = []
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)

        let contentViewController = NSViewController()
        contentViewController.view = container
        panel.contentViewController = contentViewController

        self.hostingView = hosting
        self.panel = panel
        currentMessage = message

        resizeAndPosition(panel: panel, hostingView: hosting, size: size)
        panel.orderFrontRegardless()

        withAnimation(showAnimation) {
            model.isVisible = true
        }
        scheduleDismissIfNeeded(for: message)
    }

    func updateAudioLevel(_ level: Float) {
        guard currentMessage == .recording else { return }
        model.pushAudioLevel(level)
    }

    func dismiss() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        hidePanelWorkItem?.cancel()
        hidePanelWorkItem = nil

        guard let panel = panel else {
            currentMessage = nil
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            model.isVisible = false
            panel.orderOut(nil)
            self.panel = nil
            self.hostingView = nil
            currentMessage = nil
            return
        }

        withAnimation(.easeOut(duration: 0.16)) {
            model.isVisible = false
        }

        let capturedPanel = panel
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard !self.model.isVisible else { return }
            capturedPanel.orderOut(nil)
            if self.panel === capturedPanel {
                self.panel = nil
                self.hostingView = nil
                self.currentMessage = nil
            }
        }
        hidePanelWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: workItem)
    }

    func dismiss(ifShowing message: OverlayMessage) {
        guard currentMessage == message else {
            return
        }
        dismiss()
    }

    private var showAnimation: Animation {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            return .linear(duration: 0.08)
        }
        return .spring(response: 0.28, dampingFraction: 0.78)
    }

    private func resizeAndPosition(panel: NSPanel, hostingView: NSHostingView<OverlayPillView>, size: NSSize) {
        panel.setContentSize(size)
        panel.contentViewController?.view.frame = NSRect(origin: .zero, size: size)
        hostingView.frame = NSRect(origin: .zero, size: size)
        position(panel: panel)
    }

    private func position(panel: NSPanel) {
        let mouseLocation = NSEvent.mouseLocation
        let activeScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) ?? NSScreen.main
        if let screen = activeScreen {
            let screenFrame = screen.visibleFrame
            let x = screenFrame.midX - panel.frame.width / 2
            let y = screenFrame.minY + 32
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
    }

    private func panelSize(for message: OverlayMessage) -> NSSize {
        switch message {
        case .recording:
            return NSSize(width: 260, height: 78)
        case .clipboardFallback:
            return NSSize(width: 520, height: 112)
        case .learnedCorrection, .noSoundDetected:
            return NSSize(width: 420, height: 92)
        case .modelLoading, .cleaningUp, .transcribing:
            return NSSize(width: 240, height: 76)
        }
    }

    private func isInteractive(_ message: OverlayMessage) -> Bool {
        if case .clipboardFallback = message { return true }
        return message == .noSoundDetected
    }

    private func makePillView() -> OverlayPillView {
        OverlayPillView(
            model: model,
            onTap: { [weak self] in
                guard self?.currentMessage == .noSoundDetected else { return }
                self?.onNoSoundSettingsTapped?()
            },
            onAlwaysAllowPaste: { [weak self] in
                self?.onAlwaysAllowPaste?()
            }
        )
    }

    private func scheduleDismissIfNeeded(for message: OverlayMessage) {
        switch message {
        case .clipboardFallback, .learnedCorrection, .noSoundDetected:
            let delay: TimeInterval
            if case .clipboardFallback = message {
                delay = 8
            } else {
                delay = message == .noSoundDetected ? 5 : 3
            }
            let workItem = DispatchWorkItem { [weak self] in
                self?.dismiss()
            }
            dismissWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        default:
            return
        }
    }
}

struct OverlayPillView: View {
    @ObservedObject var model: RecordingOverlayModel
    var onTap: (() -> Void)?
    var onAlwaysAllowPaste: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    private let accentBlue = Color.blueFire
    private let accentHot = Color.blueFireHot
    private let accentDeep = Color.blueFireDeep

    var body: some View {
        pillContent
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background {
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                    .environment(\.colorScheme, .dark)
                    .overlay(
                        Capsule(style: .continuous)
                            .fill(Color(red: 0.02, green: 0.04, blue: 0.10).opacity(0.66))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        accentHot.opacity(model.message == .recording ? 0.36 : 0.18),
                                        accentDeep.opacity(model.message == .recording ? 0.42 : 0.16)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1
                            )
                    )
            }
            .shadow(color: model.message == .recording ? accentDeep.opacity(0.32) : Color.black.opacity(0.32), radius: 14, x: 0, y: 6)
            .opacity(model.isVisible ? 1 : 0)
            .scaleEffect(model.isVisible || reduceMotion ? 1.0 : 0.88)
            .offset(y: model.isVisible || reduceMotion ? 0 : 10)
            .onAppear {
                isPulsing = true
            }
            .onTapGesture {
                onTap?()
            }
            .padding(12)
    }

    @ViewBuilder
    private var pillContent: some View {
        switch model.message {
        case .recording:
            HStack(spacing: 12) {
                Circle()
                    .fill(Color(red: 1.0, green: 0.27, blue: 0.23))
                    .frame(width: 8, height: 8)
                    .shadow(color: Color.red.opacity(0.6), radius: isPulsing ? 4 : 1)
                    .opacity(isPulsing ? 0.55 : 1.0)
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 0.7).repeatForever(autoreverses: true),
                        value: isPulsing
                    )

                WaveformBarsView(levels: model.barLevels)
                    .frame(width: 112, height: 22)

                if let startedAt = model.recordingStartedAt {
                    RecordingTimerView(startDate: startedAt)
                }
            }

        case .modelLoading:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(accentBlue)
                    .colorScheme(.dark)
                Text(model.message.primaryText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }

        case .transcribing, .cleaningUp:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(accentBlue)
                    .colorScheme(.dark)
                Text(model.message.primaryText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }

        case .learnedCorrection:
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.green)

                VStack(alignment: .leading, spacing: 2) {
                    Text(model.message.primaryText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    if let secondaryText = model.message.secondaryText {
                        Text(secondaryText)
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }
                }
            }

        case .noSoundDetected:
            HStack(spacing: 10) {
                Image(systemName: "mic.slash.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accentBlue)

                VStack(alignment: .leading, spacing: 2) {
                    Text(model.message.primaryText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    if let secondaryText = model.message.secondaryText {
                        Text(secondaryText)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1)
                    }
                }
            }

        case .clipboardFallback(let appName):
            HStack(spacing: 10) {
                Image(systemName: "doc.on.clipboard.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accentBlue)

                VStack(alignment: .leading, spacing: 2) {
                    Text(model.message.primaryText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    if let secondaryText = model.message.secondaryText {
                        Text(secondaryText)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1)
                    }
                }

                if let appName {
                    Spacer(minLength: 6)
                    Button("Always allow in \(appName)") {
                        onAlwaysAllowPaste?()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accentBlue)
                    .controlSize(.small)
                }
            }
        }
    }
}

private struct WaveformBarsView: View {
    let levels: [CGFloat]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                let distanceFromCenter = abs(CGFloat(index) - CGFloat(levels.count - 1) / 2.0) / CGFloat(levels.count / 2)
                let envelope = max(0.35, 1.0 - distanceFromCenter * 0.55)
                let height = max(3, min(22, level * 22 * envelope))
                let isActive = level > 0.14

                Capsule(style: .continuous)
                    .fill(
                        isActive
                            ? LinearGradient(
                                colors: [
                                    Color.blueFireHot.opacity(0.75 + 0.25 * Double(level)),
                                    Color.blueFire.opacity(0.75 + 0.25 * Double(level)),
                                    Color.blueFireDeep.opacity(0.8)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            : LinearGradient(
                                colors: [Color.white.opacity(0.30), Color.blueFire.opacity(0.22)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
                    .frame(width: 3, height: height)
                    .animation(.easeOut(duration: 0.08), value: height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

private struct RecordingTimerView: View {
    let startDate: Date

    var body: some View {
        TimelineView(.periodic(from: startDate, by: 0.5)) { context in
            let elapsed = max(0, Int(context.date.timeIntervalSince(startDate)))
            let minutes = elapsed / 60
            let seconds = elapsed % 60
            Text(String(format: "%d:%02d", minutes, seconds))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.8))
                .frame(minWidth: 30, alignment: .trailing)
        }
    }
}
