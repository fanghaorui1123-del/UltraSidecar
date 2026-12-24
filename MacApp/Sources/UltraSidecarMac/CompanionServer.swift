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
        public var targetBoostVolume: Float = 0.85
    }

    private static let maxConnections = 8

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
    private var lastSidecarConnected = false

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

    public var targetBoostVolume: Float {
        get { currentConfig().targetBoostVolume }
        set { updateConfig { $0.targetBoostVolume = max(0.05, min(1.0, newValue)) } }
    }

    public init() {}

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

    public func start() throws {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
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
        queue.async { [weak self] in
            guard let self else { return }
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
        lastSidecarConnected = (arranger.findSidecarDisplay() != nil)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let connected = (self.arranger.findSidecarDisplay() != nil)
            if connected && !self.lastSidecarConnected {
                self.emitLog("检测到随航连接 -> 自动触发后台 iPad 测位")
                self.sendRemoteTrigger()
            }
            self.lastSidecarConnected = connected
        }
        timer.resume()
        sidecarTimer = timer
    }

    /// Asks all connected iPad companions to start a measurement immediately.
    public func sendRemoteTrigger() {
        queue.async { [weak self] in
            guard let self else { return }
            guard !self.connections.isEmpty else {
                self.emitLog("没有已连接的 iPad 伴侣端")
                return
            }
            let hdr = WireProtocol.Header(type: "remote_trigger")
            guard let frame = try? WireProtocol.encodeFrame(header: hdr) else { return }
            for conn in self.connections.values {
                conn.send(content: frame, completion: .contentProcessed { _ in })
            }
            self.emitLog("已向 iPad 发送远程测位指令")
        }
    }

    /// Standalone test emit directly from Mac menu bar (verifies built-in speaker + volume boost/restore).
    public func testEmit() {
        let cfg = currentConfig()
        emitQueue.async { [weak self] in
            guard let self else { return }
            do {
                let dev = try self.emitter.emit(
                    gain: 0.55,
                    preferBuiltIn: true,
                    boostVolume: cfg.boostVolumeOnMeasure,
                    targetVolume: cfg.targetBoostVolume,
                    allowUnmute: cfg.allowUnmuteOnMeasure
                )
                self.emitLog("测试发射完成 (\(dev.name), 音量保护=\(cfg.boostVolumeOnMeasure ? "开" : "关"), 自动解静音=\(cfg.allowUnmuteOnMeasure ? "开" : "关"))")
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
                    self.handle(header: header, payload: Data(), on: conn)
                    self.readNextFrame(on: conn)
                }
            }
        }
    }

    private func finiteOptional(_ value: Double?, range: ClosedRange<Double>) -> Double? {
        guard let v = value, v.isFinite, range.contains(v) else { return nil }
        return v
    }

    private func handle(header: WireProtocol.Header, payload: Data, on conn: NWConnection) {
        let cfg = currentConfig()
        switch header.type {
        case "trigger_emit":
            let delayMs = max(0, min(header.delayMs ?? 120, 1000))
            // Mac local policy always takes precedence over remote client request
            let boost = cfg.boostVolumeOnMeasure && (header.boostVolume ?? true)
            let requestedVol = (header.targetVolume?.isFinite == true) ? header.targetVolume! : cfg.targetBoostVolume
            let targetVol = max(0.05, min(requestedVol, cfg.targetBoostVolume))
            let requestedGain = (header.gain?.isFinite == true) ? header.gain! : 0.55
            let gain = max(0.05, min(requestedGain, 1.0))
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
                        allowUnmute: cfg.allowUnmuteOnMeasure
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
                let outcome: ArrangeOutcome
                if autoArrange && result.position != .uncertain && result.validPairs >= 2 && result.confidence >= 0.55 {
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
            }

        default:
            break
        }
    }
}
