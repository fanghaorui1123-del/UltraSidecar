import Foundation
import Accelerate
import AVFoundation
import CoreAudio
import AudioToolbox

// MARK: - Signal Configuration

struct ChirpConfig {
    static let emitSampleRate: Double = 48_000.0
    static let chirpDuration: Double = 0.080       // 80 ms
    static let pulsePeriod: Double = 0.200         // 200 ms between pulse starts (80ms chirp + 120ms gap)
    static let pulseCount: Int = 3                 // 3 pulses -> total 480 ms active
    static let leftF0: Double = 17_800.0
    static let leftF1: Double = 19_300.0
    static let rightF0: Double = 19_500.0
    static let rightF1: Double = 21_000.0
    static let tukeyAlpha: Double = 0.10
    static let centerThresholdMs: Double = 0.125   // ~6 samples at 48kHz (~4.3 cm path diff)
    static let maxPhysicalDeltaMs: Double = 1.40   // ~48 cm max speaker baseline + margin
    static let minSnrThreshold: Double = 5.5
}

// MARK: - Chirp Generation

func generateChirp(f0: Double, f1: Double, duration: Double, sampleRate: Double) -> [Float] {
    let n = Int((duration * sampleRate).rounded())
    var out = [Float](repeating: 0, count: n)
    let k = (f1 - f0) / duration
    let alpha = ChirpConfig.tukeyAlpha
    let edge = alpha * Double(n - 1) / 2.0

    for i in 0..<n {
        let t = Double(i) / sampleRate
        let phase = 2.0 * Double.pi * (f0 * t + 0.5 * k * t * t)
        var w = 1.0
        if edge > 0 {
            if Double(i) < edge {
                w = 0.5 * (1.0 - cos(Double.pi * Double(i) / edge))
            } else if Double(i) > Double(n - 1) - edge {
                let d = Double(n - 1 - i)
                w = 0.5 * (1.0 - cos(Double.pi * d / edge))
            }
        }
        out[i] = Float(sin(phase) * w)
    }
    return out
}

func generateStereoBurst(gain: Float) -> (left: [Float], right: [Float]) {
    let sr = ChirpConfig.emitSampleRate
    let leftChirp = generateChirp(f0: ChirpConfig.leftF0, f1: ChirpConfig.leftF1, duration: ChirpConfig.chirpDuration, sampleRate: sr)
    let rightChirp = generateChirp(f0: ChirpConfig.rightF0, f1: ChirpConfig.rightF1, duration: ChirpConfig.chirpDuration, sampleRate: sr)
    let periodSamples = Int((ChirpConfig.pulsePeriod * sr).rounded())
    let leadPad = Int((0.020 * sr).rounded())
    let tailPad = Int((0.040 * sr).rounded())
    let totalSamples = leadPad + (ChirpConfig.pulseCount - 1) * periodSamples + leftChirp.count + tailPad

    var leftBuf = [Float](repeating: 0, count: totalSamples)
    var rightBuf = [Float](repeating: 0, count: totalSamples)

    for p in 0..<ChirpConfig.pulseCount {
        let offset = leadPad + p * periodSamples
        for i in 0..<leftChirp.count {
            leftBuf[offset + i] = leftChirp[i] * gain
            rightBuf[offset + i] = rightChirp[i] * gain
        }
    }
    return (leftBuf, rightBuf)
}

// MARK: - CoreAudio Built-in Speaker Lookup & Emission

struct OutputDeviceInfo {
    let id: AudioDeviceID
    let name: String
    let isBuiltIn: Bool
}

func getDeviceName(_ deviceID: AudioDeviceID) -> String {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertyName,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var name: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &name)
    if status == noErr, let cfStr = name?.takeUnretainedValue() {
        return cfStr as String
    }
    return "Unknown"
}

func hasOutputStreams(_ deviceID: AudioDeviceID) -> Bool {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyStreamConfiguration,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
        return false
    }
    let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { rawPtr.deallocate() }
    let bufferListPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, bufferListPtr) == noErr else {
        return false
    }
    let buffers = UnsafeMutableAudioBufferListPointer(bufferListPtr)
    var totalChannels: UInt32 = 0
    for buf in buffers {
        totalChannels += buf.mNumberChannels
    }
    return totalChannels >= 2
}

func getTransportType(_ deviceID: AudioDeviceID) -> UInt32 {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyTransportType,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var transport: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
        return 0
    }
    return transport
}

