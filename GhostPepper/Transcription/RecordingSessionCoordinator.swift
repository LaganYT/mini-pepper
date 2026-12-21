@preconcurrency import AVFoundation
import Foundation
import FluidAudio

protocol RecordingTranscriptionSession: AnyObject {
    var allowsBatchFallback: Bool { get }
    var supportsConcurrentFinalization: Bool { get }
    var onPartialTranscript: ((String) -> Void)? { get set }
    func appendAudioChunk(_ samples: [Float])
    func finishTranscription() async -> String?
    func cancel()
}

protocol NemotronStreamSessionBackend: AnyObject {
    var currentText: String { get }
    func step(_ samples: [Float])
    func finish() -> String
}

extension NemotronStreamSessionBackend {
    var currentText: String { "" }
}

final class NemotronRecordingTranscriptionSession: RecordingTranscriptionSession, @unchecked Sendable {
    private let backend: NemotronStreamSessionBackend
    private let stateQueue = DispatchQueue(
        label: "GhostPepper.NemotronRecordingTranscriptionSession.state"
    )

    private var isCancelled = false
    private var isFinishing = false
    private var appendTask: Task<Void, Never>?
    private var partialTranscriptHandler: ((String) -> Void)?
    private var lastEmittedPartial = ""

    let allowsBatchFallback = false
    let supportsConcurrentFinalization = false

    var onPartialTranscript: ((String) -> Void)? {
        get { stateQueue.sync { partialTranscriptHandler } }
        set { stateQueue.sync { partialTranscriptHandler = newValue } }
    }

    init(backend: NemotronStreamSessionBackend) {
        self.backend = backend
    }

    func appendAudioChunk(_ samples: [Float]) {
        guard samples.isEmpty == false else {
            return
        }

        stateQueue.sync {
            guard isCancelled == false, isFinishing == false else {
                return
            }

            let previousTask = appendTask
            appendTask = Task {
                _ = await previousTask?.value

                let canProcess = self.stateQueue.sync {
                    self.isCancelled == false
                }
                guard canProcess else {
                    return
                }

                self.backend.step(samples)
                let currentText = self.backend.currentText
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let handler = self.stateQueue.sync { () -> ((String) -> Void)? in
                    guard self.isCancelled == false,
                          self.isFinishing == false,
                          currentText.isEmpty == false,
                          currentText != self.lastEmittedPartial else {
                        return nil
                    }
                    self.lastEmittedPartial = currentText
                    return self.partialTranscriptHandler
                }
                handler?(currentText)
            }
        }
    }

    func finishTranscription() async -> String? {
        let finishState = stateQueue.sync { () -> (shouldFinish: Bool, pendingTask: Task<Void, Never>?) in
            guard isCancelled == false, isFinishing == false else {
                return (false, nil)
            }

            isFinishing = true
            return (true, appendTask)
        }

        guard finishState.shouldFinish else {
            return nil
        }

        _ = await finishState.pendingTask?.value

        guard stateQueue.sync(execute: { isCancelled == false }) else {
            return nil
        }

        let transcript = backend.finish()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return transcript.isEmpty ? nil : transcript
    }

    func cancel() {
        stateQueue.sync {
            isCancelled = true
            isFinishing = true
        }
    }
}

private final class OrderedChunkProcessor {
    private let queue = DispatchQueue(
        label: "GhostPepper.OrderedChunkProcessor.queue",
        qos: .userInitiated
    )
    private let group = DispatchGroup()

    func enqueue(_ operation: @escaping () -> Void) {
        group.enter()
        queue.async { [group] in
            defer { group.leave() }
            operation()
        }
    }

    func waitForDrain() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [group] in
                group.wait()
                continuation.resume()
            }
        }
    }
}

struct StreamingRecordingHandle: Sendable {
    let appendAudioChunk: @Sendable ([Float]) async -> Void
    let finishTranscription: @Sendable () async throws -> String
    let cancel: @Sendable () async -> Void
    let cleanup: @Sendable () async -> Void
}

