import Foundation

/// Shared acoustic parameters using Time-Division Multiplexed (TDM) identical-band chirps.
/// Real-world iPad testing showed 17.8-19.3 kHz achieves >600 SNR while >19.5 kHz rolls off steeply.
/// By emitting Left at t=0 and Right at t=+100ms in the exact same 17.8-19.3 kHz band on Mac's
/// single stereo DAC, both channels achieve equally high SNR with zero frequency-response asymmetry.
public enum AcousticConfig {
    public static let emitSampleRate: Double = 48_000.0
    public static let chirpF0: Double = 17_800.0
    public static let chirpF1: Double = 19_300.0
    public static let chirpDuration: Double = 0.065       // 65 ms
    public static let lrOffsetSeconds: Double = 0.100     // 100 ms exact DAC gap between L and R
    public static let pairPeriodSeconds: Double = 0.240   // 240 ms between pair starts
    public static let pairCount: Int = 3                  // 3 L+R pairs -> ~645 ms active burst
    public static let leadPadSeconds: Double = 0.020
    public static let tailPadSeconds: Double = 0.040
    public static let transmitTukeyAlpha: Double = 0.15

    public static let centerThresholdMs: Double = 0.125   // ~6 samples at 48kHz (~4.3 cm path diff)
    public static let maxPhysicalDeltaMs: Double = 1.45   // ~50 cm max speaker spacing + margin
    public static let minSnrThreshold: Double = 6.0
}

public enum RelativePosition: String, Codable, Sendable {
    case left
    case right
    case center
    case uncertain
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
}
