import Foundation
import Accelerate

/// High-precision TDM Differential TDOA analyzer using Accelerate/vDSP.
/// Because Left and Right emit the identical 17.8-19.3 kHz chirp separated by an exact
/// DAC offset (`lrOffsetSeconds`), a single FFT matched filter produces crisp peaks for
/// both channels with symmetric SNR and zero frequency-response bias.
public struct TDOAAnalyzer: Sendable {
    public init() {}

    public func analyze(
        signal: [Float],
        sampleRate: Double,
        yawDeltaDeg: Double? = nil,
        pitchDeg: Double? = nil,
        altitudeDeltaM: Double? = nil
    ) -> MeasurementResult {
        let vertical = Self.resolveVerticalPosition(pitchDeg: pitchDeg, altitudeDeltaM: altitudeDeltaM)
        guard !signal.isEmpty, sampleRate >= 40_000, sampleRate <= 96_000 else {
            return emptyResult(sampleRate: sampleRate, vertical: vertical, pitchDeg: pitchDeg, altitudeDeltaM: altitudeDeltaM)
        }
        var cleanSignal = [Float](repeating: 0, count: signal.count)
        for i in 0..<signal.count {
            let v = signal[i]
            cleanSignal[i] = v.isFinite ? v : 0.0
        }

        let ref = AcousticSignalGenerator.applyHammingWindow(
            AcousticSignalGenerator.generateChirp(sampleRate: sampleRate)
        )
        let env = matchedFilterEnvelope(signal: cleanSignal, reference: ref)
        let noiseFloor = estimateNoiseFloor(env)

        let lrOffset = Int((AcousticConfig.lrOffsetSeconds * sampleRate).rounded())
        let pairPeriod = Int((AcousticConfig.pairPeriodSeconds * sampleRate).rounded())
        let searchHalf = Int((0.015 * sampleRate).rounded()) // +/- 15 ms around expected pulse

        // Find the strongest single peak in the recording as an initial anchor
        var anchorIdx = 0
        var anchorVal: Float = 0
        for i in 0..<env.count {
            if env[i] > anchorVal {
                anchorVal = env[i]
                anchorIdx = i
            }
        }
        guard Double(anchorVal / noiseFloor) >= AcousticConfig.minSnrThreshold else {
            return emptyResult(sampleRate: sampleRate, vertical: vertical, pitchDeg: pitchDeg, altitudeDeltaM: altitudeDeltaM)
        }

        // The anchor peak could be L or R of any of the 3 pairs (6 candidate hypotheses).
        // Score each hypothesis by summing peak SNR across all 6 expected slots (3 L + 3 R).
        var bestP0Left = anchorIdx
        var bestHypothesisScore: Float = -1

        for pairIdx in 0..<AcousticConfig.pairCount {
            for isRight in [false, true] {
                let candidateP0Left = anchorIdx - pairIdx * pairPeriod - (isRight ? lrOffset : 0)
                var score: Float = 0
                for p in 0..<AcousticConfig.pairCount {
                    let lCenter = candidateP0Left + p * pairPeriod
                    let rCenter = lCenter + lrOffset
                    score += localMax(in: env, center: lCenter, halfWidth: searchHalf)
                    score += localMax(in: env, center: rCenter, halfWidth: searchHalf)
                }
                if score > bestHypothesisScore {
                    bestHypothesisScore = score
                    bestP0Left = candidateP0Left
                }
            }
        }

        let maxDeltaSamples = (AcousticConfig.maxPhysicalDeltaMs / 1000.0) * sampleRate
        var pairResults: [PairMeasurement] = []
        var validDeltas: [Double] = []
        var validSnrL: [Double] = []
        var validSnrR: [Double] = []

        for p in 0..<AcousticConfig.pairCount {
            let lCenter = bestP0Left + p * pairPeriod
            let rCenter = lCenter + lrOffset

            let peakL = findFirstArrivalPeak(
                env: env,
                start: lCenter - searchHalf,
                end: lCenter + searchHalf,
                noiseFloor: noiseFloor
            )
            let peakR = findFirstArrivalPeak(
                env: env,
                start: rCenter - searchHalf,
                end: rCenter + searchHalf,
                noiseFloor: noiseFloor
            )

            if let pL = peakL, let pR = peakR {
                let expectedR = pL.idx + Double(lrOffset)
                // If Left is closer: L arrives earlier -> pL < pR - lrOffset -> delta < 0
                let deltaSamples = pL.idx - (pR.idx - Double(lrOffset))
                let deltaMs = (deltaSamples / sampleRate) * 1000.0
                let isValid = abs(deltaSamples) <= maxDeltaSamples && expectedR > 0

                pairResults.append(PairMeasurement(
                    pairIndex: p,
                    leftSample: pL.idx,
                    rightSample: pR.idx,
                    deltaSamples: deltaSamples,
                    deltaMs: deltaMs,
                    snrLeft: pL.snr,
                    snrRight: pR.snr,
                    valid: isValid
                ))
                if isValid {
                    validDeltas.append(deltaSamples)
                    validSnrL.append(pL.snr)
                    validSnrR.append(pR.snr)
                }
            } else {
                pairResults.append(PairMeasurement(
                    pairIndex: p,
                    leftSample: 0,
                    rightSample: 0,
                    deltaSamples: 0,
                    deltaMs: 0,
                    snrLeft: peakL?.snr ?? 0,
                    snrRight: peakR?.snr ?? 0,
                    valid: false
                ))
            }
        }

        guard !validDeltas.isEmpty else {
            return MeasurementResult(
                position: .uncertain,
                confidence: 0,
                deltaSamples: 0,
                deltaMs: 0,
                pathDiffCm: 0,
                snrLeft: 0,
                snrRight: 0,
                validPairs: 0,
                sampleRate: sampleRate,
                pairs: pairResults,
                verticalPosition: vertical.position,
                verticalSource: vertical.source,
                pitchDeg: pitchDeg.map { ($0 * 10).rounded() / 10 },
                altitudeDeltaM: altitudeDeltaM.map { ($0 * 100).rounded() / 100 }
            )
        }

        let maxSpreadSamples = max(1.0, (AcousticConfig.maxPairSpreadMs / 1000.0) * sampleRate)

        // Build indexed valid pairs sorted by deltaSamples so that if 1 of 3 pulses suffered a
        // multipath reflection hop (causing 3-pair max-min > maxSpreadSamples while 2 of 3 pairs
        // agree tightly within maxSpreadSamples), we retain the 2-of-3 consensus instead of
        // falsely discarding a high-SNR 3/3 capture as `.uncertain`.
        var indexedValid: [(delta: Double, snrL: Double, snrR: Double)] = []
        indexedValid.reserveCapacity(validDeltas.count)
        for idx in 0..<validDeltas.count {
            indexedValid.append((validDeltas[idx], validSnrL[idx], validSnrR[idx]))
        }
        indexedValid.sort { $0.delta < $1.delta }

        var consensus = indexedValid
        if indexedValid.count == 3 {
            let fullSpread = indexedValid[2].delta - indexedValid[0].delta
            if fullSpread > maxSpreadSamples {
                let lowSpread = indexedValid[1].delta - indexedValid[0].delta
                let highSpread = indexedValid[2].delta - indexedValid[1].delta
                if lowSpread <= highSpread && lowSpread <= maxSpreadSamples {
                    consensus = [indexedValid[0], indexedValid[1]]
                } else if highSpread < lowSpread && highSpread <= maxSpreadSamples {
                    consensus = [indexedValid[1], indexedValid[2]]
                }
            }
        }

        let medianDelta: Double
        if consensus.count % 2 == 0 {
            medianDelta = 0.5 * (consensus[consensus.count / 2 - 1].delta + consensus[consensus.count / 2].delta)
        } else {
            medianDelta = consensus[consensus.count / 2].delta
        }
        let spread = consensus.last!.delta - consensus.first!.delta
        let deltaMs = (medianDelta / sampleRate) * 1000.0
        let pathDiffCm = (deltaMs / 1000.0) * 34_300.0
        let avgSnrL = consensus.reduce(0.0) { $0 + $1.snrL } / Double(consensus.count)
        let avgSnrR = consensus.reduce(0.0) { $0 + $1.snrR } / Double(consensus.count)

        let effectiveValidCount = consensus.count
        let pairScore = Double(effectiveValidCount) / Double(AcousticConfig.pairCount)
        // Single pair provides zero inter-pair consistency evidence
        let consistencyScore = effectiveValidCount >= 2 ? max(0.0, 1.0 - (spread / maxSpreadSamples)) : 0.0
        let snrScore = min(1.0, min(avgSnrL, avgSnrR) / 25.0)
        var confidence = max(0.0, min(1.0, 0.4 * pairScore + 0.35 * consistencyScore + 0.25 * snrScore))

        let position: RelativePosition
        if effectiveValidCount < 2 || spread > maxSpreadSamples {
            position = .uncertain
            confidence = min(confidence, 0.49)
        } else if deltaMs < -AcousticConfig.centerThresholdMs {
            position = .left
        } else if deltaMs > AcousticConfig.centerThresholdMs {
            position = .right
        } else {
            switch vertical.position {
            case .above:
                position = .top
            case .below:
                position = .bottom
            case .level, .unknown:
                position = .center
            }
        }

        // `yawDeltaDeg` is intentionally retained as an optional telemetry parameter without
        // adjusting confidence until empirically calibrated (yaw rotation != linear translation).
        _ = yawDeltaDeg

        return MeasurementResult(
            position: position,
            confidence: (confidence * 1000).rounded() / 1000,
            deltaSamples: (medianDelta * 100).rounded() / 100,
            deltaMs: (deltaMs * 10000).rounded() / 10000,
            pathDiffCm: (pathDiffCm * 100).rounded() / 100,
            snrLeft: (avgSnrL * 10).rounded() / 10,
            snrRight: (avgSnrR * 10).rounded() / 10,
            validPairs: effectiveValidCount,
            sampleRate: sampleRate,
            pairs: pairResults,
            verticalPosition: vertical.position,
            verticalSource: vertical.source,
            pitchDeg: pitchDeg.map { ($0 * 10).rounded() / 10 },
            altitudeDeltaM: altitudeDeltaM.map { ($0 * 100).rounded() / 100 }
        )
    }

