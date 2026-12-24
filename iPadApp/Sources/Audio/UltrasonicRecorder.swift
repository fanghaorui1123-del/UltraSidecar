import Combine
import Foundation

#if os(iOS)
import AVFoundation
#endif

public struct CapturedAudio: Sendable {
    public let samples: [Float]
    public let sampleRate: Double

    public var durationSeconds: TimeInterval {
        guard sampleRate > 0 else { return 0 }
        return Double(samples.count) / sampleRate
    }
}

public enum UltrasonicRecorderError: Error, LocalizedError, Sendable {
    case unsupportedPlatform
    case microphonePermissionDenied
    case invalidInputFormat
    case alreadyRecording
    case notRecording
    case audioSessionError(String)
    case engineStartError(String)
    case emptyCapture

    public var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "超声录音仅支持 iPadOS / iOS 设备"
        case .microphonePermissionDenied:
            return "未授予麦克风权限，请在系统设置中允许访问"
        case .invalidInputFormat:
            return "无法获取有效的麦克风输入格式"
        case .alreadyRecording:
            return "当前正在录音中"
        case .notRecording:
            return "当前没有进行中的录音"
        case .audioSessionError(let message):
            return "音频会话配置失败：\(message)"
        case .engineStartError(let message):
            return "音频引擎启动失败：\(message)"
        case .emptyCapture:
            return "未采集到有效音频样本"
        }
    }
}

/// Thread-safe accumulator used between the CoreAudio tap callback and Swift concurrency.
private final class PCMBufferAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private let targetCount: Int
    private var detectedSampleRate: Double = 0
    private var captureCompleted = false
    private var completionDelivered = false
    private var onComplete: (@Sendable ([Float]) -> Void)?

    init(targetCount: Int) {
        self.targetCount = max(1, targetCount)
        self.samples.reserveCapacity(self.targetCount)
    }

    var observedSampleRate: Double {
        lock.lock()
        let rate = detectedSampleRate
        lock.unlock()
        return rate
    }

    func setCompletion(_ handler: @escaping @Sendable ([Float]) -> Void) {
        var immediateResult: [Float]?
        lock.lock()
        if !completionDelivered && (captureCompleted || samples.count >= targetCount) {
            captureCompleted = true
            completionDelivered = true
            onComplete = nil
            immediateResult = Array(samples.prefix(targetCount))
        } else if !completionDelivered {
            onComplete = handler
        }
        lock.unlock()
        if let immediateResult {
            handler(immediateResult)
        }
    }

    func append(contentsOf newSamples: [Float], sampleRate: Double = 0) {
        var callback: (@Sendable ([Float]) -> Void)?
        var result: [Float]?

        lock.lock()
        if sampleRate > 0 && detectedSampleRate == 0 {
            detectedSampleRate = sampleRate
        }
        if !captureCompleted {
            let remaining = targetCount - samples.count
            if remaining > 0 {
                samples.append(contentsOf: newSamples.prefix(remaining))
            }
            if samples.count >= targetCount {
                captureCompleted = true
                if !completionDelivered, let handler = onComplete {
                    completionDelivered = true
                    onComplete = nil
                    callback = handler
                    result = Array(samples.prefix(targetCount))
                }
            }
        }
        lock.unlock()

        if let callback, let result {
            callback(result)
        }
    }

    func snapshotAndFinish() -> [Float] {
        lock.lock()
        captureCompleted = true
        completionDelivered = true
        onComplete = nil
        let copy = samples
        lock.unlock()
        return copy
    }
}

/// Ultrasonic PCM recorder backed by `AVAudioEngine` in `.measurement` mode.
///
/// `.measurement` disables AGC, high-pass filtering, and noise suppression so 17.8–19.3 kHz
/// ultrasonic chirps pass through cleanly at native 48 kHz.
@MainActor
public final class UltrasonicRecorder: ObservableObject {
    @Published public private(set) var isRecording = false
    @Published public private(set) var isKeepAliveActive = false
    @Published public private(set) var actualSampleRate: Double = WireProtocol.defaultSampleRate
    @Published public private(set) var hasMicrophonePermission = false
    @Published public private(set) var statusMessage: String?

    /// Keeps `AVAudioSession` active via a silent looped buffer while Sidecar is foregrounded.
    public var backgroundKeepAliveEnabled = true {
        didSet {
            guard oldValue != backgroundKeepAliveEnabled else { return }
            applyKeepAlivePreference()
        }
    }

