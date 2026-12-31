import Combine
import Foundation
import Network
#if os(iOS)
import UIKit
#endif

public enum ConnectionState: Equatable, Sendable {
    case idle
    case searching
    case connecting(String)
    case connected(String)
    case disconnected(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var displayText: String {
        switch self {
        case .idle:
            return "未启动"
        case .searching:
            return "搜索 Mac 中..."
        case .connecting(let name):
            return "连接 \(name)..."
        case .connected(let name):
            return "已连接 · \(name)"
        case .disconnected(let reason):
            return "已断开：\(reason)"
        }
    }
}

public enum TriggerReason: String, Sendable {
    case manual = "手动触发"
    case imu = "IMU 自动触发"
    case sidecarAttached = "随航接入自动触发"
    case remoteTrigger = "Mac 远程触发"
}

public struct MeasurementRecord: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public let timestamp: Date
    public let reason: TriggerReason
    public let yawDeltaDeg: Double
    public let sampleRate: Double
    public let result: MeasureResultMessage
}

public enum CompanionClientError: Error, LocalizedError, Sendable {
    case notConnected
    case measurementInProgress
    case emitRejected(String)
    case timeout(String)
    case connectionClosed

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return "尚未连接到 Mac 端 (_ultrasidecar._tcp)"
        case .measurementInProgress:
            return "正在测位中，请稍候"
        case .emitRejected(let device):
            return "Mac 端拒绝发声：\(device)"
        case .timeout(let stage):
            return "等待 \(stage) 超时"
        case .connectionClosed:
            return "与 Mac 的连接已断开"
        }
    }
}

/// Discovers the Mac companion host over Bonjour (`_ultrasidecar._tcp`), maintains the framed
/// TCP session, reacts to `remote_trigger`, and orchestrates ultrasonic measurement cycles.
@MainActor
public final class MacCompanionClient: ObservableObject {
    @Published public private(set) var connectionState: ConnectionState = .idle
    @Published public private(set) var isMeasuring = false
    @Published public private(set) var measuringStage: String?
    @Published public private(set) var latestResult: MeasureResultMessage?
    @Published public private(set) var latestRecord: MeasurementRecord?
    @Published public private(set) var history: [MeasurementRecord] = []
    @Published public private(set) var lastMacDeviceName: String?
    @Published public private(set) var lastErrorMessage: String?

    private static let defaultsAutoIMUKey = "ultrasidecar.ipad.autoIMU"
    private static let defaultsAutoSidecarKey = "ultrasidecar.ipad.autoSidecarAttach"
    private static let defaultsKeepAliveKey = "ultrasidecar.ipad.keepAlive"
    private static let defaultsRemoteTriggerKey = "ultrasidecar.ipad.remoteTrigger"
    private static let defaultsVolumeBoostKey = "ultrasidecar.ipad.volumeBoost"
    private static let defaultsTargetVolumeKey = "ultrasidecar.ipad.targetVolume"

    @Published public var autoIMUTriggerEnabled = true {
        didSet {
            UserDefaults.standard.set(autoIMUTriggerEnabled, forKey: Self.defaultsAutoIMUKey)
            syncMotionTriggerState()
        }
    }

    /// Automatically runs a background ultrasonic position check as soon as Mac starts Sidecar projection onto this iPad.
    @Published public var autoSidecarAttachEnabled = true {
        didSet {
            UserDefaults.standard.set(autoSidecarAttachEnabled, forKey: Self.defaultsAutoSidecarKey)
        }
    }

    @Published public var backgroundKeepAliveEnabled = true {
        didSet {
            UserDefaults.standard.set(backgroundKeepAliveEnabled, forKey: Self.defaultsKeepAliveKey)
            recorder.backgroundKeepAliveEnabled = backgroundKeepAliveEnabled
        }
    }

    @Published public var remoteTriggerEnabled = true {
        didSet {
            UserDefaults.standard.set(remoteTriggerEnabled, forKey: Self.defaultsRemoteTriggerKey)
        }
    }