func findBuiltInSpeakerDevice() -> OutputDeviceInfo? {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
        return nil
    }
    let count = Int(size) / MemoryLayout<AudioDeviceID>.size
    var devices = [AudioDeviceID](repeating: 0, count: count)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else {
        return nil
    }

    for dev in devices {
        if hasOutputStreams(dev) && getTransportType(dev) == kAudioDeviceTransportTypeBuiltIn {
            return OutputDeviceInfo(id: dev, name: getDeviceName(dev), isBuiltIn: true)
        }
    }
    return nil
}

func findDefaultOutputDevice() -> OutputDeviceInfo? {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var deviceID: AudioDeviceID = 0
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr else {
        return nil
    }
    return OutputDeviceInfo(id: deviceID, name: getDeviceName(deviceID), isBuiltIn: getTransportType(deviceID) == kAudioDeviceTransportTypeBuiltIn)
}

func emitBurst(gain: Float, preferBuiltIn: Bool) throws -> OutputDeviceInfo {
    let device: OutputDeviceInfo
    if preferBuiltIn, let builtIn = findBuiltInSpeakerDevice() {
        device = builtIn
    } else if let def = findDefaultOutputDevice() {
        device = def
    } else {
        throw NSError(domain: "AcousticTool", code: 1, userInfo: [NSLocalizedDescriptionKey: "No stereo audio output device found"])
    }

    let (left, right) = generateStereoBurst(gain: gain)
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    engine.attach(player)

    let outputNode = engine.outputNode
    if let au = outputNode.audioUnit {
        var devID = device.id
        let err = AudioUnitSetProperty(
            au,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &devID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if err != noErr {
            fputs("Warning: failed to bind AudioDeviceID \(devID) (status=\(err)), using default output\n", stderr)
        }
    }

    guard let format = AVAudioFormat(standardFormatWithSampleRate: ChirpConfig.emitSampleRate, channels: 2) else {
        throw NSError(domain: "AcousticTool", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create audio format"])
    }
    engine.connect(player, to: engine.mainMixerNode, format: format)

    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(left.count)) else {
        throw NSError(domain: "AcousticTool", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate PCM buffer"])
    }
    buffer.frameLength = AVAudioFrameCount(left.count)
    if let ch = buffer.floatChannelData {
        left.withUnsafeBufferPointer { ch[0].update(from: $0.baseAddress!, count: left.count) }
        right.withUnsafeBufferPointer { ch[1].update(from: $0.baseAddress!, count: right.count) }
    }

    try engine.start()
    let sem = DispatchSemaphore(value: 0)
    player.scheduleBuffer(buffer, at: nil, options: []) {
        sem.signal()
    }
    player.play()
    _ = sem.wait(timeout: .now() + 3.0)
    usleep(30_000) // small drain margin
    player.stop()
    engine.stop()
    return device
}

// MARK: - FFT Analytic Matched Filter (vDSP)

func nextPowerOfTwo(_ n: Int) -> Int {
    var p = 1
    while p < n { p <<= 1 }
    return p
}

/// Computes the Hilbert envelope of cross-correlation between `signal` and `reference`
/// using radix-2 complex FFT via Accelerate/vDSP.
func matchedFilterEnvelope(signal: [Float], reference: [Float]) -> [Float] {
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

                    // Y = S * conj(H), then apply analytic signal mask (zero negative frequencies)
                    // Cross-correlation: (sr + j*si) * (rr - j*ri) = (sr*rr + si*ri) + j*(si*rr - sr*ri)
                    let half = n / 2
                    for k in 0...half {
                        let scale: Float = (k == 0 || k == half) ? 1.0 : 2.0
                        let sr = srPtr[k], si = siPtr[k]
                        let rr = rrPtr[k], ri = riPtr[k]
                        outReal[k] = (sr * rr + si * ri) * scale
                        outImag[k] = (si * rr - sr * ri) * scale
                    }
                    // k > half stays 0 for analytic signal
                }
            }
        }
    }

    var envelope = [Float](repeating: 0, count: signal.count)
    let invN = 1.0 / Float(n)
    outReal.withUnsafeMutableBufferPointer { orPtr in
        outImag.withUnsafeMutableBufferPointer { oiPtr in
            var outSplit = DSPSplitComplex(realp: orPtr.baseAddress!, imagp: oiPtr.baseAddress!)
            vDSP_fft_zip(fftSetup, &outSplit, 1, log2n, FFTDirection(kFFTDirection_Inverse))

            for i in 0..<signal.count {
                let re = orPtr[i] * invN
                let im = oiPtr[i] * invN
                envelope[i] = hypotf(re, im)
            }
        }
    }
    return envelope
}