    #if os(iOS)
    private var audioEngine = AVAudioEngine()
    private var keepAlivePlayer = AVAudioPlayerNode()
    private var keepAliveNodeAttached = false
    nonisolated(unsafe) private var interruptionObserver: NSObjectProtocol?
    private var activeAccumulator: PCMBufferAccumulator?
    private var captureContinuation: CheckedContinuation<[Float], Error>?
    private var activeSampleRate: Double = WireProtocol.defaultSampleRate
    private var activeDurationSeconds: TimeInterval = WireProtocol.defaultCaptureDurationSeconds
    private var captureTimeoutTask: Task<Void, Never>?
    #endif

    public init() {
        #if os(iOS)
        hasMicrophonePermission = (AVAudioApplication.shared.recordPermission == .granted)
        actualSampleRate = AVAudioSession.sharedInstance().sampleRate > 0
            ? AVAudioSession.sharedInstance().sampleRate
            : WireProtocol.defaultSampleRate
        observeInterruptions()
        #endif
    }

    deinit {
        #if os(iOS)
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        #endif
    }

    public func requestMicrophonePermission() async -> Bool {
        #if os(iOS)
        let current = AVAudioApplication.shared.recordPermission
        switch current {
        case .granted:
            hasMicrophonePermission = true
            return true
        case .denied:
            hasMicrophonePermission = false
            return false
        case .undetermined:
            let granted = await AVAudioApplication.requestRecordPermission()
            hasMicrophonePermission = granted
            return granted
        @unknown default:
            hasMicrophonePermission = false
            return false
        }
        #else
        hasMicrophonePermission = false
        return false
        #endif
    }

    /// Starts or stops the silent audio keep-alive loop depending on `backgroundKeepAliveEnabled`.
    public func applyKeepAlivePreference() {
        #if os(iOS)
        if backgroundKeepAliveEnabled {
            Task { [weak self] in
                await self?.startKeepAliveIfPossible()
            }
        } else {
            stopKeepAlive()
            if !isRecording {
                stopEngineIfIdle()
            }
        }
        #endif
    }

    /// Configures the audio session, starts `AVAudioEngine`, and installs the ultrasonic input tap.
    ///
    /// Returns only once the tap is armed and recording is live, so callers can safely trigger
    /// the Mac speaker immediately after this method returns.
    public func startCapture(durationSeconds: TimeInterval = WireProtocol.defaultCaptureDurationSeconds) async throws {
        #if os(iOS)
        guard !isRecording else {
            throw UltrasonicRecorderError.alreadyRecording
        }

        let granted = await requestMicrophonePermission()
        guard granted else {
            throw UltrasonicRecorderError.microphonePermissionDenied
        }

        try configureMeasurementAudioSession()

        let (inputNode, tapFormat, hardwareRate) = try prepareValidInputNode()
        actualSampleRate = hardwareRate
        activeSampleRate = hardwareRate
        activeDurationSeconds = durationSeconds

        let targetSamples = max(1, Int((hardwareRate * durationSeconds).rounded()))
        let accumulator = PCMBufferAccumulator(targetCount: targetSamples)
        activeAccumulator = accumulator

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(
            onBus: 0,
            bufferSize: 1024,
            format: tapFormat,
            block: Self.makeAudioTap(accumulator: accumulator)
        )

        if backgroundKeepAliveEnabled {
            ensureKeepAlivePlayerRunning()
        }

        if !audioEngine.isRunning {
            audioEngine.prepare()
            do {
                try audioEngine.start()
            } catch {
                inputNode.removeTap(onBus: 0)
                activeAccumulator = nil
                throw UltrasonicRecorderError.engineStartError(error.localizedDescription)
            }
        }
        if backgroundKeepAliveEnabled && keepAliveNodeAttached && !keepAlivePlayer.isPlaying {
            keepAlivePlayer.play()
        }

        isRecording = true
        statusMessage = String(format: "正在采集 %.2fs @ %.0f Hz", durationSeconds, hardwareRate)
        #else
        throw UltrasonicRecorderError.unsupportedPlatform
        #endif
    }

