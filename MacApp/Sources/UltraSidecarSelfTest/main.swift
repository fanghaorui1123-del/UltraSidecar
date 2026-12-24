import Foundation
import CoreGraphics
import UltraSidecarCore

var failures = 0

@MainActor
func check(_ condition: Bool, _ message: String) {
    if condition {
        print("[PASS] \(message)")
    } else {
        print("[FAIL] \(message)")
        failures += 1
    }
}

func synthesizeRecording(
    deltaSamples: Int,
    sampleRate: Double = 48_000.0,
    multipathGain: Float = 0.0,
    multipathLag: Int = 85,
    noiseStd: Float = 0.02,
    voiceAmp: Float = 0.3
) -> [Float] {
    let (leftBurst, rightBurst) = AcousticSignalGenerator.generateTDMStereoBurst(gain: 0.55)
    let baseDelay = 9_600
    let totalLen = baseDelay + leftBurst.count + 9_600
    var sig = [Float](repeating: 0, count: totalLen)

    let nL = baseDelay + max(0, deltaSamples)
    let nR = baseDelay + max(0, -deltaSamples)

    for i in 0..<leftBurst.count {
        sig[nL + i] += leftBurst[i]
        sig[nR + i] += rightBurst[i]
        if multipathGain > 0 {
            sig[nL + multipathLag + i] += leftBurst[i] * multipathGain
            sig[nR + multipathLag + i] += rightBurst[i] * multipathGain
        }
    }

    var rng: UInt64 = 0xCAFE_BABE_1234_5678
    func nextRand() -> Float {
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        let u = Double((rng >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF)
        return Float(u * 2.0 - 1.0)
    }

    for i in 0..<totalLen {
        let t = Double(i) / sampleRate
        let voice = voiceAmp * Float(sin(2.0 * .pi * 440.0 * t) + 0.5 * sin(2.0 * .pi * 2200.0 * t))
        sig[i] += voice + nextRand() * noiseStd
    }
    return sig
}

let analyzer = TDOAAnalyzer()

// 1. Clean positions (TDM symmetric 17.8-19.3 kHz)
let cleanCases: [(Int, RelativePosition)] = [
    (-35, .left),
    (-12, .left),
    (0, .center),
    (12, .right),
    (35, .right)
]
for (delta, expected) in cleanCases {
    let sig = synthesizeRecording(deltaSamples: delta)
    let res = analyzer.analyze(signal: sig, sampleRate: 48_000.0)
    let err = abs(res.deltaSamples - Double(delta))
    check(
        res.position == expected && res.validPairs == 3 && err <= 0.5 && res.snrLeft > 100 && res.snrRight > 100,
        "TDM Clean delta=\(delta): got=\(res.position.rawValue) delta=\(res.deltaSamples) err=\(String(format: "%.2f", err)) snrL=\(res.snrLeft) snrR=\(res.snrRight)"
    )
}

// 2. Strong 1.5x multipath reflections
do {
    let sigL = synthesizeRecording(deltaSamples: -22, multipathGain: 1.5, multipathLag: 85)
    let resL = analyzer.analyze(signal: sigL, sampleRate: 48_000.0)
    let errL = abs(resL.deltaSamples - (-22.0))
    check(resL.position == .left && errL <= 1.5, "TDM Strong Multipath Left (-22): got=\(resL.position.rawValue) delta=\(resL.deltaSamples) err=\(String(format: "%.2f", errL))")

    let sigR = synthesizeRecording(deltaSamples: 24, multipathGain: 1.5, multipathLag: 85)
    let resR = analyzer.analyze(signal: sigR, sampleRate: 48_000.0)
    let errR = abs(resR.deltaSamples - 24.0)
    check(resR.position == .right && errR <= 1.5, "TDM Strong Multipath Right (+24): got=\(resR.position.rawValue) delta=\(resR.deltaSamples) err=\(String(format: "%.2f", errR))")
}

// 3. Heavy noise + voice + multipath
do {
    let sig = synthesizeRecording(deltaSamples: -18, multipathGain: 0.6, multipathLag: 85, noiseStd: 0.14, voiceAmp: 0.9)
    let res = analyzer.analyze(signal: sig, sampleRate: 48_000.0)
    let err = abs(res.deltaSamples - (-18.0))
    check(res.position == .left && err <= 1.5, "TDM Heavy Noise + Voice (-18): got=\(res.position.rawValue) delta=\(res.deltaSamples) err=\(String(format: "%.2f", err))")
}

// 4. WireProtocol round-trip
do {
    var hdr = WireProtocol.Header(type: "trigger_emit")
    hdr.delayMs = 120
    hdr.boostVolume = true
    hdr.targetVolume = 0.85
    hdr.gain = 0.55
    let frame = try WireProtocol.encodeFrame(header: hdr, payload: Data([1, 2, 3, 4]))
    let len = frame.prefix(4).withUnsafeBytes { Int(UInt32(bigEndian: $0.load(as: UInt32.self))) }
    let decoded = try WireProtocol.decodeHeader(from: frame.subdata(in: 4..<(4 + len)))
    check(decoded.type == "trigger_emit" && decoded.payloadBytes == 4 && decoded.boostVolume == true && decoded.targetVolume == 0.85, "WireProtocol frame round-trip")
} catch {
    check(false, "WireProtocol threw: \(error)")
}

// 5. SidecarArranger geometry
do {
    let primary = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let sidecar = CGRect(x: 0, y: 0, width: 1194, height: 834)
    let ok = SidecarArranger.targetOrigin(for: .left, primaryBounds: primary, sidecarBounds: sidecar) == CGPoint(x: -1194, y: 148)
        && SidecarArranger.targetOrigin(for: .right, primaryBounds: primary, sidecarBounds: sidecar) == CGPoint(x: 1512, y: 148)
        && SidecarArranger.targetOrigin(for: .top, primaryBounds: primary, sidecarBounds: sidecar) == CGPoint(x: 159, y: -834)
        && SidecarArranger.targetOrigin(for: .bottom, primaryBounds: primary, sidecarBounds: sidecar) == CGPoint(x: 159, y: 982)
        && SidecarArranger.targetOrigin(for: .center, primaryBounds: primary, sidecarBounds: sidecar) == CGPoint(x: 159, y: 982)
        && SidecarArranger.targetOrigin(for: .uncertain, primaryBounds: primary, sidecarBounds: sidecar) == nil
    check(ok, "SidecarArranger targetOrigin geometry (left/right/top/bottom/center/uncertain)")
}

// 5b. Vertical placement fusion (pitch + barometer)
do {
    let centerSig = synthesizeRecording(deltaSamples: 0)
    let resTop = analyzer.analyze(signal: centerSig, sampleRate: 48_000.0, pitchDeg: 8.0)
    let resBottom = analyzer.analyze(signal: centerSig, sampleRate: 48_000.0, pitchDeg: 42.0)
    let resBaroUp = analyzer.analyze(signal: centerSig, sampleRate: 48_000.0, pitchDeg: 28.0, altitudeDeltaM: 0.30)
    let resConflict = analyzer.analyze(signal: centerSig, sampleRate: 48_000.0, pitchDeg: 70.0, altitudeDeltaM: 0.30)
    let leftSig = synthesizeRecording(deltaSamples: -24)
    let resLeftAbove = analyzer.analyze(signal: leftSig, sampleRate: 48_000.0, pitchDeg: 5.0, altitudeDeltaM: 0.25)
    check(
        resTop.position == .top && resTop.verticalPosition == .above &&
        resBottom.position == .bottom && resBottom.verticalPosition == .below &&
        resBaroUp.position == .top && resBaroUp.verticalSource == "barometer" &&
        resConflict.position == .center && resConflict.verticalPosition == .level &&
        resLeftAbove.position == .left && resLeftAbove.verticalPosition == .above,
        "Vertical fusion (top/bottom/barometer override/conflict/left+above)"
    )
}

// 6. Built-in speaker discovery & MacVolumeGuard dry-run
do {
    let emitter = BuiltInAudioEmitter()
    let builtIn = emitter.findBuiltInSpeaker()
    check(builtIn != nil, "Built-in speaker discovery (\(builtIn?.name ?? "nil"))")
    if let dev = builtIn {
        let guardObj = MacVolumeGuard(deviceID: dev.id)
        let ran = guardObj.withBoostedVolume(enabled: false, targetVolume: 0.85) { true }
        check(ran, "MacVolumeGuard no-op pass-through")
    }
}

if failures > 0 {
    print("FAILED: \(failures) check(s) failed.")
    exit(1)
} else {
    print("ALL CHECKS PASSED!")
}