final class SlidingWindowRecordingTranscriptionSession: RecordingTranscriptionSession, @unchecked Sendable {
    private static let inputFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    private let handleTask: Task<StreamingRecordingHandle, Error>
    private let fullBufferTranscription: (@Sendable ([Float]) async -> String?)?
    private let stateQueue = DispatchQueue(
        label: "GhostPepper.SlidingWindowRecordingTranscriptionSession.state"
    )

    private var isCancelled = false
    private var isFinishing = false
    private var didCleanup = false
    private var appendTask: Task<Void, Never>?
    private var bufferedSamples: [Float] = []
    private var partialTranscriptHandler: ((String) -> Void)?
    private var lastEmittedPartial = ""
    private let partialForwarder: PartialTranscriptForwarder?

    var allowsBatchFallback: Bool {
        fullBufferTranscription == nil
    }
    let supportsConcurrentFinalization = true

    var onPartialTranscript: ((String) -> Void)? {
        get { stateQueue.sync { partialTranscriptHandler } }
        set { stateQueue.sync { partialTranscriptHandler = newValue } }
    }

    private final class PartialTranscriptForwarder: @unchecked Sendable {
        var target: ((String) -> Void)?
    }

    init(
        fullBufferTranscription: (@Sendable ([Float]) async -> String?)? = nil,
        handleFactory: @escaping @Sendable () async throws -> StreamingRecordingHandle
    ) {
        self.fullBufferTranscription = fullBufferTranscription
        self.partialForwarder = nil
        handleTask = Task {
            try await handleFactory()
        }
    }

    private init(
        fullBufferTranscription: (@Sendable ([Float]) async -> String?)?,
        partialForwarder: PartialTranscriptForwarder,
        handleFactory: @escaping @Sendable () async throws -> StreamingRecordingHandle
    ) {
        self.fullBufferTranscription = fullBufferTranscription
        self.partialForwarder = partialForwarder
        handleTask = Task {
            try await handleFactory()
        }
    }

    convenience init(
        models: AsrModels,
        config: SlidingWindowAsrConfig = .streaming,
        fullBufferTranscription: (@Sendable ([Float]) async -> String?)? = nil
    ) {
        let forwarder = PartialTranscriptForwarder()
        self.init(
            fullBufferTranscription: fullBufferTranscription,
            partialForwarder: forwarder
        ) {
            let manager = SlidingWindowAsrManager(config: config)
            let updates = await manager.transcriptionUpdates
            let updatesTask = Task {
                for await _ in updates {
                    let confirmed = await manager.confirmedTranscript
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let volatile = await manager.volatileTranscript
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let combined = [confirmed, volatile]
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                    if !combined.isEmpty {
                        forwarder.target?(combined)
                    }
                }
            }
            try await manager.start(models: models, source: .microphone)

            return StreamingRecordingHandle(
                appendAudioChunk: { samples in
                    guard let buffer = Self.makePCMBuffer(from: samples) else {
                        return
                    }
                    await manager.streamAudio(buffer)
                },
                finishTranscription: {
                    let text = try await manager.finish()
                    updatesTask.cancel()
                    return text
                },
                cancel: {
                    updatesTask.cancel()
                    await manager.cancel()
                },
                cleanup: {
                    updatesTask.cancel()
                    await manager.cleanup()
                }
            )
        }
        forwarder.target = { [weak self] text in
            self?.emitPartialTranscript(text)
        }
    }

    private func emitPartialTranscript(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let handler = stateQueue.sync { () -> ((String) -> Void)? in
            guard isCancelled == false,
                  isFinishing == false,
                  trimmed.isEmpty == false,
                  trimmed != lastEmittedPartial else {
                return nil
            }
            lastEmittedPartial = trimmed
            return partialTranscriptHandler
        }
        handler?(trimmed)
    }