    @Published public var autoVolumeBoostEnabled = true {
        didSet {
            UserDefaults.standard.set(autoVolumeBoostEnabled, forKey: Self.defaultsVolumeBoostKey)
        }
    }

    @Published public var targetVolume: Float = WireProtocol.defaultTargetVolume {
        didSet {
            UserDefaults.standard.set(targetVolume, forKey: Self.defaultsTargetVolumeKey)
        }
    }

    public let volumeGuard: VolumeAndGainGuard
    public let recorder: UltrasonicRecorder
    public let motionTrigger: MotionTrigger

    private static let connectTimeoutSeconds: TimeInterval = 8.0
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String?
    private var frameDecoder = WireFrameDecoder()
    private var activeEndpoint: NWEndpoint?
    private var lastDiscoveredEndpoint: NWEndpoint?
    private var reconnectTask: Task<Void, Never>?
    private var connectTimeoutTask: Task<Void, Never>?
    private var backgroundCheckTask: Task<Void, Never>?
    private var activeMeasurementID: String?
    private var isStarted = false
    #if os(iOS)
    private var activeBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var statusProbeBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    nonisolated(unsafe) private var didEnterBackgroundObserver: NSObjectProtocol?
    nonisolated(unsafe) private var didBecomeActiveObserver: NSObjectProtocol?
    #endif

    private var emitAckContinuation: CheckedContinuation<EmitAckMessage, Error>?
    private var emitAckTimeoutTask: Task<Void, Never>?
    private var measureResultContinuation: CheckedContinuation<MeasureResultMessage, Error>?
    private var measureResultTimeoutTask: Task<Void, Never>?

    public init(
        volumeGuard: VolumeAndGainGuard? = nil,
        recorder: UltrasonicRecorder? = nil,
        motionTrigger: MotionTrigger? = nil
    ) {
        self.volumeGuard = volumeGuard ?? VolumeAndGainGuard()
        self.recorder = recorder ?? UltrasonicRecorder()
        self.motionTrigger = motionTrigger ?? MotionTrigger(
            config: MotionConfig(
                settleDuration: 0.75,
                cooldownDuration: 2.00
            )
        )

        // Restore persisted user settings if previously customized
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.defaultsAutoIMUKey) != nil {
            self.autoIMUTriggerEnabled = defaults.bool(forKey: Self.defaultsAutoIMUKey)
        }
        if defaults.object(forKey: Self.defaultsAutoSidecarKey) != nil {
            self.autoSidecarAttachEnabled = defaults.bool(forKey: Self.defaultsAutoSidecarKey)
        }
        if defaults.object(forKey: Self.defaultsKeepAliveKey) != nil {
            self.backgroundKeepAliveEnabled = defaults.bool(forKey: Self.defaultsKeepAliveKey)
        }
        if defaults.object(forKey: Self.defaultsRemoteTriggerKey) != nil {
            self.remoteTriggerEnabled = defaults.bool(forKey: Self.defaultsRemoteTriggerKey)
        }
        if defaults.object(forKey: Self.defaultsVolumeBoostKey) != nil {
            self.autoVolumeBoostEnabled = defaults.bool(forKey: Self.defaultsVolumeBoostKey)
        }
        if defaults.object(forKey: Self.defaultsTargetVolumeKey) != nil {
            let savedVol = defaults.float(forKey: Self.defaultsTargetVolumeKey)
            if savedVol >= 0.05 && savedVol <= 1.0 {
                self.targetVolume = savedVol
            }
        }

