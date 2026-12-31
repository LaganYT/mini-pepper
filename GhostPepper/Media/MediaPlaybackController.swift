import Foundation
import Darwin

/// Pauses system media playback during recording and resumes it afterward,
/// but only if something was playing when the recording started.
/// Uses the private MediaRemote framework. Gracefully degrades if unavailable.
@MainActor
final class MediaPlaybackController {
    enum Command: UInt32 {
        case play = 0
        case pause = 1
    }

    private let enabled: () -> Bool
    private let isPlaying: @Sendable () async -> Bool
    private let send: (Command) -> Void

    /// Pauses for the current recording. Yields whether media was playing beforehand.
    private var pauseTask: Task<Bool, Never>?

    init(
        enabled: @escaping () -> Bool,
        isPlaying: @escaping @Sendable () async -> Bool = { await MediaPlaybackController.systemIsPlaying() },
        send: @escaping (Command) -> Void = MediaPlaybackController.makeSystemSender()
    ) {
        self.enabled = enabled
        self.isPlaying = isPlaying
        self.send = send
    }

    /// Pause media if currently playing. Call before recording starts.
    /// Returns immediately so that checking the playback state never delays the microphone.
    @discardableResult
    func pauseIfPlaying() -> Task<Bool, Never>? {
        guard enabled() else { return nil }

        let isPlaying = isPlaying
        let send = send
        let task = Task {
            // Read the state first: after the pause it would always be "not playing".
            let wasPlaying = await isPlaying()
            send(.pause)
            return wasPlaying
        }
        pauseTask = task
        return task
    }

    /// Resume media that `pauseIfPlaying` interrupted. Call when recording ends.
    /// Sending play when nothing was playing would launch Apple Music, so it is
    /// only sent when playback was confirmed.
    @discardableResult
    func resumeIfPaused() -> Task<Void, Never>? {
        guard let pauseTask else { return nil }
        self.pauseTask = nil

        let send = send
        return Task {
            if await pauseTask.value {
                send(.play)
            }
        }
    }

    private nonisolated static func makeSystemSender() -> (Command) -> Void {
        typealias SendCommandFunc = @convention(c) (UInt32, UnsafeRawPointer?) -> Bool

        // The framework stays loaded for the life of the process.
        guard let handle = dlopen(
            "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",
            RTLD_NOW
        ), let symbol = dlsym(handle, "MRMediaRemoteSendCommand") else {
            return { _ in }
        }

        let sendCommand = unsafeBitCast(symbol, to: SendCommandFunc.self)
        return { _ = sendCommand($0.rawValue, nil) }
    }

    /// Since macOS 15.4, MediaRemote only reports playback state to Apple's own
    /// processes, so the query runs inside `osascript`. Any failure reads as
    /// "not playing", which leaves media paused rather than starting it.
    nonisolated static func systemIsPlaying() async -> Bool {
        let script = """
        ObjC.import("Foundation");
        $.NSBundle.bundleWithPath("/System/Library/PrivateFrameworks/MediaRemote.framework/").load;
        $.NSClassFromString("MRNowPlayingRequest").localIsPlaying;
        """

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let output = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-l", "JavaScript", "-e", script]
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: false)
                    return
                }

                let timeout = DispatchWorkItem { process.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 1, execute: timeout)
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timeout.cancel()

                let result = String(decoding: data, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: result == "true")
            }
        }
    }
}