    func appendAudioChunk(_ samples: [Float]) {
        guard samples.isEmpty == false else {
            return
        }

        let shouldProcess = stateQueue.sync { () -> Bool in
            guard isCancelled == false, isFinishing == false else {
                return false
            }
            bufferedSamples.append(contentsOf: samples)
            let previousTask = appendTask
            appendTask = Task {
                _ = await previousTask?.value
                guard let handle = try? await handleTask.value else {
                    return
                }
                await handle.appendAudioChunk(samples)
            }
            return true
        }

        guard shouldProcess else {
            return
        }
    }

    func finishTranscription() async -> String? {
        let shouldFinish = stateQueue.sync { () -> Bool in
            guard isCancelled == false else {
                return false
            }

            isFinishing = true
            return true
        }

        guard shouldFinish else {
            return nil
        }

        await waitForPendingAppends()

        guard let handle = try? await handleTask.value else {
            return nil
        }

        let fullBuffer = stateQueue.sync { () -> [Float] in
            let fullBuffer = bufferedSamples
            bufferedSamples = []
            return fullBuffer
        }
        let streamedTranscriptTask = Task<String?, Never> {
            let transcript = try? await handle.finishTranscription()
            return transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let batchTranscriptTask = fullBufferTranscription.map { fullBufferTranscription in
            Task<String?, Never> {
                await fullBufferTranscription(fullBuffer)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let batchTranscript = await batchTranscriptTask?.value
        let streamedTranscript = await streamedTranscriptTask.value
        await cleanupIfNeeded(using: handle)

        if batchTranscriptTask != nil {
            guard let batchTranscript, batchTranscript.isEmpty == false else {
                return nil
            }

            return batchTranscript
        }

        guard let streamedTranscript, streamedTranscript.isEmpty == false else {
            return nil
        }

        return streamedTranscript
    }

    func cancel() {
        let shouldCancel = stateQueue.sync { () -> Bool in
            let shouldCancel = isCancelled == false
            isCancelled = true
            isFinishing = true
            bufferedSamples = []
            return shouldCancel
        }

        guard shouldCancel else {
            return
        }

        Task {
            let pendingTask = stateQueue.sync { appendTask }
            _ = await pendingTask?.value
            guard let handle = try? await handleTask.value else {
                return
            }

            await handle.cancel()
            await self.cleanupIfNeeded(using: handle)
        }
    }

    private func waitForPendingAppends() async {
        let pendingTask = stateQueue.sync { appendTask }
        _ = await pendingTask?.value
    }

    private func cleanupIfNeeded(using handle: StreamingRecordingHandle) async {
        let shouldCleanup = stateQueue.sync { () -> Bool in
            guard didCleanup == false else {
                return false
            }

            didCleanup = true
            return true
        }

        guard shouldCleanup else {
            return
        }

        await handle.cleanup()
    }

    private static func makePCMBuffer(from samples: [Float]) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: inputFormat,
            frameCapacity: AVAudioFrameCount(samples.count)
        ) else {
            return nil
        }

        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let channelData = buffer.floatChannelData?.pointee {
            samples.withUnsafeBufferPointer { source in
                if let baseAddress = source.baseAddress {
                    channelData.update(from: baseAddress, count: samples.count)
                }
            }
        }

        return buffer
    }
}

@available(macOS 15, iOS 18, *)
final class QwenRecordingTranscriptionSession: RecordingTranscriptionSession, @unchecked Sendable {
    private static let streamingConfig = Qwen3StreamingConfig(
        minAudioSeconds: 0.5,
        chunkSeconds: 0.5,
        maxAudioSeconds: 30.0,
        language: nil
    )

    private let streamingManager: Qwen3StreamingManager
    private let stateQueue = DispatchQueue(
        label: "GhostPepper.QwenRecordingTranscriptionSession.state"
    )

    private var latestTranscript: String?
    private var isCancelled = false
    private var isFinishing = false
    private var appendTask: Task<Void, Never>?
    private var partialTranscriptHandler: ((String) -> Void)?
    private var lastEmittedPartial = ""

    let allowsBatchFallback = false
    let supportsConcurrentFinalization = false

    var onPartialTranscript: ((String) -> Void)? {
        get { stateQueue.sync { partialTranscriptHandler } }
        set { stateQueue.sync { partialTranscriptHandler = newValue } }
    }

