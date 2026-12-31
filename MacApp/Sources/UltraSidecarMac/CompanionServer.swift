import AppKit
import Foundation
import Network
import UltraSidecarCore

public protocol CompanionServerDelegate: AnyObject, Sendable {
    func serverDidUpdateConnectionCount(_ count: Int)
    func serverDidProduceMeasurement(_ result: MeasurementResult, arrangeOutcome: ArrangeOutcome)
    func serverDidLog(_ message: String)
}

public final class CompanionServer: @unchecked Sendable {
    public struct Config: Sendable {
        public var autoArrangeSidecar: Bool = true
        public var boostVolumeOnMeasure: Bool = true
        public var allowUnmuteOnMeasure: Bool = true
        public var quietModeFirst: Bool = true
        public var targetBoostVolume: Float = 1.0

        public init(
            autoArrangeSidecar: Bool = true,
            boostVolumeOnMeasure: Bool = true,
            allowUnmuteOnMeasure: Bool = true,
            quietModeFirst: Bool = true,
            targetBoostVolume: Float = 1.0
        ) {
            self.autoArrangeSidecar = autoArrangeSidecar
            self.boostVolumeOnMeasure = boostVolumeOnMeasure
            self.allowUnmuteOnMeasure = allowUnmuteOnMeasure
            self.quietModeFirst = quietModeFirst
            self.targetBoostVolume = targetBoostVolume
        }
    }

    private static let maxConnections = 8
    private static let maxSidecarAutoRetries = 2
    private static let maxUncertainRetries = 2

    private let queue = DispatchQueue(label: "com.ultrasidecar.mac.server")
    private let emitQueue = DispatchQueue(label: "com.ultrasidecar.mac.emit", qos: .userInteractive)
    private let analysisQueue = DispatchQueue(label: "com.ultrasidecar.mac.analysis", qos: .userInitiated)
    private let stateLock = NSLock()

    private var config = Config()
    private weak var _delegate: CompanionServerDelegate?
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    private let emitter = BuiltInAudioEmitter()
    private let analyzer = TDOAAnalyzer()
    private let arranger = SidecarArranger()
    private var sidecarTimer: DispatchSourceTimer?
    private var screenObserver: NSObjectProtocol?
    private var lastSidecarConnected = false

    /// Tracks whether the current Sidecar projection session still needs a valid initial measurement.
    /// Survives transient `en0 -> awdl0` socket resets during Sidecar bring-up so reconnecting iPads
    /// immediately receive the trigger without dropping the event.
    /// Adaptive SNR tracking: when the last successful measurement had strong SNR (> 80),
    /// subsequent quiet-mode triggers step down further to whisper-quiet (55% vol / 0.65 gain).
    private var lastReliableMinSnr: Double = 0.0
    private var pendingSidecarAutoMeasure = false
    private var sidecarRetryAttempt = 0
    private var uncertainRetryCount = 0
    private var sidecarTriggerWorkItem: DispatchWorkItem?
    private var uncertainRetryWorkItem: DispatchWorkItem?
    private var lastAutoTriggerAt: Date = .distantPast
    private var lastSuccessfulMeasureAt: Date = .distantPast
    private var lastUncertainAt: Date = .distantPast

