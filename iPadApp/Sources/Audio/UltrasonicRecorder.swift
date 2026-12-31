import Combine
import Foundation

#if os(iOS)
import AVFoundation
import UIKit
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

    func appendBuffer(_ ptr: UnsafePointer<Float>, count: Int, sampleRate: Double = 0) {
        guard count > 0 else { return }
        var callback: (@Sendable ([Float]) -> Void)?
        var result: [Float]?

        lock.lock()
        if sampleRate > 0 && detectedSampleRate == 0 {
            detectedSampleRate = sampleRate
        }
        if !captureCompleted {
            let remaining = targetCount - samples.count
            if remaining > 0 {
                let toCopy = min(remaining, count)
                samples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: toCopy))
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

    func append(contentsOf newSamples: [Float], sampleRate: Double = 0) {
        newSamples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            appendBuffer(base, count: buf.count, sampleRate: sampleRate)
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

/// Lock-protected slot shared with the persistent CoreAudio input tap so background captures
/// can start/stop instantaneously without tearing down `AVAudioEngine` or calling `setActive(true)`
/// while Sidecar / Continuity holds audio focus (which otherwise throws OSStatus 560557684 '!int').
private final class ActiveCaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var accumulator: PCMBufferAccumulator?
    private var latestSampleRate: Double = 0

    func set(_ newAccumulator: PCMBufferAccumulator?) {
        lock.lock()
        accumulator = newAccumulator
        lock.unlock()
    }

    func recordSampleRate(_ rate: Double) {
        guard rate > 0 else { return }
        lock.lock()
        latestSampleRate = rate
        lock.unlock()
    }

    var currentAccumulator: PCMBufferAccumulator? {
        lock.lock()
        let acc = accumulator
        lock.unlock()
        return acc
    }

    var observedHardwareRate: Double {
        lock.lock()
        let rate = latestSampleRate
        lock.unlock()
        return rate
    }
}

/// Ultrasonic PCM recorder backed by `AVAudioEngine` in `.measurement` mode.
///
/// When `backgroundKeepAliveEnabled` is true (default), the recorder keeps a **single persistent
/// full-duplex `AVAudioEngine` + silent input tap** warm across measurements. When idle, the tap
/// performs a single lock check and zero allocations. Keeping the full-duplex stream alive prevents
/// iPadOS from revoking background microphone access under Sidecar / Continuity and avoids calling
/// `AVAudioSession.setActive(true)` from the background (`OSStatus 560557684` / `!int`).
@MainActor
public final class UltrasonicRecorder: ObservableObject {
    @Published public private(set) var isRecording = false
    @Published public private(set) var isKeepAliveActive = false
    @Published public private(set) var isFullDuplexHot = false
    @Published public private(set) var actualSampleRate: Double = WireProtocol.defaultSampleRate
    @Published public private(set) var hasMicrophonePermission = false
    @Published public private(set) var statusMessage: String?

    /// Keeps the full-duplex `AVAudioSession` & input tap warm while Sidecar/Continuity is active.
    public var backgroundKeepAliveEnabled = true {
        didSet {
            guard oldValue != backgroundKeepAliveEnabled else { return }
            applyKeepAlivePreference()
        }
    }

    #if os(iOS)
    private static let cannotInterruptOthersCode = 560557684 // '!int' AVAudioSessionErrorCodeCannotInterruptOthers

    private var audioEngine = AVAudioEngine()
    private var keepAliveAudioPlayer: AVAudioPlayer?
    private var keepAliveWatchdogTask: Task<Void, Never>?
    private let captureBox = ActiveCaptureBox()
    private var persistentTapInstalled = false
    private var isSessionConfigured = false
    private var isInterrupted = false

    nonisolated(unsafe) private var interruptionObserver: NSObjectProtocol?
    nonisolated(unsafe) private var routeChangeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var backgroundObserver: NSObjectProtocol?
    nonisolated(unsafe) private var foregroundObserver: NSObjectProtocol?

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
        observeLifecycleNotifications()
        #endif
    }

    deinit {
        #if os(iOS)
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let routeChangeObserver { NotificationCenter.default.removeObserver(routeChangeObserver) }
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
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

    /// Starts or stops the warm full-duplex background keep-alive depending on `backgroundKeepAliveEnabled`.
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

    /// Arms a capture window on the persistent full-duplex engine (fast path: zero `setActive(true)`
    /// calls in background under Sidecar/Continuity). Falls back to configuring and starting the
    /// engine only if it is not already running.
    public func startCapture(durationSeconds: TimeInterval = WireProtocol.defaultCaptureDurationSeconds) async throws {
        #if os(iOS)
        guard !isRecording else {
            throw UltrasonicRecorderError.alreadyRecording
        }

        let granted = await requestMicrophonePermission()
        guard granted else {
            throw UltrasonicRecorderError.microphonePermissionDenied
        }

        // Fast path: full-duplex engine + persistent tap are already live!
        // Switching on the accumulator requires NO AVAudioSession reconfiguration and
        // completely avoids OSStatus 560557684 ('!int') while Sidecar/Continuity is foregrounded.
        if !(persistentTapInstalled && audioEngine.isRunning && !isInterrupted) {
            try ensureFullDuplexEngineRunning(forceReconfigure: true)
        }

        let liveRate = captureBox.observedHardwareRate > 0
            ? captureBox.observedHardwareRate
            : (AVAudioSession.sharedInstance().sampleRate > 0
                ? AVAudioSession.sharedInstance().sampleRate
                : WireProtocol.defaultSampleRate)

        actualSampleRate = liveRate
        activeSampleRate = liveRate
        activeDurationSeconds = durationSeconds

        let targetSamples = max(1, Int((liveRate * durationSeconds).rounded()))
        let accumulator = PCMBufferAccumulator(targetCount: targetSamples)
        activeAccumulator = accumulator
        captureBox.set(accumulator)

        isRecording = true
        statusMessage = String(format: "正在采集 %.2fs @ %.0f Hz", durationSeconds, liveRate)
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

    /// Cancels an active capture immediately without dropping the warm keep-alive engine.
    public func cancelCapture() {
        #if os(iOS)
        captureTimeoutTask?.cancel()
        captureTimeoutTask = nil

        if let continuation = captureContinuation {
            captureContinuation = nil
            continuation.resume(throwing: CancellationError())
        }

        captureBox.set(nil)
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
    nonisolated private static func makeAudioTap(box: ActiveCaptureBox) -> AVAudioNodeTapBlock {
        return { buffer, _ in
            let sampleRate = buffer.format.sampleRate
            if sampleRate > 0 {
                box.recordSampleRate(sampleRate)
            }
            // Zero allocations and zero copying when idle in background keep-alive mode.
            guard let accumulator = box.currentAccumulator else { return }
            guard let channelData = buffer.floatChannelData else { return }
            let frameCount = Int(buffer.frameLength)
            guard frameCount > 0 else { return }

            let channels = Int(buffer.format.channelCount)
            if channels == 1 {
                // Fast zero-allocation path for standard single-channel built-in iPad mic
                accumulator.appendBuffer(channelData[0], count: frameCount, sampleRate: sampleRate)
            } else {
                var mono = [Float](repeating: 0, count: frameCount)
                let invCount = 1.0 / Float(channels)
                for idx in 0..<frameCount {
                    var sum: Float = 0
                    for ch in 0..<channels {
                        sum += channelData[ch][idx]
                    }
                    mono[idx] = sum * invCount
                }
                accumulator.append(contentsOf: mono, sampleRate: sampleRate)
            }
        }
    }

    private func completeCapture(with samples: [Float]) {
        guard let continuation = captureContinuation else { return }
        captureContinuation = nil

        captureTimeoutTask?.cancel()
        captureTimeoutTask = nil

        // Detach only the accumulator — keep the full-duplex engine & tap hot so Sidecar/Continuity
        // never reclaims microphone priority between measurements.
        captureBox.set(nil)
        activeAccumulator = nil
        isRecording = false
        statusMessage = String(format: "采集完成：%d 采样 @ %.0f Hz", samples.count, activeSampleRate)

        if backgroundKeepAliveEnabled {
            isFullDuplexHot = persistentTapInstalled && audioEngine.isRunning
            isKeepAliveActive = isFullDuplexHot || (keepAliveAudioPlayer?.isPlaying == true)
        } else {
            stopEngineIfIdle()
        }

        continuation.resume(returning: samples)
    }

    private func isCannotInterruptOthers(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.code == Self.cannotInterruptOthersCode
    }

    private func configureMeasurementAudioSession(force: Bool = false) throws {
        if !force && isSessionConfigured && audioEngine.isRunning && !isInterrupted {
            return
        }

        let session = AVAudioSession.sharedInstance()
        do {
            // Avoid Bluetooth HFP because it drops sample rate to 8/16 kHz and eliminates 18 kHz chirps.
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP, .allowAirPlay]
            )
            if let builtInMic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try? session.setPreferredInput(builtInMic)
            }
            try session.setPreferredSampleRate(WireProtocol.defaultSampleRate)
            try session.setPreferredIOBufferDuration(0.010)
            try session.setActive(true, options: [])

            isSessionConfigured = true
            isInterrupted = false
            if session.sampleRate > 0 {
                actualSampleRate = session.sampleRate
            }
        } catch {
            // Under Continuity/Sidecar, iPadOS may reject re-activating `.playAndRecord` from background
            // with OSStatus 560557684 ('!int'). If the engine is already live, keep using it!
            if isCannotInterruptOthers(error) && audioEngine.isRunning {
                isSessionConfigured = true
                return
            }
            // One gentle retry using `.default` mode when background reactivation rejects `.measurement`.
            if isCannotInterruptOthers(error) {
                do {
                    try session.setCategory(
                        .playAndRecord,
                        mode: .default,
                        options: [.mixWithOthers, .defaultToSpeaker]
                    )
                    try session.setActive(true, options: [])
                    isSessionConfigured = true
                    isInterrupted = false
                    if session.sampleRate > 0 {
                        actualSampleRate = session.sampleRate
                    }
                    return
                } catch {
                    throw UltrasonicRecorderError.audioSessionError(
                        "连续互通正在占用音频 (OSStatus 560557684)。请切回 UltraSidecar 前台一次以重新预热后台热备。"
                    )
                }
            }
            throw UltrasonicRecorderError.audioSessionError(error.localizedDescription)
        }
    }

    private func rebuildAudioEngine() {
        if persistentTapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            persistentTapInstalled = false
        }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.reset()
        audioEngine = AVAudioEngine()
        isFullDuplexHot = false
    }

    private func ensureFullDuplexEngineRunning(forceReconfigure: Bool = false) throws {
        try configureMeasurementAudioSession(force: forceReconfigure)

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

        var inputNode = audioEngine.inputNode
        var (tapFormat, rate) = inspect(inputNode)
        if tapFormat == nil {
            rebuildAudioEngine()
            try configureMeasurementAudioSession(force: true)
            inputNode = audioEngine.inputNode
            (tapFormat, rate) = inspect(inputNode)
        }

        if tapFormat == nil && AVAudioSession.sharedInstance().sampleRate <= 0 {
            throw UltrasonicRecorderError.invalidInputFormat
        }

        if !persistentTapInstalled {
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(
                onBus: 0,
                bufferSize: 1024,
                format: tapFormat,
                block: Self.makeAudioTap(box: captureBox)
            )
            persistentTapInstalled = true
        }

        if !audioEngine.isRunning {
            audioEngine.prepare()
            do {
                try audioEngine.start()
            } catch {
                inputNode.removeTap(onBus: 0)
                persistentTapInstalled = false
                isFullDuplexHot = false
                throw UltrasonicRecorderError.engineStartError(error.localizedDescription)
            }
        }

        let resolvedRate = rate > 0 ? rate : AVAudioSession.sharedInstance().sampleRate
        if resolvedRate > 0 {
            actualSampleRate = resolvedRate
            captureBox.recordSampleRate(resolvedRate)
        }
        isFullDuplexHot = persistentTapInstalled && audioEngine.isRunning
        if isFullDuplexHot {
            // Persistent full-duplex tap satisfies UIBackgroundModes: audio — stop any secondary player.
            stopFallbackPlayerOnly()
            isKeepAliveActive = true
        }
    }

    /// Secondary fallback player (only used when full-duplex mic engine cannot start yet).
    private static func makeKeepAliveWavData() -> Data {
        let sampleRate: UInt32 = 48_000
        let sampleCount: Int = 48_000
        let dataBytes: UInt32 = UInt32(sampleCount * 2)
        var wav = Data(capacity: 44 + Int(dataBytes))

        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }

        wav.append(contentsOf: "RIFF".utf8)
        appendLE(UInt32(36) + dataBytes)
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(UInt16(1))
        appendLE(sampleRate)
        appendLE(sampleRate * 2)
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        appendLE(dataBytes)

        // Pure digital zero silence so fallback background keep-alive produces zero speaker hiss.
        wav.append(Data(count: Int(dataBytes)))
        return wav
    }

    private func ensureFallbackPlayerRunning() {
        guard backgroundKeepAliveEnabled, !isFullDuplexHot else { return }
        do {
            if keepAliveAudioPlayer == nil {
                let player = try AVAudioPlayer(data: Self.makeKeepAliveWavData())
                player.numberOfLoops = -1
                player.volume = 0.0
                player.prepareToPlay()
                keepAliveAudioPlayer = player
            }
            if let player = keepAliveAudioPlayer, !player.isPlaying {
                player.play()
            }
            isKeepAliveActive = keepAliveAudioPlayer?.isPlaying == true
        } catch {
            isKeepAliveActive = false
        }
    }

    private func stopFallbackPlayerOnly() {
        keepAliveAudioPlayer?.stop()
        keepAliveAudioPlayer = nil
    }

    private func startKeepAliveIfPossible() async {
        guard backgroundKeepAliveEnabled else { return }
        let granted = await requestMicrophonePermission()
        guard granted else {
            isKeepAliveActive = false
            isFullDuplexHot = false
            statusMessage = "未授予麦克风权限，无法开启后台全双工保活"
            return
        }

        do {
            try ensureFullDuplexEngineRunning(forceReconfigure: !isSessionConfigured || !audioEngine.isRunning)
            statusMessage = "全双工后台热备已就绪（切入连续互通/随航仍可测位）"
        } catch {
            isFullDuplexHot = false
            // Keep secondary audio loop alive if available so process remains responsive until healed.
            ensureFallbackPlayerRunning()
            statusMessage = error.localizedDescription
        }
        startKeepAliveWatchdog()
    }

    private func startKeepAliveWatchdog() {
        keepAliveWatchdogTask?.cancel()
        keepAliveWatchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self, self.backgroundKeepAliveEnabled else { break }
                // Only attempt restart if engine actually died — never call setActive(true) unnecessarily!
                if self.persistentTapInstalled && self.audioEngine.isRunning && !self.isInterrupted {
                    self.isFullDuplexHot = true
                    self.isKeepAliveActive = true
                    continue
                }
                if UIApplication.shared.applicationState == .active {
                    try? self.ensureFullDuplexEngineRunning(forceReconfigure: true)
                } else {
                    self.ensureFallbackPlayerRunning()
                }
            }
        }
    }

    private func stopKeepAlive() {
        keepAliveWatchdogTask?.cancel()
        keepAliveWatchdogTask = nil
        stopFallbackPlayerOnly()
        isFullDuplexHot = false
        isKeepAliveActive = false
    }

    private func stopEngineIfIdle() {
        guard !isRecording, !backgroundKeepAliveEnabled else { return }
        if persistentTapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            persistentTapInstalled = false
        }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        isSessionConfigured = false
        isFullDuplexHot = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func observeLifecycleNotifications() {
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
                    self.isInterrupted = true
                    self.isFullDuplexHot = false
                    self.cancelCapture()
                    self.isKeepAliveActive = false
                    self.statusMessage = "音频会话被系统中断，等待恢复..."
                case .ended:
                    self.isInterrupted = false
                    if self.backgroundKeepAliveEnabled {
                        do {
                            try self.ensureFullDuplexEngineRunning(forceReconfigure: true)
                        } catch {
                            self.ensureFallbackPlayerRunning()
                            self.statusMessage = error.localizedDescription
                        }
                    }
                @unknown default:
                    break
                }
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.backgroundKeepAliveEnabled else { return }
                // Do NOT call setActive(true) if the engine is already healthy!
                if self.persistentTapInstalled && self.audioEngine.isRunning && !self.isInterrupted {
                    return
                }
                if UIApplication.shared.applicationState == .active {
                    try? self.ensureFullDuplexEngineRunning(forceReconfigure: true)
                }
            }
        }

        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.backgroundKeepAliveEnabled else { return }
                // Never call setActive(true) while entering background if already warm!
                if self.persistentTapInstalled && self.audioEngine.isRunning {
                    self.isFullDuplexHot = true
                    self.isKeepAliveActive = true
                } else {
                    self.ensureFallbackPlayerRunning()
                }
            }
        }

        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.backgroundKeepAliveEnabled else { return }
                if !(self.persistentTapInstalled && self.audioEngine.isRunning && !self.isInterrupted) {
                    await self.startKeepAliveIfPossible()
                }
            }
        }
    }
    #endif
}