    init(asrManager: Qwen3AsrManager) {
        streamingManager = Qwen3StreamingManager(
            asrManager: asrManager,
            config: Self.streamingConfig
        )
    }

    func appendAudioChunk(_ samples: [Float]) {
        guard samples.isEmpty == false else {
            return
        }

        let shouldProcess = stateQueue.sync { () -> Bool in
            guard isCancelled == false, isFinishing == false else {
                return false
            }

            let previousTask = appendTask
            appendTask = Task {
                _ = await previousTask?.value

                let canProcess = stateQueue.sync { () -> Bool in
                    isCancelled == false
                }
                guard canProcess else {
                    return
                }

                let transcript = try? await streamingManager.addAudio(samples)?
                    .transcript
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                let partialToEmit = stateQueue.sync { () -> (String, ((String) -> Void)?)? in
                    guard self.isCancelled == false else {
                        return nil
                    }

                    if let transcript, transcript.isEmpty == false {
                        self.latestTranscript = transcript
                        if self.isFinishing == false, transcript != self.lastEmittedPartial {
                            self.lastEmittedPartial = transcript
                            return (transcript, self.partialTranscriptHandler)
                        }
                    }
                    return nil
                }
                if let (text, handler) = partialToEmit {
                    handler?(text)
                }
            }
            return true
        }

        guard shouldProcess else {
            return
        }
    }

    func finishTranscription() async -> String? {
        let shouldFinish = stateQueue.sync { () -> Bool in
            guard isCancelled == false else {
                return false
            }

            isFinishing = true
            return true
        }

        guard shouldFinish else {
            return nil
        }

        let pendingTask = stateQueue.sync { appendTask }
        _ = await pendingTask?.value

        let finalTranscript = try? await streamingManager.finish()
            .transcript
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return stateQueue.sync {
            if let finalTranscript, finalTranscript.isEmpty == false {
                latestTranscript = finalTranscript
            }

            guard let latestTranscript, latestTranscript.isEmpty == false else {
                return nil
            }

            return latestTranscript
        }
    }

    func cancel() {
        let pendingTask = stateQueue.sync { () -> Task<Void, Never>? in
            let shouldReset = isCancelled == false
            isCancelled = true
            isFinishing = true
            latestTranscript = nil
            return shouldReset ? appendTask : nil
        }

        guard let pendingTask else {
            return
        }

        Task {
            _ = await pendingTask.value
            await streamingManager.reset()
        }
    }
}

final class ChunkedRecordingTranscriptionSession: RecordingTranscriptionSession, @unchecked Sendable {
    private let chunkSizeSamples: Int
    private let shiftSamples: Int
    private let transcribeChunk: @Sendable ([Float]) async -> String?
    private let stateQueue = DispatchQueue(
        label: "GhostPepper.ChunkedRecordingTranscriptionSession.state"
    )
    private let group = DispatchGroup()
    private let tailWordCount = 10

    private var bufferedSamples: [Float] = []
    private var previousTail = ""
    private var transcriptSegments: [String] = []
    private var pendingChunkTranscripts: [Int: String] = [:]
    private var nextEnqueuedChunkIndex = 0
    private var nextTranscriptChunkIndex = 0
    private var isCancelled = false
    private var isFinishing = false
    private var partialTranscriptHandler: ((String) -> Void)?
    private var lastEmittedPartial = ""

    let allowsBatchFallback = true
    let supportsConcurrentFinalization = false

    var onPartialTranscript: ((String) -> Void)? {
        get { stateQueue.sync { partialTranscriptHandler } }
        set { stateQueue.sync { partialTranscriptHandler = newValue } }
    }

    init(
        chunkSizeSamples: Int = 17_920,
        shiftSamples: Int = 8_960,
        transcribeChunk: @escaping @Sendable ([Float]) async -> String?
    ) {
        self.chunkSizeSamples = chunkSizeSamples
        self.shiftSamples = shiftSamples
        self.transcribeChunk = transcribeChunk
    }

