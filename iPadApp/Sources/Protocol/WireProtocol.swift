import Foundation

/// Shared TCP framing and JSON message definitions for the UltraSidecar protocol.
///
/// Frame layout:
/// `[4-byte UInt32 big-endian headerLen][UTF-8 JSON header][optional raw payload of header.payloadBytes]`
public enum WireProtocol {
    public static let bonjourServiceType = "_ultrasidecar._tcp"
    public static let bonjourDomain = "local."

    public static let headerLengthFieldBytes = 4
    public static let maxHeaderBytes = 64 * 1024
    public static let maxPayloadBytes = 4 * 1024 * 1024

    public static let defaultSampleRate: Double = 48_000.0
    public static let defaultCaptureDurationSeconds: TimeInterval = 0.80
    public static let defaultEmitDelayMs: Int = 60
    public static let defaultTargetVolume: Float = 1.0
    public static let defaultEmitGain: Float = 0.90
    public static let quietTargetVolume: Float = 0.70
    public static let quietEmitGain: Float = 0.75
}

public enum MessageType: String, Codable, Sendable, Equatable {
    case triggerEmit = "trigger_emit"
    case emitAck = "emit_ack"
    case analyzePCM = "analyze_pcm"
    case measureResult = "measure_result"
    case remoteTrigger = "remote_trigger"
    case clientStatus = "client_status"
}

public enum DetectedPosition: String, Codable, Sendable, Equatable {
    case left
    case right
    case top
    case bottom
    case center
    case uncertain

    public var displayTitle: String {
        switch self {
        case .left:
            return "左侧"
        case .right:
            return "右侧"
        case .top:
            return "正上方"
        case .bottom:
            return "正下方"
        case .center:
            return "居中"
        case .uncertain:
            return "不确定"
        }
    }

    public var englishLabel: String {
        rawValue.capitalized
    }
}

public enum VerticalPosition: String, Codable, Sendable, Equatable {
    case above
    case below
    case level
    case unknown

    public var displayTitle: String {
        switch self {
        case .above:
            return "高于 Mac"
        case .below:
            return "低于 Mac"
        case .level:
            return "与 Mac 接近齐平"
        case .unknown:
            return "高度未知"
        }
    }
}

public protocol WireMessage: Codable, Sendable, Equatable {
    var type: MessageType { get }
    var payloadBytes: Int { get }
}

// MARK: - iPad -> Mac

public struct TriggerEmitMessage: WireMessage {
    public let type: MessageType
    public let measurementID: String?
    public let delayMs: Int
    public let boostVolume: Bool
    public let targetVolume: Double
    public let gain: Double
    public let preferQuietEmit: Bool?
    public let payloadBytes: Int

    public init(
        measurementID: String? = nil,
        delayMs: Int = WireProtocol.defaultEmitDelayMs,
        boostVolume: Bool = true,
        targetVolume: Double = Double(WireProtocol.defaultTargetVolume),
        gain: Double = Double(WireProtocol.defaultEmitGain),
        preferQuietEmit: Bool? = nil,
        payloadBytes: Int = 0
    ) {
        self.type = .triggerEmit
        self.measurementID = measurementID
        self.delayMs = delayMs
        self.boostVolume = boostVolume
        self.targetVolume = targetVolume
        self.gain = gain
        self.preferQuietEmit = preferQuietEmit
        self.payloadBytes = payloadBytes
    }
}

public struct ClientStatusMessage: WireMessage {
    public let type: MessageType
    public let appState: String
    public let wantsSidecarCheck: Bool
    public let payloadBytes: Int

    public init(
        appState: String,
        wantsSidecarCheck: Bool = true,
        payloadBytes: Int = 0
    ) {
        self.type = .clientStatus
        self.appState = appState
        self.wantsSidecarCheck = wantsSidecarCheck
        self.payloadBytes = payloadBytes
    }
}

public struct AnalyzePCMMessage: WireMessage {
    public let type: MessageType
    public let measurementID: String?
    public let sampleRate: Double
    public let yawDeltaDeg: Double
    public let pitchDeg: Double?
    public let altitudeDeltaM: Double?
    public let payloadBytes: Int

    public init(
        measurementID: String? = nil,
        sampleRate: Double,
        yawDeltaDeg: Double,
        pitchDeg: Double? = nil,
        altitudeDeltaM: Double? = nil,
        payloadBytes: Int
    ) {
        self.type = .analyzePCM
        self.measurementID = measurementID
        self.sampleRate = sampleRate
        self.yawDeltaDeg = yawDeltaDeg
        self.pitchDeg = pitchDeg
        self.altitudeDeltaM = altitudeDeltaM
        self.payloadBytes = payloadBytes
    }
}

// MARK: - Mac -> iPad