    /// Infers whether the iPad is placed above or below the Mac using screen tilt (`pitchDeg`)
    /// and optional relative barometer delta (`altitudeDeltaM`).
    ///
    /// `pitchDeg` convention (orientation-independent from gravity Z):
    /// - `0°` = vertical
    /// - positive (`+30°..+90°`) = leaned back facing up (typical desk placement below Mac)
    /// - negative (`-15°..0°`) = tilted forward facing down (typical elevated stand above Mac)
    public static func resolveVerticalPosition(
        pitchDeg: Double?,
        altitudeDeltaM: Double?
    ) -> (position: VerticalPosition, source: String?) {
        let validPitch = pitchDeg.flatMap { $0.isFinite && abs($0) <= 95.0 ? $0 : nil }
        let validAlt = altitudeDeltaM.flatMap { $0.isFinite && abs($0) <= 10.0 ? $0 : nil }

        let pitchVote: VerticalPosition? = validPitch.map { p in
            if p <= AcousticConfig.aboveMaxPitchDeg {
                return .above
            } else if p >= AcousticConfig.belowMinPitchDeg {
                return .below
            } else {
                return .level
            }
        }

        let baroVote: VerticalPosition? = validAlt.map { dh in
            if dh >= AcousticConfig.barometerThresholdM {
                return .above
            } else if dh <= -AcousticConfig.barometerThresholdM {
                return .below
            } else {
                return .level
            }
        }

        switch (baroVote, pitchVote) {
        case (.above?, .above?):
            return (.above, "pitch+barometer")
        case (.below?, .below?):
            return (.below, "pitch+barometer")
        case (.above?, _):
            // Trust a strong upward move unless pitch strongly conflicts (> 35° leaned back)
            if let pitch = validPitch, pitch > 35.0 {
                return (.level, "conflict")
            }
            return (.above, "barometer")
        case (.below?, _):
            // Trust a strong downward move unless pitch strongly conflicts (< 5° upright/forward)
            if let pitch = validPitch, pitch < 5.0 {
                return (.level, "conflict")
            }
            return (.below, "barometer")
        case (_, .above?):
            return (.above, "pitch")
        case (_, .below?):
            return (.below, "pitch")
        case (.level?, _), (_, .level?):
            return (.level, validPitch != nil ? (validAlt != nil ? "pitch+barometer" : "pitch") : "barometer")
        default:
            return (.unknown, nil)
        }
    }