    /// Awaits completion of the active capture window and returns captured mono `Float32` PCM.
    public func finishCapture() async throws -> CapturedAudio {
        #if os(iOS)
        guard isRecording, let accumulator = activeAccumulator else {
            throw UltrasonicRecorderError.notRecording
        }

        let capturedRate = activeSampleRate
        let maxWaitSeconds = activeDurationSeconds + 0.45

        let samples: [Float] = try await withCheckedThrowingContinuation { continuation in
            self.captureContinuation = continuation

            accumulator.setCompletion { [weak self] collected in
                Task { @MainActor [weak self] in
                    self?.completeCapture(with: collected)
                }
            }

            captureTimeoutTask?.cancel()
            captureTimeoutTask = Task { @MainActor [weak self] in
                let nanos = UInt64(maxWaitSeconds * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
                guard !Task.isCancelled, let self, let acc = self.activeAccumulator else { return }
                let partial = acc.snapshotAndFinish()
                self.completeCapture(with: partial)
            }
        }

        guard !samples.isEmpty else {
            throw UltrasonicRecorderError.emptyCapture
        }
        let finalRate = accumulator.observedSampleRate > 0 ? accumulator.observedSampleRate : capturedRate
        actualSampleRate = finalRate
        return CapturedAudio(samples: samples, sampleRate: finalRate)
        #else
        throw UltrasonicRecorderError.unsupportedPlatform
        #endif
    }

    /// Cancels an active capture immediately and cleans up the audio tap.
    public func cancelCapture() {
        #if os(iOS)
        captureTimeoutTask?.cancel()
        captureTimeoutTask = nil

        if let continuation = captureContinuation {
            captureContinuation = nil
            continuation.resume(throwing: CancellationError())
        }

        if isRecording {
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        activeAccumulator = nil
        isRecording = false

        if !backgroundKeepAliveEnabled {
            stopEngineIfIdle()
        }
        #endif
    }

    #if os(iOS)
    /// Constructed in a `nonisolated` static function so Swift 6 does NOT attach a `@MainActor`
    /// queue assertion to the CoreAudio real-time tap block.
    nonisolated private static func makeAudioTap(accumulator: PCMBufferAccumulator) -> AVAudioNodeTapBlock {
        return { buffer, _ in
            guard let channelData = buffer.floatChannelData else { return }
            let frameCount = Int(buffer.frameLength)
            guard frameCount > 0 else { return }

            let channels = Int(buffer.format.channelCount)
            var mono = [Float](repeating: 0, count: frameCount)
            if channels == 1 {
                let ptr = channelData[0]
                for idx in 0..<frameCount {
                    mono[idx] = ptr[idx]
                }
            } else {
                let invCount = 1.0 / Float(channels)
                for idx in 0..<frameCount {
                    var sum: Float = 0
                    for ch in 0..<channels {
                        sum += channelData[ch][idx]
                    }
                    mono[idx] = sum * invCount
                }
            }
            accumulator.append(contentsOf: mono, sampleRate: buffer.format.sampleRate)
        }
    }

    private func rebuildAudioEngine() {
        if keepAliveNodeAttached {
            keepAlivePlayer.stop()
        }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.reset()
        audioEngine = AVAudioEngine()
        keepAlivePlayer = AVAudioPlayerNode()
        keepAliveNodeAttached = false
        isKeepAliveActive = false
    }

    /// Ensures the RemoteIO input bus is enabled with a valid sample rate and channel count.
    /// If `audioEngine` was previously started in output-only mode (or before mic permission was
    /// granted), CoreAudio can report 0 Hz / 0 ch until the engine is reset and rebuilt.
    private func prepareValidInputNode() throws -> (AVAudioInputNode, AVAudioFormat?, Double) {
        func inspect(_ node: AVAudioInputNode) -> (AVAudioFormat?, Double) {
            let outFmt = node.outputFormat(forBus: 0)
            if outFmt.sampleRate > 0, outFmt.channelCount > 0 {
                return (outFmt, outFmt.sampleRate)
            }
            let inFmt = node.inputFormat(forBus: 0)
            if inFmt.sampleRate > 0, inFmt.channelCount > 0 {
                return (inFmt, inFmt.sampleRate)
            }
            return (nil, 0)
        }

        var node = audioEngine.inputNode
        var (fmt, rate) = inspect(node)
        if fmt == nil {
            rebuildAudioEngine()
            try configureMeasurementAudioSession()
            node = audioEngine.inputNode
            (fmt, rate) = inspect(node)
        }

        if let fmt, rate > 0 {
            return (node, fmt, rate)
        }

        // Last-resort fallback: let installTap(format: nil) negotiate native hardware format
        // while using the active AVAudioSession sample rate as initial estimate.
        let sessionRate = AVAudioSession.sharedInstance().sampleRate
        if sessionRate > 0 {
            return (node, nil, sessionRate)
        }
        throw UltrasonicRecorderError.invalidInputFormat
    }

    private func completeCapture(with samples: [Float]) {
        guard let continuation = captureContinuation else { return }
        captureContinuation = nil

        captureTimeoutTask?.cancel()
        captureTimeoutTask = nil

        audioEngine.inputNode.removeTap(onBus: 0)
        activeAccumulator = nil
        isRecording = false
        statusMessage = String(format: "采集完成：%d 采样 @ %.0f Hz", samples.count, activeSampleRate)

        if !backgroundKeepAliveEnabled {
            stopEngineIfIdle()
        }

        continuation.resume(returning: samples)
    }

    private func configureMeasurementAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            // Avoid Bluetooth HFP because it drops sample rate to 8/16 kHz and eliminates 18 kHz chirps.
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.mixWithOthers, .defaultToSpeaker]
            )
            if let builtInMic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try? session.setPreferredInput(builtInMic)
            }
            try session.setPreferredSampleRate(WireProtocol.defaultSampleRate)
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true, options: [])

            let rate = session.sampleRate
            if rate > 0 {
                actualSampleRate = rate
            }
        } catch {
            throw UltrasonicRecorderError.audioSessionError(error.localizedDescription)
        }
    }

    private func startKeepAliveIfPossible() async {
        guard backgroundKeepAliveEnabled else { return }
        let granted = await requestMicrophonePermission()
        guard granted else {
            isKeepAliveActive = false
            return
        }

        do {
            try configureMeasurementAudioSession()
            // Touch inputNode before starting the engine so RemoteIO initializes full-duplex I/O
            // instead of disabling the input bus.
            _ = audioEngine.inputNode
            ensureKeepAlivePlayerRunning()
            if !audioEngine.isRunning {
                audioEngine.prepare()
                try audioEngine.start()
            }
            if !keepAlivePlayer.isPlaying {
                keepAlivePlayer.play()
            }
            isKeepAliveActive = true
        } catch {
            isKeepAliveActive = false
            statusMessage = "后台保活启动失败：\(error.localizedDescription)"
        }
    }

    private func ensureKeepAlivePlayerRunning() {
        let format = audioEngine.mainMixerNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return }

        if !keepAliveNodeAttached {
            audioEngine.attach(keepAlivePlayer)
            audioEngine.connect(keepAlivePlayer, to: audioEngine.mainMixerNode, format: format)
            keepAliveNodeAttached = true
        }

        if !keepAlivePlayer.isPlaying {
            // Loop a tiny silent buffer (zero energy) so iPadOS keeps the session alive for Sidecar.
            let frameCapacity = AVAudioFrameCount(max(512, Int(format.sampleRate * 0.25)))
            guard let silentBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity) else {
                return
            }
            silentBuffer.frameLength = frameCapacity
            if let channelData = silentBuffer.floatChannelData {
                for ch in 0..<Int(format.channelCount) {
                    memset(channelData[ch], 0, Int(frameCapacity) * MemoryLayout<Float>.size)
                }
            }
            keepAlivePlayer.stop()
            keepAlivePlayer.volume = 0.0
            keepAlivePlayer.scheduleBuffer(silentBuffer, at: nil, options: .loops, completionHandler: nil)
            if audioEngine.isRunning {
                keepAlivePlayer.play()
            }
        }
        isKeepAliveActive = true
    }

    private func stopKeepAlive() {
        if keepAliveNodeAttached {
            keepAlivePlayer.stop()
            audioEngine.disconnectNodeOutput(keepAlivePlayer)
            audioEngine.detach(keepAlivePlayer)
            keepAliveNodeAttached = false
        }
        isKeepAliveActive = false
    }

    private func stopEngineIfIdle() {
        guard !isRecording, !backgroundKeepAliveEnabled else { return }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
                return
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case .began:
                    self.cancelCapture()
                    self.isKeepAliveActive = false
                    self.statusMessage = "音频会话被系统中断"
                case .ended:
                    if self.backgroundKeepAliveEnabled {
                        await self.startKeepAliveIfPossible()
                    }
                @unknown default:
                    break
                }
            }
        }
    }
    #endif
}