public struct EmitAckMessage: WireMessage {
    public let type: MessageType
    public let measurementID: String?
    public let ok: Bool
    public let device: String
    public let error: String?
    public let payloadBytes: Int

    public init(
        measurementID: String? = nil,
        ok: Bool,
        device: String,
        error: String? = nil,
        payloadBytes: Int = 0
    ) {
        self.type = .emitAck
        self.measurementID = measurementID
        self.ok = ok
        self.device = device
        self.error = error
        self.payloadBytes = payloadBytes
    }
}

public struct MeasureResultMessage: WireMessage {
    public let type: MessageType
    public let measurementID: String?
    public let position: DetectedPosition
    public let confidence: Double
    public let deltaMs: Double
    public let deltaSamples: Double
    public let pathDiffCm: Double
    public let snrLeft: Double
    public let snrRight: Double
    public let validPairs: Int
    public let sidecarMoved: Bool
    public let verticalPosition: VerticalPosition?
    public let verticalSource: String?
    public let pitchDeg: Double?
    public let altitudeDeltaM: Double?
    public let payloadBytes: Int

    public init(
        measurementID: String? = nil,
        position: DetectedPosition,
        confidence: Double,
        deltaMs: Double,
        deltaSamples: Double,
        pathDiffCm: Double,
        snrLeft: Double,
        snrRight: Double,
        validPairs: Int,
        sidecarMoved: Bool,
        verticalPosition: VerticalPosition? = nil,
        verticalSource: String? = nil,
        pitchDeg: Double? = nil,
        altitudeDeltaM: Double? = nil,
        payloadBytes: Int = 0
    ) {
        self.type = .measureResult
        self.measurementID = measurementID
        self.position = position
        self.confidence = confidence
        self.deltaMs = deltaMs
        self.deltaSamples = deltaSamples
        self.pathDiffCm = pathDiffCm
        self.snrLeft = snrLeft
        self.snrRight = snrRight
        self.validPairs = validPairs
        self.sidecarMoved = sidecarMoved
        self.verticalPosition = verticalPosition
        self.verticalSource = verticalSource
        self.pitchDeg = pitchDeg
        self.altitudeDeltaM = altitudeDeltaM
        self.payloadBytes = payloadBytes
    }
}

public struct RemoteTriggerMessage: WireMessage {
    public let type: MessageType
    public let triggerReason: String?
    public let sidecarActive: Bool?
    public let preferQuietEmit: Bool?
    public let payloadBytes: Int

    public init(
        triggerReason: String? = nil,
        sidecarActive: Bool? = nil,
        preferQuietEmit: Bool? = nil,
        payloadBytes: Int = 0
    ) {
        self.type = .remoteTrigger
        self.triggerReason = triggerReason
        self.sidecarActive = sidecarActive
        self.preferQuietEmit = preferQuietEmit
        self.payloadBytes = payloadBytes
    }
}

/// Union of messages an iPad client expects to receive from the Mac host.
public enum MacToIPadMessage: Sendable, Equatable {
    case emitAck(EmitAckMessage)
    case measureResult(MeasureResultMessage)
    case remoteTrigger(RemoteTriggerMessage)
}

/// Union of messages a Mac host expects to receive from the iPad client.
public enum IPadToMacMessage: Sendable, Equatable {
    case triggerEmit(TriggerEmitMessage)
    case analyzePCM(AnalyzePCMMessage, pcmData: Data)
    case clientStatus(ClientStatusMessage)
}

// MARK: - Framing & Codec

public struct WireFrame: Sendable, Equatable {
    public let headerData: Data
    public let payload: Data

    public init(headerData: Data, payload: Data = Data()) {
        self.headerData = headerData
        self.payload = payload
    }
}

public enum WireProtocolError: Error, LocalizedError, Sendable, Equatable {
    case headerTooLarge(Int)
    case zeroHeaderLength
    case payloadTooLarge(Int)
    case invalidHeaderPayloadCount(Int)
    case payloadLengthMismatch(expected: Int, actual: Int)
    case unexpectedMessageType(MessageType)
    case corruptedPCMByteCount(Int)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .headerTooLarge(let size):
            return "协议头过大 (\(size) bytes)"
        case .zeroHeaderLength:
            return "协议头长度不能为 0"
        case .payloadTooLarge(let size):
            return "音频负载过大 (\(size) bytes)"
        case .invalidHeaderPayloadCount(let count):
            return "无效的 payloadBytes (\(count))"
        case .payloadLengthMismatch(let expected, let actual):
            return "负载长度不匹配：期望 \(expected) bytes，实际 \(actual) bytes"
        case .unexpectedMessageType(let type):
            return "收到非预期消息类型：\(type.rawValue)"
        case .corruptedPCMByteCount(let count):
            return "PCM 字节数不是 4 的倍数 (\(count))"
        case .decodingFailed(let detail):
            return "JSON 解码失败：\(detail)"
        }
    }
}