// MARK: - First-Arrival Peak Detection & Multi-Pulse Fusion

struct PulseResult: Codable {
    let pulseIndex: Int
    let leftSample: Double
    let rightSample: Double
    let deltaSamples: Double
    let deltaMs: Double
    let snrLeft: Double
    let snrRight: Double
    let valid: Bool
}

struct AnalysisResult: Codable {
    let position: String          // "left", "right", "center", "uncertain"
    let confidence: Double
    let deltaSamples: Double
    let deltaMs: Double
    let pathDiffCm: Double
    let snrLeft: Double
    let snrRight: Double
    let validPulses: Int
    let sampleRate: Double
    let pulses: [PulseResult]
    let plotWindowStart: Int
    let plotLeftEnvelope: [Double]
    let plotRightEnvelope: [Double]
}

func estimateNoiseFloor(_ env: [Float]) -> Float {
    guard !env.isEmpty else { return 1e-9 }
    let step = max(1, env.count / 2000)
    var samples = [Float]()
    samples.reserveCapacity(env.count / step + 1)
    var i = 0
    while i < env.count {
        samples.append(env[i])
        i += step
    }
    samples.sort()
    return max(samples[samples.count / 2], 1e-9)
}

func parabolicRefine(_ env: [Float], idx: Int) -> Double {
    if idx <= 0 || idx >= env.count - 1 { return Double(idx) }
    let y0 = Double(env[idx - 1])
    let y1 = Double(env[idx])
    let y2 = Double(env[idx + 1])
    let denom = y0 - 2.0 * y1 + y2
    if abs(denom) < 1e-12 { return Double(idx) }
    let delta = 0.5 * (y0 - y2) / denom
    return Double(idx) + max(-0.5, min(0.5, delta))
}