    func appendAudioChunk(_ samples: [Float]) {
        guard samples.isEmpty == false else {
            return
        }

        let chunks = stateQueue.sync { () -> [[Float]] in
            guard isCancelled == false, isFinishing == false else {
                return []
            }

            bufferedSamples.append(contentsOf: samples)
            return drainReadyChunks()
        }

        chunks.forEach(enqueueChunk)
    }

    func finishTranscription() async -> String? {
        let finalChunk = stateQueue.sync { () -> [Float]? in
            guard isCancelled == false else {
                return nil
            }

            isFinishing = true
            guard bufferedSamples.isEmpty == false else {
                return nil
            }

            let chunk = bufferedSamples
            bufferedSamples = []
            return chunk
        }

        if let finalChunk {
            enqueueChunk(finalChunk)
        }

        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [group] in
                group.wait()
                continuation.resume()
            }
        }

        return stateQueue.sync {
            guard isCancelled == false else {
                return nil
            }

            let transcript = transcriptSegments.joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return transcript.isEmpty ? nil : transcript
        }
    }

    func cancel() {
        stateQueue.sync {
            isCancelled = true
            isFinishing = true
            bufferedSamples = []
            transcriptSegments = []
            pendingChunkTranscripts = [:]
            nextEnqueuedChunkIndex = 0
            nextTranscriptChunkIndex = 0
            previousTail = ""
        }
    }

    private func drainReadyChunks() -> [[Float]] {
        var drainedChunks: [[Float]] = []

        while bufferedSamples.count >= chunkSizeSamples {
            drainedChunks.append(Array(bufferedSamples.prefix(chunkSizeSamples)))
            let samplesToRemove = min(shiftSamples, bufferedSamples.count)
            bufferedSamples.removeFirst(samplesToRemove)
        }

        return drainedChunks
    }

    private func enqueueChunk(_ chunk: [Float]) {
        let chunkIndex = stateQueue.sync { () -> Int in
            let chunkIndex = nextEnqueuedChunkIndex
            nextEnqueuedChunkIndex += 1
            return chunkIndex
        }
        group.enter()

        Task {
            let transcript = await transcribeChunk(chunk)
            stateQueue.async {
                defer { self.group.leave() }
                self.storeCompletedTranscript(transcript, for: chunkIndex)
            }
        }
    }

    private func storeCompletedTranscript(_ transcript: String?, for chunkIndex: Int) {
        guard isCancelled == false else {
            return
        }

        pendingChunkTranscripts[chunkIndex] = transcript?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let partialToEmit = flushCompletedTranscripts(),
           isFinishing == false,
           partialToEmit.isEmpty == false,
           partialToEmit != lastEmittedPartial {
            lastEmittedPartial = partialToEmit
            let handler = partialTranscriptHandler
            DispatchQueue.global(qos: .userInitiated).async {
                handler?(partialToEmit)
            }
        }
    }

    private func flushCompletedTranscripts() -> String? {
        var didAppend = false
        while let cleaned = pendingChunkTranscripts.removeValue(forKey: nextTranscriptChunkIndex) {
            nextTranscriptChunkIndex += 1

            guard cleaned.isEmpty == false else {
                continue
            }

            let deduplicated = deduplicateOverlap(previous: previousTail, current: cleaned)
            guard deduplicated.isEmpty == false else {
                continue
            }

            transcriptSegments.append(deduplicated)
            didAppend = true
            previousTail = deduplicated
                .split(separator: " ")
                .suffix(tailWordCount)
                .joined(separator: " ")
        }

        guard didAppend else {
            return nil
        }

        let transcript = transcriptSegments.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return transcript.isEmpty ? nil : transcript
    }

    private func deduplicateOverlap(previous: String, current: String) -> String {
        guard previous.isEmpty == false else {
            return current
        }

        let previousWords = previous.lowercased().split(separator: " ")
        let currentWords = current.split(separator: " ")
        let currentWordsLower = currentWords.map { $0.lowercased() }
        let maxOverlap = min(previousWords.count, currentWordsLower.count, 8)

        for overlapLength in stride(from: maxOverlap, through: 1, by: -1) {
            let previousTail = previousWords.suffix(overlapLength)
            let currentHead = currentWordsLower.prefix(overlapLength)

            if Array(previousTail) == Array(currentHead).map({ Substring($0) }) {
                return currentWords.dropFirst(overlapLength).joined(separator: " ")
            }
        }

        return current
    }
}