    // MARK: - DSP Primitives

    private func emptyResult(
        sampleRate: Double,
        vertical: (position: VerticalPosition, source: String?),
        pitchDeg: Double?,
        altitudeDeltaM: Double?
    ) -> MeasurementResult {
        MeasurementResult(
            position: .uncertain,
            confidence: 0,
            deltaSamples: 0,
            deltaMs: 0,
            pathDiffCm: 0,
            snrLeft: 0,
            snrRight: 0,
            validPairs: 0,
            sampleRate: sampleRate,
            pairs: [],
            verticalPosition: vertical.position,
            verticalSource: vertical.source,
            pitchDeg: pitchDeg.map { ($0 * 10).rounded() / 10 },
            altitudeDeltaM: altitudeDeltaM.map { ($0 * 100).rounded() / 100 }
        )
    }

    private func nextPowerOfTwo(_ n: Int) -> Int {
        var p = 1
        while p < n { p <<= 1 }
        return p
    }

    private func matchedFilterEnvelope(signal: [Float], reference: [Float]) -> [Float] {
        let n = nextPowerOfTwo(signal.count + reference.count)
        let log2n = vDSP_Length(round(log2(Double(n))))
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return []
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var sigReal = [Float](repeating: 0, count: n)
        var sigImag = [Float](repeating: 0, count: n)
        for i in 0..<signal.count { sigReal[i] = signal[i] }

        var refReal = [Float](repeating: 0, count: n)
        var refImag = [Float](repeating: 0, count: n)
        for i in 0..<reference.count { refReal[i] = reference[i] }

        var outReal = [Float](repeating: 0, count: n)
        var outImag = [Float](repeating: 0, count: n)

        sigReal.withUnsafeMutableBufferPointer { srPtr in
            sigImag.withUnsafeMutableBufferPointer { siPtr in
                var sigSplit = DSPSplitComplex(realp: srPtr.baseAddress!, imagp: siPtr.baseAddress!)
                vDSP_fft_zip(fftSetup, &sigSplit, 1, log2n, FFTDirection(kFFTDirection_Forward))

                refReal.withUnsafeMutableBufferPointer { rrPtr in
                    refImag.withUnsafeMutableBufferPointer { riPtr in
                        var refSplit = DSPSplitComplex(realp: rrPtr.baseAddress!, imagp: riPtr.baseAddress!)
                        vDSP_fft_zip(fftSetup, &refSplit, 1, log2n, FFTDirection(kFFTDirection_Forward))

                        let half = n / 2
                        for k in 0...half {
                            let scale: Float = (k == 0 || k == half) ? 1.0 : 2.0
                            let sr = srPtr[k], si = siPtr[k]
                            let rr = rrPtr[k], ri = riPtr[k]
                            outReal[k] = (sr * rr + si * ri) * scale
                            outImag[k] = (si * rr - sr * ri) * scale
                        }
                    }
                }
            }
        }

        var envelope = [Float](repeating: 0, count: signal.count)
        var invN = 1.0 / Float(n)
        outReal.withUnsafeMutableBufferPointer { orPtr in
            outImag.withUnsafeMutableBufferPointer { oiPtr in
                var outSplit = DSPSplitComplex(realp: orPtr.baseAddress!, imagp: oiPtr.baseAddress!)
                vDSP_fft_zip(fftSetup, &outSplit, 1, log2n, FFTDirection(kFFTDirection_Inverse))

                let count = vDSP_Length(signal.count)
                envelope.withUnsafeMutableBufferPointer { envPtr in
                    vDSP_vdist(orPtr.baseAddress!, 1, oiPtr.baseAddress!, 1, envPtr.baseAddress!, 1, count)
                    vDSP_vsmul(envPtr.baseAddress!, 1, &invN, envPtr.baseAddress!, 1, count)
                }
            }
        }
        return envelope
    }