        self.recorder.backgroundKeepAliveEnabled = self.backgroundKeepAliveEnabled
        self.motionTrigger.onSettledContext = { [weak self] ctx in
            guard let self, self.autoIMUTriggerEnabled else { return }
            Task { @MainActor [weak self] in
                await self?.triggerMeasurementIfReady(
                    yawDeltaDeg: ctx.yawDeltaDeg,
                    pitchDeg: ctx.pitchDeg,
                    altitudeDeltaM: ctx.altitudeDeltaM,
                    reason: .imu,
                    preferQuietEmit: true
                )
            }
        }
        #if os(iOS)
        installAppLifecycleObservers()
        #endif
    }

    deinit {
        #if os(iOS)
        if let didEnterBackgroundObserver {
            NotificationCenter.default.removeObserver(didEnterBackgroundObserver)
        }
        if let didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(didBecomeActiveObserver)
        }
        #endif
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        lastErrorMessage = nil

        recorder.backgroundKeepAliveEnabled = backgroundKeepAliveEnabled
        recorder.applyKeepAlivePreference()
        syncMotionTriggerState()
        startPathMonitor()
        startBrowsing()
    }

    public func stop() {
        isStarted = false
        backgroundCheckTask?.cancel()
        backgroundCheckTask = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil

        motionTrigger.stop()
        recorder.cancelCapture()
        recorder.backgroundKeepAliveEnabled = false
        recorder.applyKeepAlivePreference()

        browser?.cancel()
        browser = nil

        connection?.cancel()
        connection = nil
        activeEndpoint = nil
        frameDecoder.reset()
        cancelPendingWaiters(with: CompanionClientError.connectionClosed)

        connectionState = .idle
    }

    public func reconnectNow() {
        lastErrorMessage = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil

        let previousConnection = connection
        connection = nil
        previousConnection?.cancel()
        activeEndpoint = nil
        frameDecoder.reset()
        cancelPendingWaiters(with: CompanionClientError.connectionClosed)

        if let endpoint = lastDiscoveredEndpoint {
            if browser == nil, isStarted {
                startBrowsing()
            }
            connect(to: endpoint)
        } else {
            browser?.cancel()
            browser = nil
            startBrowsing()
        }
    }

    public func clearError() {
        lastErrorMessage = nil
    }

    /// Triggers a full measurement cycle if connected and idle.
    public func triggerMeasurementIfReady(
        yawDeltaDeg: Double = 0.0,
        pitchDeg: Double? = nil,
        altitudeDeltaM: Double? = nil,
        reason: TriggerReason = .manual,
        preferQuietEmit: Bool? = nil
    ) async {
        guard connectionState.isConnected else {
            if reason == .manual {
                lastErrorMessage = CompanionClientError.notConnected.errorDescription
            }
            return
        }
        guard !isMeasuring else { return }

        let quiet = preferQuietEmit ?? (reason == .imu || reason == .sidecarAttached)
        do {
            _ = try await runMeasurement(
                yawDeltaDeg: yawDeltaDeg,
                pitchDeg: pitchDeg ?? motionTrigger.pitchDeg,
                altitudeDeltaM: altitudeDeltaM,
                reason: reason,
                preferQuietEmit: quiet
            )
        } catch is CancellationError {
            lastErrorMessage = "测位已取消"
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    /// Orchestrates: boost volume/gain -> start 1.20s capture -> `trigger_emit` -> wait `emit_ack`
    /// -> finish capture -> send `analyze_pcm` -> await `measure_result` -> always restore volume/gain.
    @discardableResult
    public func runMeasurement(
        yawDeltaDeg: Double = 0.0,
        pitchDeg: Double? = nil,
        altitudeDeltaM: Double? = nil,
        reason: TriggerReason = .manual,
        preferQuietEmit: Bool = false
    ) async throws -> MeasureResultMessage {
        guard connectionState.isConnected else {
            throw CompanionClientError.notConnected
        }
        guard !isMeasuring else {
            throw CompanionClientError.measurementInProgress
        }

        let measurementID = UUID().uuidString
        activeMeasurementID = measurementID
        isMeasuring = true
        lastErrorMessage = nil
        measuringStage = "准备音频"

        #if os(iOS)
        if activeBackgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(activeBackgroundTaskID)
            activeBackgroundTaskID = .invalid
        }
        activeBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "UltraSidecarMeasure") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.activeBackgroundTaskID != .invalid else { return }
                let id = self.activeBackgroundTaskID
                self.activeBackgroundTaskID = .invalid
                UIApplication.shared.endBackgroundTask(id)
            }
        }
        #endif

        defer {
            if activeMeasurementID == measurementID {
                activeMeasurementID = nil
            }
            isMeasuring = false
            measuringStage = nil
            #if os(iOS)
            if activeBackgroundTaskID != .invalid {
                let id = activeBackgroundTaskID
                activeBackgroundTaskID = .invalid
                UIApplication.shared.endBackgroundTask(id)
            }
            #endif
        }

        let boostEnabled = autoVolumeBoostEnabled
        let targetVol = targetVolume

        let record = try await volumeGuard.withBoostedAudio(
            enabled: boostEnabled,
            targetVolume: targetVol
        ) { [self] () async throws -> MeasurementRecord in
            measuringStage = "启动录音"
            try await recorder.startCapture(durationSeconds: WireProtocol.defaultCaptureDurationSeconds)

            do {
                measuringStage = "通知 Mac 发声"
                let effectiveTargetVol = preferQuietEmit ? min(targetVol, WireProtocol.quietTargetVolume) : targetVol
                let effectiveGain = preferQuietEmit ? WireProtocol.quietEmitGain : WireProtocol.defaultEmitGain
                let trigger = TriggerEmitMessage(
                    measurementID: measurementID,
                    delayMs: WireProtocol.defaultEmitDelayMs,
                    boostVolume: boostEnabled,
                    targetVolume: Double(effectiveTargetVol),
                    gain: Double(effectiveGain),
                    preferQuietEmit: preferQuietEmit,
                    payloadBytes: 0
                )
                let triggerData = try WireCodec.encode(trigger)
                let ack = try await sendAndWaitForEmitAck(triggerData, timeoutSeconds: 3.0)
                lastMacDeviceName = ack.device
                guard ack.ok else {
                    recorder.cancelCapture()
                    let rejectReason = (ack.error?.isEmpty == false) ? ack.error : nil
                    throw CompanionClientError.emitRejected(rejectReason ?? ack.device)
                }

                measuringStage = "采集超声信号"
                let captured = try await recorder.finishCapture()

                measuringStage = "发送 PCM 分析"
                let analyzeFrame = try WireCodec.encodeAnalyzePCM(
                    samples: captured.samples,
                    sampleRate: captured.sampleRate,
                    yawDeltaDeg: yawDeltaDeg,
                    pitchDeg: pitchDeg ?? motionTrigger.pitchDeg,
                    altitudeDeltaM: altitudeDeltaM,
                    measurementID: measurementID
                )
                measuringStage = "等待测位结果"
                let result = try await sendAndWaitForMeasureResult(analyzeFrame, timeoutSeconds: 6.0)
                return MeasurementRecord(
                    timestamp: Date(),
                    reason: reason,
                    yawDeltaDeg: yawDeltaDeg,
                    sampleRate: captured.sampleRate,
                    result: result
                )
            } catch {
                recorder.cancelCapture()
                throw error
            }
        }

        latestResult = record.result
        latestRecord = record
        history.insert(record, at: 0)
        if history.count > 20 {
            history.removeLast(history.count - 20)
        }
        return record.result
    }

    // MARK: - Bonjour, Path Monitor & Background Projection Detection

    private static func makeTCPParameters() -> NWParameters {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 3
        tcpOptions.keepaliveInterval = 2
        tcpOptions.keepaliveCount = 3
        let parameters = NWParameters(tls: nil, tcp: tcpOptions)
        parameters.includePeerToPeer = true
        return parameters
    }

    private func startPathMonitor() {
        pathMonitor?.cancel()
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let sig = "\(path.status)-\(path.availableInterfaces.map(\.name).joined(separator: ","))"
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                let changed = (self.lastPathSignature != nil && self.lastPathSignature != sig)
                self.lastPathSignature = sig
                guard path.status == .satisfied else { return }
                // When Sidecar brings up awdl0 or Wi-Fi changes while disconnected, recover immediately
                if changed && !self.connectionState.isConnected {
                    self.reconnectNow()
                }
            }
        }
        monitor.start(queue: .main)
    }

    #if os(iOS)
    private func installAppLifecycleObservers() {
        didEnterBackgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppDidEnterBackground()
            }
        }

        didBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                if !self.connectionState.isConnected {
                    self.reconnectNow()
                }
            }
        }
    }

    /// When MacBook starts Sidecar projection to this iPad, iPadOS pushes our app into the background
    /// and brings up the Continuity display receiver (often switching network route from en0 to awdl0).
    /// We immediately verify our TCP link and send a lightweight `client_status` probe so Mac triggers
    /// seamless Sidecar auto-positioning right away.
    private func handleAppDidEnterBackground() {
        guard isStarted, autoSidecarAttachEnabled else { return }

        if statusProbeBackgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(statusProbeBackgroundTaskID)
            statusProbeBackgroundTaskID = .invalid
        }
        statusProbeBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "UltraSidecarAttachCheck") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.statusProbeBackgroundTaskID != .invalid else { return }
                let id = self.statusProbeBackgroundTaskID
                self.statusProbeBackgroundTaskID = .invalid
                UIApplication.shared.endBackgroundTask(id)
            }
        }

        backgroundCheckTask?.cancel()
        backgroundCheckTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.statusProbeBackgroundTaskID != .invalid {
                    let id = self.statusProbeBackgroundTaskID
                    self.statusProbeBackgroundTaskID = .invalid
                    UIApplication.shared.endBackgroundTask(id)
                }
            }
            // Wait 0.55s for Sidecar display registration & awdl0 handover to settle on Mac.
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled, let self, self.isStarted, self.autoSidecarAttachEnabled else { return }

            if !self.connectionState.isConnected {
                self.reconnectNow()
                return
            }
            do {
                let probe = ClientStatusMessage(appState: "background", wantsSidecarCheck: true)
                let frame = try WireCodec.encode(probe)
                try await self.sendFrame(frame)
            } catch {
                // Socket died silently during en0 -> awdl0 transition; reconnect immediately so Mac's
                // pending Sidecar auto-measure catches up on the new connection!
                self.reconnectNow()
            }
        }
    }
    #endif

    private func syncMotionTriggerState() {
        if isStarted && autoIMUTriggerEnabled {
            motionTrigger.start()
        } else {
            motionTrigger.stop()
        }
    }

    private func startBrowsing() {
        guard isStarted else { return }
        browser?.cancel()
        browser = nil
        if connection == nil {
            connectionState = .searching
        }

        let parameters = Self.makeTCPParameters()
        let descriptor = NWBrowser.Descriptor.bonjour(
            type: WireProtocol.bonjourServiceType,
            domain: WireProtocol.bonjourDomain
        )
        let browser = NWBrowser(for: descriptor, using: parameters)
        self.browser = browser

        browser.stateUpdateHandler = { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.browser === browser else { return }
                switch newState {
                case .failed(let error):
                    browser.cancel()
                    self.browser = nil
                    if self.connection == nil {
                        self.connectionState = .disconnected("发现服务失败：\(error.localizedDescription)")
                    }
                    self.scheduleReconnect()
                case .waiting(let error):
                    self.lastErrorMessage = "等待本地网络权限：\(error.localizedDescription)"
                default:
                    break
                }
            }
        }

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let firstEndpoint = results.first?.endpoint
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.browser === browser else { return }
                if let endpoint = firstEndpoint {
                    self.lastDiscoveredEndpoint = endpoint
                    if self.connection == nil {
                        self.connect(to: endpoint)
                    }
                } else {
                    self.lastDiscoveredEndpoint = nil
                    if self.connection == nil {
                        self.connectionState = .searching
                    }
                }
            }
        }

        browser.start(queue: .main)
    }

    private func connect(to endpoint: NWEndpoint) {
        reconnectTask?.cancel()
        reconnectTask = nil
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil

        let previousConnection = connection
        connection = nil
        previousConnection?.cancel()

        let displayName = Self.endpointLabel(endpoint)
        connectionState = .connecting(displayName)
        activeEndpoint = endpoint
        frameDecoder.reset()

        let parameters = Self.makeTCPParameters()
        let connection = NWConnection(to: endpoint, using: parameters)
        self.connection = connection

        connectTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(Self.connectTimeoutSeconds * 1000)))
            guard !Task.isCancelled, let self, self.connection === connection, !self.connectionState.isConnected else {
                return
            }
            self.connectTimeoutTask = nil
            self.lastDiscoveredEndpoint = nil
            self.connection = nil
            self.activeEndpoint = nil
            self.frameDecoder.reset()
            connection.cancel()
            self.cancelPendingWaiters(with: CompanionClientError.timeout("连接 Mac"))

            guard self.isStarted else {
                self.connectionState = .idle
                return
            }
            self.browser?.cancel()
            self.browser = nil
            self.connectionState = .disconnected("连接 \(displayName) 超时")
            self.scheduleReconnect()
        }

        connection.stateUpdateHandler = { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self, self.connection === connection else { return }
                switch newState {
                case .ready:
                    self.connectTimeoutTask?.cancel()
                    self.connectTimeoutTask = nil
                    self.connectionState = .connected(displayName)
                    self.lastErrorMessage = nil
                    self.receiveLoop(on: connection)
                    #if os(iOS)
                    if UIApplication.shared.applicationState != .active && self.autoSidecarAttachEnabled {
                        Task { @MainActor [weak self] in
                            guard let self, self.connectionState.isConnected else { return }
                            if let frame = try? WireCodec.encode(ClientStatusMessage(appState: "background", wantsSidecarCheck: true)) {
                                try? await self.sendFrame(frame)
                            }
                        }
                    }
                    #endif
                case .waiting(let error):
                    self.connectionState = .connecting("\(displayName) (\(error.localizedDescription))")
                case .failed(let error):
                    self.handleDisconnect(reason: error.localizedDescription)
                case .cancelled:
                    self.handleDisconnect(reason: "连接已关闭")
                default:
                    break
                }
            }
        }

        connection.start(queue: .main)
    }

    private func handleDisconnect(reason: String) {
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        connection = nil
        activeEndpoint = nil
        frameDecoder.reset()
        cancelPendingWaiters(with: CompanionClientError.connectionClosed)

        guard isStarted else {
            connectionState = .idle
            return
        }
        connectionState = .disconnected(reason)
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard isStarted, reconnectTask == nil else { return }
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, self.isStarted, !Task.isCancelled else { return }
            self.reconnectTask = nil
            if self.connection == nil {
                if let endpoint = self.lastDiscoveredEndpoint {
                    self.connect(to: endpoint)
                } else if self.browser == nil {
                    self.startBrowsing()
                }
            }
        }
    }

    private func receiveLoop(on activeConnection: NWConnection) {
        activeConnection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] content, _, isComplete, error in
            Task { @MainActor [weak self] in
                guard let self, self.connection === activeConnection else { return }

                if let content, !content.isEmpty {
                    do {
                        self.frameDecoder.append(content)
                        let frames = try self.frameDecoder.drainFrames()
                        for frame in frames {
                            self.handleIncomingFrame(frame)
                        }
                    } catch {
                        self.lastErrorMessage = "协议解析错误：\(error.localizedDescription)"
                        activeConnection.cancel()
                        return
                    }
                }

                if let error {
                    self.handleDisconnect(reason: error.localizedDescription)
                    return
                }

                if isComplete {
                    self.handleDisconnect(reason: "Mac 端关闭连接")
                    return
                }

                self.receiveLoop(on: activeConnection)
            }
        }
    }

    private func handleIncomingFrame(_ frame: WireFrame) {
        do {
            let message = try WireCodec.decodeMacMessage(from: frame)
            switch message {
            case .emitAck(let ack):
                if let id = ack.measurementID, id != activeMeasurementID {
                    return
                }
                emitAckTimeoutTask?.cancel()
                emitAckTimeoutTask = nil
                if let continuation = emitAckContinuation {
                    emitAckContinuation = nil
                    continuation.resume(returning: ack)
                }

            case .measureResult(let result):
                if let id = result.measurementID, id != activeMeasurementID {
                    return
                }
                latestResult = result
                measureResultTimeoutTask?.cancel()
                measureResultTimeoutTask = nil
                if let continuation = measureResultContinuation {
                    measureResultContinuation = nil
                    continuation.resume(returning: result)
                }

            case .remoteTrigger(let msg):
                let isSidecarAttach = (msg.triggerReason == "sidecar_attached")
                if isSidecarAttach {
                    guard autoSidecarAttachEnabled else { return }
                } else {
                    guard remoteTriggerEnabled else { return }
                }
                let reason: TriggerReason = isSidecarAttach ? .sidecarAttached : .remoteTrigger
                let quiet = msg.preferQuietEmit ?? isSidecarAttach
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if isSidecarAttach && !self.autoSidecarAttachEnabled { return }
                    if !isSidecarAttach && !self.remoteTriggerEnabled { return }
                    await self.triggerMeasurementIfReady(
                        yawDeltaDeg: 0.0,
                        reason: reason,
                        preferQuietEmit: quiet
                    )
                }
            }
        } catch {
            lastErrorMessage = "消息解码失败：\(error.localizedDescription)"
        }
    }

    private func sendFrame(_ data: Data) async throws {
        guard let activeConnection = connection else {
            throw CompanionClientError.notConnected
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            activeConnection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            })
        }
    }

    /// Registers the `emit_ack` continuation BEFORE sending so fast responses can never race.
    private func sendAndWaitForEmitAck(_ data: Data, timeoutSeconds: TimeInterval) async throws -> EmitAckMessage {
        guard let activeConnection = connection else {
            throw CompanionClientError.notConnected
        }
        return try await withCheckedThrowingContinuation { continuation in
            emitAckContinuation = continuation
            emitAckTimeoutTask?.cancel()
            emitAckTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
                guard !Task.isCancelled, let self, let pending = self.emitAckContinuation else { return }
                self.emitAckContinuation = nil
                pending.resume(throwing: CompanionClientError.timeout("emit_ack"))
            }
            activeConnection.send(content: data, completion: .contentProcessed { [weak self] error in
                guard let error else { return }
                Task { @MainActor [weak self] in
                    guard let self, let pending = self.emitAckContinuation else { return }
                    self.emitAckContinuation = nil
                    self.emitAckTimeoutTask?.cancel()
                    self.emitAckTimeoutTask = nil
                    pending.resume(throwing: error)
                }
            })
        }
    }

    /// Registers the `measure_result` continuation BEFORE sending so fast responses can never race.
    private func sendAndWaitForMeasureResult(_ data: Data, timeoutSeconds: TimeInterval) async throws -> MeasureResultMessage {
        guard let activeConnection = connection else {
            throw CompanionClientError.notConnected
        }
        return try await withCheckedThrowingContinuation { continuation in
            measureResultContinuation = continuation
            measureResultTimeoutTask?.cancel()
            measureResultTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
                guard !Task.isCancelled, let self, let pending = self.measureResultContinuation else { return }
                self.measureResultContinuation = nil
                pending.resume(throwing: CompanionClientError.timeout("measure_result"))
            }
            activeConnection.send(content: data, completion: .contentProcessed { [weak self] error in
                guard let error else { return }
                Task { @MainActor [weak self] in
                    guard let self, let pending = self.measureResultContinuation else { return }
                    self.measureResultContinuation = nil
                    self.measureResultTimeoutTask?.cancel()
                    self.measureResultTimeoutTask = nil
                    pending.resume(throwing: error)
                }
            })
        }
    }

    private func cancelPendingWaiters(with error: Error) {
        activeMeasurementID = nil
        emitAckTimeoutTask?.cancel()
        emitAckTimeoutTask = nil
        if let ack = emitAckContinuation {
            emitAckContinuation = nil
            ack.resume(throwing: error)
        }

        measureResultTimeoutTask?.cancel()
        measureResultTimeoutTask = nil
        if let result = measureResultContinuation {
            measureResultContinuation = nil
            result.resume(throwing: error)
        }
    }

    private static func endpointLabel(_ endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .service(let name, _, _, _):
            return name
        case .hostPort(let host, _):
            return "\(host)"
        default:
            return endpoint.debugDescription
        }
    }
}