/// Streams single-flight rolling preview transcripts during recording, then
/// transcribes the full accumulated buffer once on finish so final accuracy
/// matches batch mode.
final class RollingPreviewRecordingTranscriptionSession: RecordingTranscriptionSession, @unchecked Sendable {
    private let minimumPreviewSamples: Int
    private let previewIntervalSamples: Int
    private let maxPreviewWindowSamples: Int
    private let transcribePreview: @Sendable ([Float]) async -> String?
    private let transcribeFinal: @Sendable ([Float]) async -> String?
    private let stateQueue = DispatchQueue(
        label: "GhostPepper.RollingPreviewRecordingTranscriptionSession.state"
    )

    private var bufferedSamples: [Float] = []
    private var samplesSinceLastPreview = 0
    private var isPreviewInFlight = false
    private var previewTask: Task<Void, Never>?
    private var isCancelled = false
    private var isFinishing = false
    private var partialTranscriptHandler: ((String) -> Void)?
    private var lastEmittedPartial = ""

    let allowsBatchFallback = false
    let supportsConcurrentFinalization = false

    var onPartialTranscript: ((String) -> Void)? {
        get { stateQueue.sync { partialTranscriptHandler } }
        set { stateQueue.sync { partialTranscriptHandler = newValue } }
    }

    init(
        minimumPreviewSamples: Int = 8_000,
        previewIntervalSamples: Int = 8_000,
        maxPreviewWindowSamples: Int = 16_000 * 20,
        transcribePreview: @escaping @Sendable ([Float]) async -> String?,
        transcribeFinal: @escaping @Sendable ([Float]) async -> String?
    ) {
        self.minimumPreviewSamples = minimumPreviewSamples
        self.previewIntervalSamples = previewIntervalSamples
        self.maxPreviewWindowSamples = maxPreviewWindowSamples
        self.transcribePreview = transcribePreview
        self.transcribeFinal = transcribeFinal
    }

    func appendAudioChunk(_ samples: [Float]) {
        guard samples.isEmpty == false else {
            return
        }

        stateQueue.sync {
            guard isCancelled == false, isFinishing == false else {
                return
            }

            bufferedSamples.append(contentsOf: samples)
            samplesSinceLastPreview += samples.count

            guard isPreviewInFlight == false,
                  bufferedSamples.count >= minimumPreviewSamples,
                  samplesSinceLastPreview >= previewIntervalSamples else {
                return
            }

            samplesSinceLastPreview = 0
            isPreviewInFlight = true
            let previewWindow: [Float]
            if bufferedSamples.count > maxPreviewWindowSamples {
                previewWindow = Array(bufferedSamples.suffix(maxPreviewWindowSamples))
            } else {
                previewWindow = bufferedSamples
            }

            previewTask = Task { [weak self] in
                guard let self else { return }
                let transcript = await self.transcribePreview(previewWindow)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                let partialToEmit = self.stateQueue.sync { () -> (String, ((String) -> Void)?)? in
                    self.isPreviewInFlight = false
                    self.previewTask = nil

                    guard self.isCancelled == false,
                          self.isFinishing == false,
                          let transcript,
                          transcript.isEmpty == false,
                          transcript != self.lastEmittedPartial else {
                        return nil
                    }

                    self.lastEmittedPartial = transcript
                    return (transcript, self.partialTranscriptHandler)
                }

                if let (text, handler) = partialToEmit {
                    handler?(text)
                }
            }
        }
    }

