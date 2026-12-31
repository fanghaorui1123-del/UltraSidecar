import Foundation

/// Shared Bonjour + TCP framing protocol between UltraSidecarMac and UltraSidecarCompanion (iPad).
/// Wire format: [UInt32 big-endian headerLen][UTF-8 JSON header][optional raw payload of header.payloadBytes]
public enum WireProtocol {
    public static let bonjourServiceType = "_ultrasidecar._tcp"
    public static let bonjourDomain = "local."
    public static let maxHeaderBytes: Int = 64 * 1024
    public static let maxPayloadBytes: Int = 4 * 1024 * 1024

    public struct Header: Codable, Sendable {
        public let type: String
        public var payloadBytes: Int
        public var measurementID: String?

        // trigger_emit fields (iPad -> Mac)
        public var delayMs: Int?
        public var boostVolume: Bool?
        public var targetVolume: Float?
        public var gain: Float?
        public var preferQuietEmit: Bool?

        // remote_trigger / client_status fields (bidirectional Sidecar session awareness)
        public var triggerReason: String?
        public var sidecarActive: Bool?
        public var appState: String?
        public var wantsSidecarCheck: Bool?

        // emit_ack fields (Mac -> iPad)
        public var ok: Bool?
        public var device: String?
        public var error: String?

        // analyze_pcm fields (iPad -> Mac)
        public var sampleRate: Double?
        public var yawDeltaDeg: Double?
        public var pitchDeg: Double?
        public var altitudeDeltaM: Double?

        // measure_result fields (Mac -> iPad)
        public var position: String?
        public var confidence: Double?
        public var deltaMs: Double?
        public var deltaSamples: Double?
        public var pathDiffCm: Double?
        public var snrLeft: Double?
        public var snrRight: Double?
        public var validPairs: Int?
        public var sidecarMoved: Bool?
        public var verticalPosition: String?
        public var verticalSource: String?

        public init(type: String, payloadBytes: Int = 0) {
            self.type = type
            self.payloadBytes = payloadBytes
        }
    }

    public static func encodeFrame(header: Header, payload: Data = Data()) throws -> Data {
        var hdr = header
        hdr.payloadBytes = payload.count
        let jsonData = try JSONEncoder().encode(hdr)
        var frame = Data(capacity: 4 + jsonData.count + payload.count)
        var lenBE = UInt32(jsonData.count).bigEndian
        withUnsafeBytes(of: &lenBE) { frame.append(contentsOf: $0) }
        frame.append(jsonData)
        frame.append(payload)
        return frame
    }

    public static func decodeHeader(from data: Data) throws -> Header {
        try JSONDecoder().decode(Header.self, from: data)
    }
}