    public weak var delegate: CompanionServerDelegate? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _delegate
        }
        set {
            stateLock.lock()
            _delegate = newValue
            stateLock.unlock()
        }
    }

    public var autoArrangeSidecar: Bool {
        get { currentConfig().autoArrangeSidecar }
        set { updateConfig { $0.autoArrangeSidecar = newValue } }
    }

    public var boostVolumeOnMeasure: Bool {
        get { currentConfig().boostVolumeOnMeasure }
        set { updateConfig { $0.boostVolumeOnMeasure = newValue } }
    }

    public var allowUnmuteOnMeasure: Bool {
        get { currentConfig().allowUnmuteOnMeasure }
        set { updateConfig { $0.allowUnmuteOnMeasure = newValue } }
    }

    public var quietModeFirst: Bool {
        get { currentConfig().quietModeFirst }
        set { updateConfig { $0.quietModeFirst = newValue } }
    }

    public var targetBoostVolume: Float {
        get { currentConfig().targetBoostVolume }
        set { updateConfig { $0.targetBoostVolume = max(0.05, min(1.0, newValue)) } }
    }

    public init(config: Config = Config()) {
        self.config = config
    }

    public func currentConfig() -> Config {
        stateLock.lock()
        defer { stateLock.unlock() }
        return config
    }

    private func updateConfig(_ mutate: (inout Config) -> Void) {
        stateLock.lock()
        mutate(&config)
        stateLock.unlock()
    }

    private func emitLog(_ message: String) {
        delegate?.serverDidLog(message)
    }

    public func restorePreviousLayout() -> ArrangeOutcome {
        let outcome = arranger.restorePreviousLayout()
        switch outcome {
        case .moved:
            emitLog("已恢复上次随航屏幕布局")
        case .alreadyAligned:
            emitLog("随航屏幕已处于上次位置")
        case .notFound:
            emitLog("没有可恢复的历史布局或随航未连接")
        case .failed:
            emitLog("恢复随航屏幕布局失败")
        case .uncertain:
            break
        }
        return outcome
    }

    private static func makeTCPParameters() -> NWParameters {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 3
        tcpOptions.keepaliveInterval = 2
        tcpOptions.keepaliveCount = 3
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = true
        return params
    }

    public func start() throws {
        let params = Self.makeTCPParameters()
        let listener = try NWListener(using: params)
        listener.service = NWListener.Service(
            name: Host.current().localizedName ?? "MacBook",
            type: WireProtocol.bonjourServiceType,
            domain: WireProtocol.bonjourDomain
        )

        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.emitLog("Bonjour 服务已就绪 (\(WireProtocol.bonjourServiceType))")
            case .failed(let error):
                self?.emitLog("服务启动失败: \(error.localizedDescription)")
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] conn in
            self?.accept(conn)
        }

        self.listener = listener
        listener.start(queue: queue)
        startSidecarWatcher()
    }

    public func stop() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.sidecarTriggerWorkItem?.cancel()
            self.sidecarTriggerWorkItem = nil
            self.uncertainRetryWorkItem?.cancel()
            self.uncertainRetryWorkItem = nil
            self.sidecarTimer?.cancel()
            self.sidecarTimer = nil
            self.listener?.cancel()
            self.listener = nil
            for conn in self.connections.values {
                conn.cancel()
            }
            self.connections.removeAll()
        }
    }

    private func startSidecarWatcher() {
        let initiallyConnected = (arranger.findSidecarDisplay() != nil)
        queue.async { [weak self] in
            guard let self else { return }
            self.lastSidecarConnected = initiallyConnected
            if initiallyConnected {
                // If UltraSidecarMac starts while Sidecar is already projecting, queue an initial check.
                self.pendingSidecarAutoMeasure = true
                self.sidecarRetryAttempt = 0
                self.schedulePendingSidecarTrigger(afterSeconds: 0.65)
            }
        }

        // Instant event-driven notification whenever macOS attaches/detaches a Sidecar virtual display.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.queue.async { [weak self] in
                self?.evaluateSidecarDisplayState(source: "screen-notification")
            }
        }

        // Lightweight fallback poll in case a virtual display attaches before AppKit posts screen notification.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1.5, repeating: 1.5)
        timer.setEventHandler { [weak self] in
            self?.evaluateSidecarDisplayState(source: "poll")
        }
        timer.resume()
        sidecarTimer = timer
    }

    private func evaluateSidecarDisplayState(source: String) {
        let connected = (arranger.findSidecarDisplay() != nil)
        if connected && !lastSidecarConnected {
            lastSidecarConnected = true
            pendingSidecarAutoMeasure = true
            sidecarRetryAttempt = 0
            emitLog("检测到随航投屏已接入 (\(source)) -> 准备无感自动测位")
            // Allow 0.55s for AWDL interface & Continuity audio route handover to settle.
            schedulePendingSidecarTrigger(afterSeconds: 0.55)
        } else if !connected && lastSidecarConnected {
            lastSidecarConnected = false
            pendingSidecarAutoMeasure = false
            sidecarRetryAttempt = 0
            sidecarTriggerWorkItem?.cancel()
            sidecarTriggerWorkItem = nil
            emitLog("随航投屏已断开")
        }
    }

    private func schedulePendingSidecarTrigger(afterSeconds delay: TimeInterval) {
        sidecarTriggerWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.pendingSidecarAutoMeasure else { return }
            guard self.arranger.findSidecarDisplay() != nil else {
                self.pendingSidecarAutoMeasure = false
                return
            }
            guard !self.connections.isEmpty else {
                self.emitLog("随航已接入，等待 iPad 伴侣端重连 (awdl0/Wi-Fi) 后立即自动测位...")
                return
            }
            let now = Date()
            if now.timeIntervalSince(self.lastAutoTriggerAt) < 1.1 {
                return
            }
            self.lastAutoTriggerAt = now
            let useQuiet = self.currentConfig().quietModeFirst && (self.sidecarRetryAttempt == 0)
            self.sendRemoteTriggerOnQueue(
                reason: "sidecar_attached",
                sidecarActive: true,
                preferQuietEmit: useQuiet
            )
        }
        sidecarTriggerWorkItem = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Asks all connected iPad companions to start a measurement immediately.
    public func sendRemoteTrigger(reason: String = "manual", preferQuietEmit: Bool = false) {
        queue.async { [weak self] in
            guard let self else { return }
            let sidecarActive = (self.arranger.findSidecarDisplay() != nil)
            self.sendRemoteTriggerOnQueue(
                reason: reason,
                sidecarActive: sidecarActive,
                preferQuietEmit: preferQuietEmit
            )
        }
    }

    private func sendRemoteTriggerOnQueue(
        reason: String,
        sidecarActive: Bool,
        preferQuietEmit: Bool
    ) {
        guard !connections.isEmpty else {
            emitLog("没有已连接的 iPad 伴侣端")
            return
        }
        var hdr = WireProtocol.Header(type: "remote_trigger")
        hdr.triggerReason = reason
        hdr.sidecarActive = sidecarActive
        hdr.preferQuietEmit = preferQuietEmit
        guard let frame = try? WireProtocol.encodeFrame(header: hdr) else { return }
        for conn in connections.values {
            conn.send(content: frame, completion: .contentProcessed { _ in })
        }
        let modeLabel = preferQuietEmit ? "无感温和模式" : "标准增强模式"
        emitLog("已向 iPad 发送远程测位指令 (原因=\(reason), \(modeLabel))")
    }

    /// Standalone test emit directly from Mac menu bar (verifies built-in speaker + volume boost/restore).
    public func testEmit() {
        let cfg = currentConfig()
        emitQueue.async { [weak self] in
            guard let self else { return }
            do {
                let vol = cfg.quietModeFirst ? min(cfg.targetBoostVolume, AcousticConfig.quietTargetVolume) : cfg.targetBoostVolume
                let gain: Float = cfg.quietModeFirst ? AcousticConfig.quietEmitGain : 0.90
                let dev = try self.emitter.emit(
                    gain: gain,
                    preferBuiltIn: true,
                    boostVolume: cfg.boostVolumeOnMeasure,
                    targetVolume: vol,
                    allowUnmute: cfg.allowUnmuteOnMeasure,
                    avoidBlastingActiveAudio: true
                )
                self.emitLog("测试发射完成 (\(dev.name), 音量保护=\(cfg.boostVolumeOnMeasure ? "开" : "关"), 无感优先=\(cfg.quietModeFirst ? "开" : "关"))")
            } catch {
                self.emitLog("测试发射失败: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Connection Framing

    private func accept(_ conn: NWConnection) {
        guard connections.count < Self.maxConnections else {
            emitLog("拒绝多余连接: 已达到上限 \(Self.maxConnections)")
            conn.cancel()
            return
        }

        let id = ObjectIdentifier(conn)
        connections[id] = conn
        delegate?.serverDidUpdateConnectionCount(connections.count)
        emitLog("iPad 已连接: \(conn.endpoint)")

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                // If Sidecar just attached and dropped the old en0 socket while bringing up awdl0,
                // catch up immediately as soon as the new connection becomes ready!
                if self.arranger.findSidecarDisplay() != nil {
                    self.lastSidecarConnected = true
                    if self.pendingSidecarAutoMeasure {
                        self.emitLog("iPad 重连就绪且随航在线 -> 自动补发随航测位")
                        self.schedulePendingSidecarTrigger(afterSeconds: 0.45)
                    }
                }
            case .failed, .cancelled:
                self.connections.removeValue(forKey: id)
                self.delegate?.serverDidUpdateConnectionCount(self.connections.count)
                self.emitLog("iPad 连接已断开")
            default:
                break
            }
        }
        conn.start(queue: queue)
        readNextFrame(on: conn)
    }

    private func readNextFrame(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error = error {
                self.emitLog("读取帧头错误: \(error.localizedDescription)")
                conn.cancel()
                return
            }
            guard let data, data.count == 4 else {
                if isComplete { conn.cancel() }
                return
            }
            let headerLen = data.withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self))) }
            guard headerLen > 0, headerLen <= WireProtocol.maxHeaderBytes else {
                conn.cancel()
                return
            }
            conn.receive(minimumIncompleteLength: headerLen, maximumLength: headerLen) { [weak self] hdrData, _, _, err in
                guard let self, err == nil, let hdrData, hdrData.count == headerLen else {
                    conn.cancel()
                    return
                }
                guard let header = try? WireProtocol.decodeHeader(from: hdrData), header.payloadBytes >= 0 else {
                    conn.cancel()
                    return
                }
                if header.payloadBytes > 0 {
                    guard header.payloadBytes <= WireProtocol.maxPayloadBytes else {
                        self.emitLog("拒绝过大的负载: \(header.payloadBytes) bytes")
                        conn.cancel()
                        return
                    }
                    conn.receive(minimumIncompleteLength: header.payloadBytes, maximumLength: header.payloadBytes) { [weak self] payload, _, _, pErr in
                        guard let self, pErr == nil, let payload, payload.count == header.payloadBytes else {
                            conn.cancel()
                            return
                        }
                        self.handle(header: header, payload: payload, on: conn)
                        self.readNextFrame(on: conn)
                    }
                } else {
                    self.handle(header: header, payload: payloadOrEmpty(), on: conn)
                    self.readNextFrame(on: conn)
                }
            }
        }
    }

    private func payloadOrEmpty() -> Data { Data() }

    private func finiteOptional(_ value: Double?, range: ClosedRange<Double>) -> Double? {
        guard let v = value, v.isFinite, range.contains(v) else { return nil }
        return v
    }

    private func handle(header: WireProtocol.Header, payload: Data, on conn: NWConnection) {
        let cfg = currentConfig()
        switch header.type {
        case "client_status":
            // Sent by iPad when transitioning to background (e.g. preempted by Sidecar projection)
            // or verifying session state after a path change.
            let sidecarActive = (arranger.findSidecarDisplay() != nil)
            if sidecarActive && !lastSidecarConnected {
                lastSidecarConnected = true
                pendingSidecarAutoMeasure = true
                sidecarRetryAttempt = 0
            }
            if sidecarActive, header.wantsSidecarCheck == true {
                let sinceLastSuccess = Date().timeIntervalSince(lastSuccessfulMeasureAt)
                if pendingSidecarAutoMeasure || sinceLastSuccess > 6.0 {
                    pendingSidecarAutoMeasure = true
                    emitLog("收到 iPad 后台随航自检 (\(header.appState ?? "background")) -> 随航在线，立即触发测位")
                    schedulePendingSidecarTrigger(afterSeconds: 0.25)
                }
            }

        case "trigger_emit":
            let delayMs = max(0, min(header.delayMs ?? 120, 1000))
            // Mac local policy always takes precedence over remote client request
            let boost = cfg.boostVolumeOnMeasure && (header.boostVolume ?? true)
            let useQuiet = cfg.quietModeFirst && (header.preferQuietEmit ?? false)

            let requestedVol = (header.targetVolume?.isFinite == true) ? header.targetVolume! : cfg.targetBoostVolume
            let useWhisper = useQuiet && lastReliableMinSnr >= 80.0
            let quietVolCap = useWhisper ? AcousticConfig.whisperTargetVolume : AcousticConfig.quietTargetVolume
            let cappedMaxVol = useQuiet ? min(cfg.targetBoostVolume, quietVolCap) : cfg.targetBoostVolume
            let targetVol = max(0.05, min(requestedVol, cappedMaxVol))

            let quietGainCap: Float = useWhisper ? AcousticConfig.whisperEmitGain : AcousticConfig.quietEmitGain
            let defaultGain: Float = useQuiet ? quietGainCap : 0.90
            let requestedGain = (header.gain?.isFinite == true) ? header.gain! : defaultGain
            let cappedGain = useQuiet ? min(requestedGain, quietGainCap) : requestedGain
            let gain = max(0.05, min(cappedGain, 1.0))
            let measurementID = header.measurementID

            emitQueue.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                guard let self else { return }
                var ack = WireProtocol.Header(type: "emit_ack")
                ack.measurementID = measurementID
                do {
                    let dev = try self.emitter.emit(
                        gain: gain,
                        preferBuiltIn: true,
                        boostVolume: boost,
                        targetVolume: targetVol,
                        allowUnmute: cfg.allowUnmuteOnMeasure,
                        avoidBlastingActiveAudio: true
                    )
                    ack.ok = true
                    ack.device = dev.name
                } catch {
                    ack.ok = false
                    ack.device = ""
                    ack.error = error.localizedDescription
                }
                if let frame = try? WireProtocol.encodeFrame(header: ack) {
                    conn.send(content: frame, completion: .contentProcessed { _ in })
                }
            }

        case "analyze_pcm":
            let sr = header.sampleRate ?? 48_000.0
            guard sr.isFinite, sr >= 40_000, sr <= 96_000,
                  payload.count >= 4,
                  payload.count <= WireProtocol.maxPayloadBytes,
                  payload.count % MemoryLayout<Float>.size == 0 else {
                emitLog("忽略无效 analyze_pcm 请求 (sr=\(sr), bytes=\(payload.count))")
                return
            }
            let yaw = finiteOptional(header.yawDeltaDeg, range: -3600...3600)
            let pitch = finiteOptional(header.pitchDeg, range: -95...95)
            let altDelta = finiteOptional(header.altitudeDeltaM, range: -10...10)
            let measurementID = header.measurementID
            let autoArrange = cfg.autoArrangeSidecar

            analysisQueue.async { [weak self] in
                guard let self else { return }
                let sampleCount = payload.count / MemoryLayout<Float>.size
                var samples = [Float](repeating: 0, count: sampleCount)
                _ = samples.withUnsafeMutableBytes { payload.copyBytes(to: $0, count: sampleCount * MemoryLayout<Float>.size) }

                let result = self.analyzer.analyze(
                    signal: samples,
                    sampleRate: sr,
                    yawDeltaDeg: yaw,
                    pitchDeg: pitch,
                    altitudeDeltaM: altDelta
                )
                let isReliable = (result.position != .uncertain && result.validPairs >= 2 && result.confidence >= 0.55)
                let outcome: ArrangeOutcome
                if autoArrange && isReliable {
                    outcome = self.arranger.arrangeSidecar(to: result.position)
                } else {
                    outcome = result.position == .uncertain ? .uncertain : .notFound
                }

                var resp = WireProtocol.Header(type: "measure_result")
                resp.measurementID = measurementID
                resp.position = result.position.rawValue
                resp.confidence = result.confidence
                resp.deltaMs = result.deltaMs
                resp.deltaSamples = result.deltaSamples
                resp.pathDiffCm = result.pathDiffCm
                resp.snrLeft = result.snrLeft
                resp.snrRight = result.snrRight
                resp.validPairs = result.validPairs
                resp.sidecarMoved = (outcome == .moved)
                resp.verticalPosition = result.verticalPosition?.rawValue
                resp.verticalSource = result.verticalSource
                resp.pitchDeg = result.pitchDeg
                resp.altitudeDeltaM = result.altitudeDeltaM

                if let frame = try? WireProtocol.encodeFrame(header: resp) {
                    conn.send(content: frame, completion: .contentProcessed { _ in })
                }
                self.delegate?.serverDidProduceMeasurement(result, arrangeOutcome: outcome)

                self.queue.async { [weak self] in
                    guard let self else { return }
                    if isReliable {
                        self.lastSuccessfulMeasureAt = Date()
                        self.lastReliableMinSnr = min(result.snrLeft, result.snrRight)
                        self.pendingSidecarAutoMeasure = false
                        self.sidecarRetryAttempt = 0
                        self.uncertainRetryCount = 0
                        self.sidecarTriggerWorkItem?.cancel()
                        self.sidecarTriggerWorkItem = nil
                        self.uncertainRetryWorkItem?.cancel()
                        self.uncertainRetryWorkItem = nil
                    } else if self.pendingSidecarAutoMeasure,
                              self.arranger.findSidecarDisplay() != nil,
                              self.sidecarRetryAttempt < Self.maxSidecarAutoRetries {
                        self.sidecarRetryAttempt += 1
                        let retryDelay: TimeInterval = self.sidecarRetryAttempt == 1 ? 1.2 : 2.0
                        self.emitLog("随航初次测位未锁定，将在 \(String(format: "%.1f", retryDelay))s 后自动增强重试 (\(self.sidecarRetryAttempt)/\(Self.maxSidecarAutoRetries))")
                        self.schedulePendingSidecarTrigger(afterSeconds: retryDelay)
                    } else {
                        self.lastReliableMinSnr = 0.0
                        if self.pendingSidecarAutoMeasure {
                            self.pendingSidecarAutoMeasure = false
                        }
                        // Universal auto-retry for ANY uncertain measurement (works for both old and new iPad IPA!)
                        let now = Date()
                        if now.timeIntervalSince(self.lastUncertainAt) > 12.0 {
                            self.uncertainRetryCount = 0
                        }
                        self.lastUncertainAt = now
                        if !self.connections.isEmpty, self.uncertainRetryCount < Self.maxUncertainRetries {
                            self.uncertainRetryCount += 1
                            let attempt = self.uncertainRetryCount
                            let retryDelay: TimeInterval = attempt == 1 ? 1.0 : 1.8
                            self.emitLog("测位结果不确定，将在 \(String(format: "%.1f", retryDelay))s 后自动增强重测 (\(attempt)/\(Self.maxUncertainRetries))")
                            self.uncertainRetryWorkItem?.cancel()
                            let item = DispatchWorkItem { [weak self] in
                                guard let self, !self.connections.isEmpty else { return }
                                let sidecarActive = (self.arranger.findSidecarDisplay() != nil)
                                self.sendRemoteTriggerOnQueue(
                                    reason: "uncertain_retry",
                                    sidecarActive: sidecarActive,
                                    preferQuietEmit: false
                                )
                            }
                            self.uncertainRetryWorkItem = item
                            self.queue.asyncAfter(deadline: .now() + retryDelay, execute: item)
                        }
                    }
                }
            }

        default:
            break
        }
    }
}