/// Finds the first-arrival peak inside `[start, end)` to resist stronger late multipath reflections.
func findFirstArrivalPeak(env: [Float], start: Int, end: Int, noiseFloor: Float) -> (idx: Double, peakVal: Float, snr: Double)? {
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
    guard snr >= ChirpConfig.minSnrThreshold else { return nil }

    let threshold = max(noiseFloor * Float(ChirpConfig.minSnrThreshold), globalMax * 0.30)

    // Find first true local maximum (within +/- 6 samples) >= threshold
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

func applyHammingWindow(_ x: [Float]) -> [Float] {
    let n = x.count
    guard n > 1 else { return x }
    var out = [Float](repeating: 0, count: n)
    let denom = Double(n - 1)
    for i in 0..<n {
        let w = 0.54 - 0.46 * cos(2.0 * Double.pi * Double(i) / denom)
        out[i] = x[i] * Float(w)
    }
    return out
}

func analyzeRecording(signal: [Float], sampleRate: Double) -> AnalysisResult {
    let leftRef = applyHammingWindow(generateChirp(f0: ChirpConfig.leftF0, f1: ChirpConfig.leftF1, duration: ChirpConfig.chirpDuration, sampleRate: sampleRate))
    let rightRef = applyHammingWindow(generateChirp(f0: ChirpConfig.rightF0, f1: ChirpConfig.rightF1, duration: ChirpConfig.chirpDuration, sampleRate: sampleRate))

    let envL = matchedFilterEnvelope(signal: signal, reference: leftRef)
    let envR = matchedFilterEnvelope(signal: signal, reference: rightRef)

    let noiseL = estimateNoiseFloor(envL)
    let noiseR = estimateNoiseFloor(envR)

    // Find global anchor using combined normalized energy
    var bestAnchor = 0
    var bestScore: Float = 0
    for i in 0..<signal.count {
        let score = (envL[i] / noiseL) + (envR[i] / noiseR)
        if score > bestScore {
            bestScore = score
            bestAnchor = i
        }
    }

    // Determine which of the 3 pulses `bestAnchor` corresponds to by scoring alignments
    let period = Int((ChirpConfig.pulsePeriod * sampleRate).rounded())
    let searchHalf = Int((0.015 * sampleRate).rounded()) // +/- 15 ms around expected pulse

    var bestFirstPulseCenter = bestAnchor
    var bestAlignmentScore: Float = -1
    for anchorPos in 0..<ChirpConfig.pulseCount {
        let p0 = bestAnchor - anchorPos * period
        var totalScore: Float = 0
        for p in 0..<ChirpConfig.pulseCount {
            let c = p0 + p * period
            if c >= 0 && c < signal.count {
                let lo = max(0, c - searchHalf)
                let hi = min(signal.count, c + searchHalf)
                var localMax: Float = 0
                for idx in lo..<hi {
                    let s = (envL[idx] / noiseL) + (envR[idx] / noiseR)
                    if s > localMax { localMax = s }
                }
                totalScore += localMax
            }
        }
        if totalScore > bestAlignmentScore {
            bestAlignmentScore = totalScore
            bestFirstPulseCenter = p0
        }
    }

    let maxDeltaSamples = (ChirpConfig.maxPhysicalDeltaMs / 1000.0) * sampleRate
    var pulseResults = [PulseResult]()
    var validDeltas = [Double]()
    var validSnrL = [Double]()
    var validSnrR = [Double]()
    var plotCenter = bestAnchor

    for p in 0..<ChirpConfig.pulseCount {
        let center = bestFirstPulseCenter + p * period
        let lo = max(1, center - searchHalf)
        let hi = min(signal.count - 1, center + searchHalf)
        guard lo < hi else {
            pulseResults.append(PulseResult(pulseIndex: p, leftSample: 0, rightSample: 0, deltaSamples: 0, deltaMs: 0, snrLeft: 0, snrRight: 0, valid: false))
            continue
        }

        let peakL = findFirstArrivalPeak(env: envL, start: lo, end: hi, noiseFloor: noiseL)
        let peakR = findFirstArrivalPeak(env: envR, start: lo, end: hi, noiseFloor: noiseR)

        if let pL = peakL, let pR = peakR {
            let dSamples = pL.idx - pR.idx
            let dMs = (dSamples / sampleRate) * 1000.0
            let isValid = abs(dSamples) <= maxDeltaSamples
            pulseResults.append(PulseResult(
                pulseIndex: p,
                leftSample: pL.idx,
                rightSample: pR.idx,
                deltaSamples: dSamples,
                deltaMs: dMs,
                snrLeft: pL.snr,
                snrRight: pR.snr,
                valid: isValid
            ))
            if isValid {
                validDeltas.append(dSamples)
                validSnrL.append(pL.snr)
                validSnrR.append(pR.snr)
                if p == 1 || validDeltas.count == 1 {
                    plotCenter = Int(((pL.idx + pR.idx) / 2.0).rounded())
                }
            }
        } else {
            pulseResults.append(PulseResult(pulseIndex: p, leftSample: 0, rightSample: 0, deltaSamples: 0, deltaMs: 0, snrLeft: peakL?.snr ?? 0, snrRight: peakR?.snr ?? 0, valid: false))
        }
    }

    // Build small visualization slice (+/- 120 samples around representative pulse)
    let plotHalf = Int((0.0025 * sampleRate).rounded()) // +/- 2.5 ms
    let plotStart = max(0, plotCenter - plotHalf)
    let plotEnd = min(signal.count, plotCenter + plotHalf)
    var plotL = [Double]()
    var plotR = [Double]()
    if plotStart < plotEnd {
        let maxL = max(envL[plotStart..<plotEnd].max() ?? 1e-9, 1e-9)
        let maxR = max(envR[plotStart..<plotEnd].max() ?? 1e-9, 1e-9)
        for i in plotStart..<plotEnd {
            plotL.append(Double(envL[i] / maxL))
            plotR.append(Double(envR[i] / maxR))
        }
    }

    guard !validDeltas.isEmpty else {
        return AnalysisResult(
            position: "uncertain",
            confidence: 0.0,
            deltaSamples: 0,
            deltaMs: 0,
            pathDiffCm: 0,
            snrLeft: 0,
            snrRight: 0,
            validPulses: 0,
            sampleRate: sampleRate,
            pulses: pulseResults,
            plotWindowStart: plotStart,
            plotLeftEnvelope: plotL,
            plotRightEnvelope: plotR
        )
    }

    let sortedDeltas = validDeltas.sorted()
    let medianDelta = sortedDeltas[sortedDeltas.count / 2]
    let spread = sortedDeltas.last! - sortedDeltas.first!
    let deltaMs = (medianDelta / sampleRate) * 1000.0
    let pathDiffCm = (deltaMs / 1000.0) * 34_300.0
    let avgSnrL = validSnrL.reduce(0, +) / Double(validSnrL.count)
    let avgSnrR = validSnrR.reduce(0, +) / Double(validSnrR.count)

    // Confidence combines valid pulse ratio, SNR, and inter-pulse consistency
    let pulseScore = Double(validDeltas.count) / Double(ChirpConfig.pulseCount)
    let consistencyScore = max(0.0, 1.0 - (spread / 12.0))
    let snrScore = min(1.0, min(avgSnrL, avgSnrR) / 20.0)
    let confidence = max(0.0, min(1.0, 0.4 * pulseScore + 0.35 * consistencyScore + 0.25 * snrScore))

    let position: String
    if validDeltas.count < 2 && min(avgSnrL, avgSnrR) < 10.0 {
        position = "uncertain"
    } else if spread > 12.0 && validDeltas.count == 2 {
        position = "uncertain"
    } else if deltaMs < -ChirpConfig.centerThresholdMs {
        position = "left"
    } else if deltaMs > ChirpConfig.centerThresholdMs {
        position = "right"
    } else {
        position = "center"
    }

    return AnalysisResult(
        position: position,
        confidence: (confidence * 1000).rounded() / 1000,
        deltaSamples: (medianDelta * 100).rounded() / 100,
        deltaMs: (deltaMs * 10000).rounded() / 10000,
        pathDiffCm: (pathDiffCm * 100).rounded() / 100,
        snrLeft: (avgSnrL * 10).rounded() / 10,
        snrRight: (avgSnrR * 10).rounded() / 10,
        validPulses: validDeltas.count,
        sampleRate: sampleRate,
        pulses: pulseResults,
        plotWindowStart: plotStart,
        plotLeftEnvelope: plotL,
        plotRightEnvelope: plotR
    )
}

// MARK: - Synthetic Self-Test

func runSelfTest() -> Bool {
    let sr = 48_000.0
    let (leftBurst, rightBurst) = generateStereoBurst(gain: 0.5)
    let baseDelay = 9_600 // 200ms lead-in
    let totalLen = baseDelay + leftBurst.count + 9_600

    struct TestCase {
        let name: String
        let deltaSamples: Int // nL - nR
        let expected: String
        let multipathGain: Float
        let multipathLag: Int
        let noiseStd: Float
        let lowFreqInterference: Float
    }

    let cases: [TestCase] = [
        TestCase(name: "Far Left (-35)", deltaSamples: -35, expected: "left", multipathGain: 0.0, multipathLag: 0, noiseStd: 0.02, lowFreqInterference: 0.3),
        TestCase(name: "Near Left (-12)", deltaSamples: -12, expected: "left", multipathGain: 0.0, multipathLag: 0, noiseStd: 0.03, lowFreqInterference: 0.5),
        TestCase(name: "Center (0)", deltaSamples: 0, expected: "center", multipathGain: 0.0, multipathLag: 0, noiseStd: 0.02, lowFreqInterference: 0.4),
        TestCase(name: "Near Right (+12)", deltaSamples: 12, expected: "right", multipathGain: 0.0, multipathLag: 0, noiseStd: 0.03, lowFreqInterference: 0.5),
        TestCase(name: "Far Right (+35)", deltaSamples: 35, expected: "right", multipathGain: 0.0, multipathLag: 0, noiseStd: 0.02, lowFreqInterference: 0.3),
        TestCase(name: "Strong Multipath Left (-22, 1.5x bounce)", deltaSamples: -22, expected: "left", multipathGain: 1.5, multipathLag: 75, noiseStd: 0.02, lowFreqInterference: 0.2),
        TestCase(name: "Strong Multipath Right (+24, 1.5x bounce)", deltaSamples: 24, expected: "right", multipathGain: 1.5, multipathLag: 85, noiseStd: 0.02, lowFreqInterference: 0.2),
        TestCase(name: "Heavy Noise + Voice (-18)", deltaSamples: -18, expected: "left", multipathGain: 0.6, multipathLag: 70, noiseStd: 0.12, lowFreqInterference: 0.8),
    ]

    var rngState: UInt64 = 0x1234_5678_9ABC_DEF0
    func nextRand() -> Float {
        rngState = rngState &* 6364136223846793005 &+ 1442695040888963407
        let u = Double((rngState >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF)
        return Float(u * 2.0 - 1.0)
    }

    var allPassed = true
    for tc in cases {
        var sig = [Float](repeating: 0, count: totalLen)
        let nL = baseDelay + max(0, tc.deltaSamples)
        let nR = baseDelay + max(0, -tc.deltaSamples)

        for i in 0..<leftBurst.count {
            sig[nL + i] += leftBurst[i]
            sig[nR + i] += rightBurst[i]
            if tc.multipathGain > 0 {
                sig[nL + tc.multipathLag + i] += leftBurst[i] * tc.multipathGain
                sig[nR + tc.multipathLag + i] += rightBurst[i] * tc.multipathGain
            }
        }
        for i in 0..<totalLen {
            let t = Double(i) / sr
            let voice = tc.lowFreqInterference * Float(sin(2.0 * .pi * 440.0 * t) + 0.5 * sin(2.0 * .pi * 1800.0 * t))
            sig[i] += voice + nextRand() * tc.noiseStd
        }

        let res = analyzeRecording(signal: sig, sampleRate: sr)
        let err = abs(res.deltaSamples - Double(tc.deltaSamples))
        let tol = tc.multipathGain > 1.0 ? 2.5 : 1.5
        let ok = (res.position == tc.expected) && (err <= tol)
        if !ok { allPassed = false }
        let status = ok ? "PASS" : "FAIL"
        print("[\(status)] \(tc.name): got=\(res.position) delta=\(res.deltaSamples) (expected=\(tc.deltaSamples), err=\(String(format: "%.2f", err))) snrL=\(res.snrLeft) snrR=\(res.snrRight) conf=\(res.confidence)")
        if !ok {
            for p in res.pulses {
                print("   pulse \(p.pulseIndex): L=\(String(format: "%.1f", p.leftSample)) R=\(String(format: "%.1f", p.rightSample)) d=\(String(format: "%.2f", p.deltaSamples)) snrL=\(String(format: "%.1f", p.snrLeft)) snrR=\(String(format: "%.1f", p.snrRight)) valid=\(p.valid)")
            }
        }
    }
    return allPassed
}

// MARK: - CLI Entrypoint

func printJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    if let data = try? encoder.encode(value), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: acoustic_tool <emit|analyze|device-info|self-test> [options]\n", stderr)
    exit(1)
}

switch args[1] {
case "device-info":
    struct Info: Codable {
        let builtInName: String?
        let defaultName: String?
    }
    printJSON(Info(builtInName: findBuiltInSpeakerDevice()?.name, defaultName: findDefaultOutputDevice()?.name))

case "emit":
    var gain: Float = 0.35
    var preferBuiltIn = true
    var i = 2
    while i < args.count {
        if args[i] == "--gain", i + 1 < args.count, let g = Float(args[i + 1]) {
            gain = max(0.01, min(1.0, g))
            i += 2
        } else if args[i] == "--default-device" {
            preferBuiltIn = false
            i += 1
        } else {
            i += 1
        }
    }
    do {
        let dev = try emitBurst(gain: gain, preferBuiltIn: preferBuiltIn)
        struct EmitRes: Codable { let ok: Bool; let device: String; let isBuiltIn: Bool; let gain: Float }
        printJSON(EmitRes(ok: true, device: dev.name, isBuiltIn: dev.isBuiltIn, gain: gain))
    } catch {
        fputs("Emit error: \(error.localizedDescription)\n", stderr)
        exit(2)
    }

case "analyze":
    guard args.count >= 3 else {
        fputs("Usage: acoustic_tool analyze <f32_pcm_path> [--sample-rate 48000]\n", stderr)
        exit(1)
    }
    let path = args[2]
    var sr = 48_000.0
    var i = 3
    while i < args.count {
        if args[i] == "--sample-rate", i + 1 < args.count, let val = Double(args[i + 1]) {
            sr = val
            i += 2
        } else {
            i += 1
        }
    }
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let count = data.count / MemoryLayout<Float>.size
        var samples = [Float](repeating: 0, count: count)
        _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0, count: count * MemoryLayout<Float>.size) }
        let result = analyzeRecording(signal: samples, sampleRate: sr)
        printJSON(result)
    } catch {
        fputs("Analyze error: \(error.localizedDescription)\n", stderr)
        exit(2)
    }

case "self-test":
    let passed = runSelfTest()
    exit(passed ? 0 : 1)

default:
    fputs("Unknown subcommand: \(args[1])\n", stderr)
    exit(1)
}