private struct EnvelopeHeader: Decodable {
    let type: MessageType
    let payloadBytes: Int?
}

public enum WireCodec {
    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        JSONDecoder()
    }

    /// Encodes a message header and optional raw payload into a length-prefixed wire frame.
    public static func encode<T: WireMessage>(_ message: T, payload: Data = Data()) throws -> Data {
        guard message.payloadBytes == payload.count else {
            throw WireProtocolError.payloadLengthMismatch(expected: message.payloadBytes, actual: payload.count)
        }
        guard payload.count <= WireProtocol.maxPayloadBytes else {
            throw WireProtocolError.payloadTooLarge(payload.count)
        }

        let headerData = try makeEncoder().encode(message)
        guard !headerData.isEmpty else {
            throw WireProtocolError.zeroHeaderLength
        }
        guard headerData.count <= WireProtocol.maxHeaderBytes else {
            throw WireProtocolError.headerTooLarge(headerData.count)
        }

        var headerLengthBE = UInt32(headerData.count).bigEndian
        var framed = Data()
        framed.reserveCapacity(WireProtocol.headerLengthFieldBytes + headerData.count + payload.count)
        withUnsafeBytes(of: &headerLengthBE) { rawBuffer in
            framed.append(contentsOf: rawBuffer)
        }
        framed.append(headerData)
        framed.append(payload)
        return framed
    }

    /// Helper that encodes `analyze_pcm` alongside little-endian Float32 mono PCM samples.
    public static func encodeAnalyzePCM(
        samples: [Float],
        sampleRate: Double,
        yawDeltaDeg: Double,
        pitchDeg: Double? = nil,
        altitudeDeltaM: Double? = nil,
        measurementID: String? = nil
    ) throws -> Data {
        let pcmData = encodePCMFloat32LE(samples)
        let header = AnalyzePCMMessage(
            measurementID: measurementID,
            sampleRate: sampleRate,
            yawDeltaDeg: yawDeltaDeg,
            pitchDeg: pitchDeg,
            altitudeDeltaM: altitudeDeltaM,
            payloadBytes: pcmData.count
        )
        return try encode(header, payload: pcmData)
    }

    public static func peekEnvelope(from headerData: Data) throws -> (type: MessageType, payloadBytes: Int) {
        let envelope: EnvelopeHeader
        do {
            envelope = try makeDecoder().decode(EnvelopeHeader.self, from: headerData)
        } catch {
            throw WireProtocolError.decodingFailed(error.localizedDescription)
        }

        let payloadBytes = envelope.payloadBytes ?? 0
        guard payloadBytes >= 0 else {
            throw WireProtocolError.invalidHeaderPayloadCount(payloadBytes)
        }
        guard payloadBytes <= WireProtocol.maxPayloadBytes else {
            throw WireProtocolError.payloadTooLarge(payloadBytes)
        }
        return (envelope.type, payloadBytes)
    }

    public static func decodeHeader<T: Decodable>(_ type: T.Type, from headerData: Data) throws -> T {
        do {
            return try makeDecoder().decode(type, from: headerData)
        } catch {
            throw WireProtocolError.decodingFailed(error.localizedDescription)
        }
    }

    public static func decodeMacMessage(from frame: WireFrame) throws -> MacToIPadMessage {
        let envelope = try peekEnvelope(from: frame.headerData)
        switch envelope.type {
        case .emitAck:
            return .emitAck(try decodeHeader(EmitAckMessage.self, from: frame.headerData))
        case .measureResult:
            return .measureResult(try decodeHeader(MeasureResultMessage.self, from: frame.headerData))
        case .remoteTrigger:
            return .remoteTrigger(try decodeHeader(RemoteTriggerMessage.self, from: frame.headerData))
        case .triggerEmit, .analyzePCM, .clientStatus:
            throw WireProtocolError.unexpectedMessageType(envelope.type)
        }
    }

    public static func decodeIPadMessage(from frame: WireFrame) throws -> IPadToMacMessage {
        let envelope = try peekEnvelope(from: frame.headerData)
        switch envelope.type {
        case .triggerEmit:
            return .triggerEmit(try decodeHeader(TriggerEmitMessage.self, from: frame.headerData))
        case .clientStatus:
            return .clientStatus(try decodeHeader(ClientStatusMessage.self, from: frame.headerData))
        case .analyzePCM:
            let message = try decodeHeader(AnalyzePCMMessage.self, from: frame.headerData)
            guard message.payloadBytes == frame.payload.count else {
                throw WireProtocolError.payloadLengthMismatch(expected: message.payloadBytes, actual: frame.payload.count)
            }
            return .analyzePCM(message, pcmData: frame.payload)
        case .emitAck, .measureResult, .remoteTrigger:
            throw WireProtocolError.unexpectedMessageType(envelope.type)
        }
    }

    /// Encodes mono Float32 samples into tightly packed little-endian IEEE-754 bytes.
    public static func encodePCMFloat32LE(_ samples: [Float]) -> Data {
        var data = Data(count: samples.count * MemoryLayout<UInt32>.size)
        data.withUnsafeMutableBytes { rawBuffer in
            let out = rawBuffer.bindMemory(to: UInt32.self)
            for idx in samples.indices {
                out[idx] = samples[idx].bitPattern.littleEndian
            }
        }
        return data
    }

    /// Decodes tightly packed little-endian IEEE-754 Float32 mono PCM bytes.
    public static func decodePCMFloat32LE(_ data: Data) throws -> [Float] {
        let stride = MemoryLayout<UInt32>.size
        guard data.count.isMultiple(of: stride) else {
            throw WireProtocolError.corruptedPCMByteCount(data.count)
        }
        let sampleCount = data.count / stride
        var samples = [Float](repeating: 0, count: sampleCount)
        data.withUnsafeBytes { rawBuffer in
            for idx in 0..<sampleCount {
                let offset = idx * stride
                let b0 = UInt32(rawBuffer[offset])
                let b1 = UInt32(rawBuffer[offset + 1]) << 8
                let b2 = UInt32(rawBuffer[offset + 2]) << 16
                let b3 = UInt32(rawBuffer[offset + 3]) << 24
                let bits = b0 | b1 | b2 | b3
                samples[idx] = Float(bitPattern: bits)
            }
        }
        return samples
    }
}