    private func estimateNoiseFloor(_ env: [Float]) -> Float {
        guard !env.isEmpty else { return 1e-9 }
        let step = max(1, env.count / 2000)
        var samples: [Float] = []
        samples.reserveCapacity(env.count / step + 1)
        var i = 0
        while i < env.count {
            samples.append(env[i])
            i += step
        }
        samples.sort()
        return max(samples[samples.count / 2], 1e-9)
    }

    private func localMax(in env: [Float], center: Int, halfWidth: Int) -> Float {
        let lo = max(0, center - halfWidth)
        let hi = min(env.count, center + halfWidth)
        guard lo < hi else { return 0 }
        var m: Float = 0
        for i in lo..<hi {
            if env[i] > m { m = env[i] }
        }
        return m
    }

    private func parabolicRefine(_ env: [Float], idx: Int) -> Double {
        if idx <= 0 || idx >= env.count - 1 { return Double(idx) }
        let y0 = Double(env[idx - 1])
        let y1 = Double(env[idx])
        let y2 = Double(env[idx + 1])
        let denom = y0 - 2.0 * y1 + y2
        if abs(denom) < 1e-12 { return Double(idx) }
        let delta = 0.5 * (y0 - y2) / denom
        return Double(idx) + max(-0.5, min(0.5, delta))
    }