    func finishTranscription() async -> String? {
        let state = stateQueue.sync { () -> (shouldFinish: Bool, inFlightPreview: Task<Void, Never>?) in
            guard isCancelled == false, isFinishing == false else {
                return (false, nil)
            }
            isFinishing = true
            return (true, previewTask)
        }

        guard state.shouldFinish else {
            return nil
        }

        _ = await state.inFlightPreview?.value

        let fullBuffer = stateQueue.sync { () -> [Float]? in
            guard isCancelled == false else {
                return nil
            }
            let buffer = bufferedSamples
            bufferedSamples = []
            return buffer
        }

        guard let fullBuffer, fullBuffer.isEmpty == false else {
            return nil
        }

        let finalTranscript = await transcribeFinal(fullBuffer)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard stateQueue.sync(execute: { isCancelled == false }) else {
            return nil
        }

        return finalTranscript?.isEmpty == false ? finalTranscript : nil
    }

    func cancel() {
        let taskToCancel = stateQueue.sync { () -> Task<Void, Never>? in
            isCancelled = true
            isFinishing = true
            bufferedSamples = []
            samplesSinceLastPreview = 0
            isPreviewInFlight = false
            let task = previewTask
            previewTask = nil
            return task
        }
        taskToCancel?.cancel()
    }
}

final class RecordingSessionCoordinator {
    typealias FinalizationResult = (filteredTranscript: String?, summary: DiarizationSummary)

    private let appendAudioChunkHandler: ([Float]) -> Void
    private let finishHandler: (() async -> FinalizationResult)?
    private let finishWithSpansHandler: (([DiarizationSummary.Span]) async -> FinalizationResult)?

    private(set) var filteredTranscript: String?

    init(session: FluidAudioSpeechSession) {
        appendAudioChunkHandler = session.appendAudioChunk
        finishHandler = nil
        finishWithSpansHandler = { spans in
            let result = await session.finalize(spans: spans)
            return (filteredTranscript: result.filteredTranscript, summary: result.summary)
        }
    }

    init(
        session: FluidAudioSpeechSession,
        processAudioChunk: @escaping ([Float]) -> Void,
        finish: @escaping () -> [DiarizationSummary.Span],
        cleanup: @escaping () -> Void = {}
    ) {
        let processor = OrderedChunkProcessor()
        appendAudioChunkHandler = { samples in
            session.appendAudioChunk(samples)
            processor.enqueue {
                processAudioChunk(samples)
            }
        }
        finishHandler = {
            await processor.waitForDrain()
            let result = await session.finalize(spans: finish())
            cleanup()
            return (filteredTranscript: result.filteredTranscript, summary: result.summary)
        }
        finishWithSpansHandler = nil
    }

    init(
        appendAudioChunk: @escaping ([Float]) -> Void,
        finish: @escaping () async -> FinalizationResult
    ) {
        appendAudioChunkHandler = appendAudioChunk
        finishHandler = finish
        finishWithSpansHandler = nil
    }

    func appendAudioChunk(_ samples: [Float]) {
        appendAudioChunkHandler(samples)
    }

    func finish() async -> DiarizationSummary {
        let result = await finishResult()
        return result.summary
    }

    func finishResult() async -> FinalizationResult {
        guard let finishHandler else {
            return (
                filteredTranscript: nil,
                summary: DiarizationSummary(
                    spans: [],
                    mergedKeptSpans: [],
                    targetSpeakerID: nil,
                    targetSpeakerDuration: 0,
                    keptAudioDuration: 0,
                    usedFallback: true,
                    fallbackReason: .noUsableSpeakerSpans
                )
            )
        }

        let result = await finishHandler()
        filteredTranscript = result.filteredTranscript
        return result
    }

    func finish(spans: [DiarizationSummary.Span]) async -> DiarizationSummary {
        let result = await finishResult(spans: spans)
        return result.summary
    }

    func finishResult(spans: [DiarizationSummary.Span]) async -> FinalizationResult {
        guard let finishWithSpansHandler else {
            return await finishResult()
        }

        let result = await finishWithSpansHandler(spans)
        filteredTranscript = result.filteredTranscript
        return result
    }
}