/// Incremental TCP stream decoder that yields complete `WireFrame` values across arbitrary chunk boundaries.
public struct WireFrameDecoder: Sendable {
    private var buffer = Data()
    private var pendingHeaderLength: Int?
    private var pendingHeaderData: Data?
    private var pendingPayloadLength: Int?

    public init() {}

    public mutating func append(_ chunk: Data) {
        buffer.append(chunk)
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
        pendingHeaderLength = nil
        pendingHeaderData = nil
        pendingPayloadLength = nil
    }

    /// Extracts all complete frames currently buffered.
    public mutating func drainFrames() throws -> [WireFrame] {
        var frames: [WireFrame] = []
        while let frame = try nextFrame() {
            frames.append(frame)
        }
        return frames
    }

    public mutating func nextFrame() throws -> WireFrame? {
        // Step 1: Read 4-byte big-endian header length prefix.
        if pendingHeaderLength == nil {
            guard buffer.count >= WireProtocol.headerLengthFieldBytes else {
                return nil
            }
            let start = buffer.startIndex
            let lengthU32 =
                (UInt32(buffer[start]) << 24) |
                (UInt32(buffer[start + 1]) << 16) |
                (UInt32(buffer[start + 2]) << 8) |
                UInt32(buffer[start + 3])
            let headerLength = Int(lengthU32)
            guard headerLength > 0 else {
                reset()
                throw WireProtocolError.zeroHeaderLength
            }
            guard headerLength <= WireProtocol.maxHeaderBytes else {
                reset()
                throw WireProtocolError.headerTooLarge(headerLength)
            }
            buffer.removeFirst(WireProtocol.headerLengthFieldBytes)
            pendingHeaderLength = headerLength
        }

        // Step 2: Read JSON header bytes and inspect payloadBytes.
        if pendingHeaderData == nil, let headerLength = pendingHeaderLength {
            guard buffer.count >= headerLength else {
                return nil
            }
            let headerData = Data(buffer.prefix(headerLength))
            buffer.removeFirst(headerLength)

            let envelope: (type: MessageType, payloadBytes: Int)
            do {
                envelope = try WireCodec.peekEnvelope(from: headerData)
            } catch {
                reset()
                throw error
            }

            pendingHeaderData = headerData
            pendingPayloadLength = envelope.payloadBytes
        }

        // Step 3: Read optional raw payload.
        if let headerData = pendingHeaderData, let payloadLength = pendingPayloadLength {
            guard buffer.count >= payloadLength else {
                return nil
            }
            let payload: Data
            if payloadLength > 0 {
                payload = Data(buffer.prefix(payloadLength))
                buffer.removeFirst(payloadLength)
            } else {
                payload = Data()
            }

            pendingHeaderLength = nil
            pendingHeaderData = nil
            pendingPayloadLength = nil
            return WireFrame(headerData: headerData, payload: payload)
        }

        return nil
    }
}