    private func findFirstArrivalPeak(
        env: [Float],
        start: Int,
        end: Int,
        noiseFloor: Float
    ) -> (idx: Double, peakVal: Float, snr: Double)? {
        let s = max(1, start)
        let e = min(env.count - 1, end)
        guard s < e else { return nil }

        var globalMax: Float = 0
        var globalMaxIdx = s
        for i in s..<e {
            if env[i] > globalMax {
                globalMax = env[i]
                globalMaxIdx = i
            }
        }

        let snr = Double(globalMax / noiseFloor)
        guard snr >= AcousticConfig.minSnrThreshold else { return nil }

        let threshold = max(noiseFloor * Float(AcousticConfig.minSnrThreshold), globalMax * 0.30)
        let radius = 6
        let scanStart = max(s + radius, 1)
        let scanEnd = min(e - radius, env.count - 1)

        if scanStart < scanEnd {
            for i in scanStart..<scanEnd {
                let val = env[i]
                if val < threshold { continue }
                var isLocalMax = true
                for j in (i - radius)...(i + radius) {
                    if env[j] > val {
                        isLocalMax = false
                        break
                    }
                }
                if isLocalMax {
                    return (parabolicRefine(env, idx: i), val, Double(val / noiseFloor))
                }
            }
        }
        return (parabolicRefine(env, idx: globalMaxIdx), globalMax, snr)
    }
}
