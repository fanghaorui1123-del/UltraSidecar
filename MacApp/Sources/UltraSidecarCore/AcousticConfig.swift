import Foundation

/// Shared acoustic parameters using Time-Division Multiplexed (TDM) identical-band chirps.
/// Note: On tested MacBook Air + iPad hardware, 17.8-19.3 kHz showed substantially stronger SNR
/// than >19.5 kHz due to microphone high-frequency roll-off (actual SNR varies with distance,
/// orientation, room acoustics, and hardware model).
/// By emitting Left at t=0 and Right at t=+100ms in the exact same 17.8-19.3 kHz band on Mac's
/// single stereo DAC, both channels achieve symmetric SNR with minimal frequency-response bias.
public enum AcousticConfig {
    public static let emitSampleRate: Double = 48_000.0
    public static let chirpF0: Double = 17_800.0
    public static let chirpF1: Double = 19_300.0
    public static let chirpDuration: Double = 0.045       // 45 ms (BT = 67.5 -> >18 dB pulse compression)
    public static let lrOffsetSeconds: Double = 0.075     // 75 ms exact DAC gap between L and R (>30ms decay margin)
    public static let pairPeriodSeconds: Double = 0.165   // 165 ms between pair starts
    public static let pairCount: Int = 3                  // 3 L+R pairs -> ~480 ms active burst (35% faster)
    public static let leadPadSeconds: Double = 0.015
    public static let tailPadSeconds: Double = 0.030
    /// Smooth 28% Tukey cosine taper (~6.3 ms ramps) suppresses audible speaker click/pop splatter below 16 kHz.
    public static let transmitTukeyAlpha: Double = 0.28

    /// Adaptive gentle volume/gain tiers for near-imperceptible automatic measurements; retries escalate to full boost.
    public static let whisperTargetVolume: Float = 0.55
    public static let whisperEmitGain: Float = 0.65
    public static let quietTargetVolume: Float = 0.70
    public static let quietEmitGain: Float = 0.75

    public static let centerThresholdMs: Double = 0.125   // ~6 samples at 48kHz (~4.3 cm path diff)
    public static let maxPairSpreadMs: Double = 0.25      // ~12 samples at 48kHz (~8.6 cm max inter-pair spread)
    public static let maxPhysicalDeltaMs: Double = 1.45   // ~50 cm max speaker spacing + margin
    public static let minSnrThreshold: Double = 6.0

    // Vertical placement heuristics (screen tilt from vertical: 0° = upright, +90° = flat face-up, negative = tilted forward)
    public static let aboveMaxPitchDeg: Double = 18.0     // Upright or forward-tilted -> typical stand above Mac
    public static let belowMinPitchDeg: Double = 25.0     // Clearly leaned back -> typical desk placement below Mac
    public static let barometerThresholdM: Double = 0.18  // Minimum relative elevation change (m) to trust barometer
}

public enum RelativePosition: String, Codable, Sendable {
    case left
    case right
    case top
    case bottom
    case center
    case uncertain
}

/// Estimated elevation relative to the MacBook based on iPad screen pitch and optional barometer delta.
public enum VerticalPosition: String, Codable, Sendable {
    case above
    case below
    case level
    case unknown
}

public struct PairMeasurement: Codable, Sendable {
    public let pairIndex: Int
    public let leftSample: Double
    public let rightSample: Double
    public let deltaSamples: Double
    public let deltaMs: Double
    public let snrLeft: Double
    public let snrRight: Double
    public let valid: Bool
}

public struct MeasurementResult: Codable, Sendable {
    public let position: RelativePosition
    public let confidence: Double
    public let deltaSamples: Double
    public let deltaMs: Double
    public let pathDiffCm: Double
    public let snrLeft: Double
    public let snrRight: Double
    public let validPairs: Int
    public let sampleRate: Double
    public let pairs: [PairMeasurement]
    public let verticalPosition: VerticalPosition?
    public let verticalSource: String?
    public let pitchDeg: Double?
    public let altitudeDeltaM: Double?

    public init(
        position: RelativePosition,
        confidence: Double,
        deltaSamples: Double,
        deltaMs: Double,
        pathDiffCm: Double,
        snrLeft: Double,
        snrRight: Double,
        validPairs: Int,
        sampleRate: Double,
        pairs: [PairMeasurement],
        verticalPosition: VerticalPosition? = nil,
        verticalSource: String? = nil,
        pitchDeg: Double? = nil,
        altitudeDeltaM: Double? = nil
    ) {
        self.position = position
        self.confidence = confidence
        self.deltaSamples = deltaSamples
        self.deltaMs = deltaMs
        self.pathDiffCm = pathDiffCm
        self.snrLeft = snrLeft
        self.snrRight = snrRight
        self.validPairs = validPairs
        self.sampleRate = sampleRate
        self.pairs = pairs
        self.verticalPosition = verticalPosition
        self.verticalSource = verticalSource
        self.pitchDeg = pitchDeg
        self.altitudeDeltaM = altitudeDeltaM
    }
}
