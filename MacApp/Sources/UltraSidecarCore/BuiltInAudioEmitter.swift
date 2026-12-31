import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox

public struct AudioOutputDevice: Sendable {
    public let id: AudioDeviceID
    public let name: String
    public let isBuiltIn: Bool
}

public enum AcousticSignalGenerator {
    public static func generateChirp(
        f0: Double = AcousticConfig.chirpF0,
        f1: Double = AcousticConfig.chirpF1,
        duration: Double = AcousticConfig.chirpDuration,
        sampleRate: Double = AcousticConfig.emitSampleRate,
        tukeyAlpha: Double = AcousticConfig.transmitTukeyAlpha
    ) -> [Float] {
        let n = Int((duration * sampleRate).rounded())
        guard n > 0 else { return [] }
        var out = [Float](repeating: 0, count: n)
        let k = (f1 - f0) / duration
        let edge = tukeyAlpha * Double(n - 1) / 2.0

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

    public static func applyHammingWindow(_ x: [Float]) -> [Float] {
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

    /// Generates 3 TDM L+R pairs on the same 17.8-19.3 kHz band:
    /// For pair p: Left fires at leadPad + p * pairPeriod; Right fires at Left + lrOffset.
    public static func generateTDMStereoBurst(gain: Float) -> (left: [Float], right: [Float]) {
        let sr = AcousticConfig.emitSampleRate
        let chirp = generateChirp(sampleRate: sr)
        let leadPad = Int((AcousticConfig.leadPadSeconds * sr).rounded())
        let tailPad = Int((AcousticConfig.tailPadSeconds * sr).rounded())
        let lrOffset = Int((AcousticConfig.lrOffsetSeconds * sr).rounded())
        let pairPeriod = Int((AcousticConfig.pairPeriodSeconds * sr).rounded())

        let lastRightEnd = leadPad + (AcousticConfig.pairCount - 1) * pairPeriod + lrOffset + chirp.count
        let totalSamples = lastRightEnd + tailPad

        var leftBuf = [Float](repeating: 0, count: totalSamples)
        var rightBuf = [Float](repeating: 0, count: totalSamples)

        for p in 0..<AcousticConfig.pairCount {
            let lStart = leadPad + p * pairPeriod
            let rStart = lStart + lrOffset
            for i in 0..<chirp.count {
                let s = chirp[i] * gain
                leftBuf[lStart + i] = s
                rightBuf[rStart + i] = s
            }
        }
        return (leftBuf, rightBuf)
    }
}

public final class BuiltInAudioEmitter: @unchecked Sendable {
    /// Serializes all emissions process-wide so concurrent calls never overlap MacVolumeGuard
    /// and leave the system volume stuck at the boosted level.
    private static let emitLock = NSLock()

    public init() {}

    public func findBuiltInSpeaker() -> AudioOutputDevice? {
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
            if hasStereoOutput(dev) && transportType(dev) == kAudioDeviceTransportTypeBuiltIn {
                return AudioOutputDevice(id: dev, name: deviceName(dev), isBuiltIn: true)
            }
        }
        return nil
    }

    public func findDefaultOutput() -> AudioOutputDevice? {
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
        return AudioOutputDevice(
            id: deviceID,
            name: deviceName(deviceID),
            isBuiltIn: transportType(deviceID) == kAudioDeviceTransportTypeBuiltIn
        )
    }

    /// Emits the TDM ultrasonic burst to the built-in stereo speakers, temporarily boosting
    /// speaker volume (and unmuting) when `boostVolume` is true and restoring afterward.
    public func emit(
        gain: Float = 0.90,
        preferBuiltIn: Bool = true,
        boostVolume: Bool = true,
        targetVolume: Float = 1.0,
        allowUnmute: Bool = true,
        avoidBlastingActiveAudio: Bool = true
    ) throws -> AudioOutputDevice {
        Self.emitLock.lock()
        defer { Self.emitLock.unlock() }

        let device: AudioOutputDevice
        if preferBuiltIn {
            guard let builtIn = findBuiltInSpeaker() else {
                throw NSError(domain: "UltraSidecar", code: 10, userInfo: [NSLocalizedDescriptionKey: "Built-in stereo speaker not found (refusing to fall back to default output)"])
            }
            device = builtIn
        } else if let def = findDefaultOutput() {
            device = def
        } else {
            throw NSError(domain: "UltraSidecar", code: 10, userInfo: [NSLocalizedDescriptionKey: "No stereo audio output device found"])
        }

        let volumeGuard = MacVolumeGuard(deviceID: device.id)
        return try volumeGuard.withBoostedVolume(
            enabled: boostVolume,
            targetVolume: targetVolume,
            allowUnmute: allowUnmute,
            avoidBlastingActiveAudio: avoidBlastingActiveAudio
        ) {
            if boostVolume {
                usleep(45_000) // Allow speaker amplifier to settle at boosted volume before burst starts
            }
            try playBurst(on: device, gain: gain, requireExactDevice: preferBuiltIn)
            return device
        }
    }

    private func playBurst(on device: AudioOutputDevice, gain: Float, requireExactDevice: Bool) throws {
        let (left, right) = AcousticSignalGenerator.generateTDMStereoBurst(gain: max(0.05, min(1.0, gain)))

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)

        let outputNode = engine.outputNode
        guard let au = outputNode.audioUnit else {
            throw NSError(domain: "UltraSidecar", code: 13, userInfo: [NSLocalizedDescriptionKey: "Output audio unit unavailable"])
        }
        var devID = device.id
        let bindErr = AudioUnitSetProperty(
            au,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &devID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if bindErr != noErr && requireExactDevice {
            throw NSError(domain: "UltraSidecar", code: 14, userInfo: [NSLocalizedDescriptionKey: "Failed to bind built-in speaker (CoreAudio status=\(bindErr))"])
        }
        if requireExactDevice {
            var boundID: AudioDeviceID = 0
            var propSize = UInt32(MemoryLayout<AudioDeviceID>.size)
            let checkErr = AudioUnitGetProperty(
                au,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &boundID,
                &propSize
            )
            if checkErr != noErr || boundID != device.id {
                throw NSError(domain: "UltraSidecar", code: 16, userInfo: [NSLocalizedDescriptionKey: "Verified output device mismatch (expected=\(device.id), actual=\(boundID), status=\(checkErr))"])
            }
        }

        guard let format = AVAudioFormat(standardFormatWithSampleRate: AcousticConfig.emitSampleRate, channels: 2) else {
            throw NSError(domain: "UltraSidecar", code: 11, userInfo: [NSLocalizedDescriptionKey: "Failed to construct 48kHz stereo format"])
        }
        engine.connect(player, to: engine.mainMixerNode, format: format)

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(left.count)) else {
            throw NSError(domain: "UltraSidecar", code: 12, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate PCM buffer"])
        }
        buffer.frameLength = AVAudioFrameCount(left.count)
        if let ch = buffer.floatChannelData {
            left.withUnsafeBufferPointer { ch[0].update(from: $0.baseAddress!, count: left.count) }
            right.withUnsafeBufferPointer { ch[1].update(from: $0.baseAddress!, count: right.count) }
        }

        try engine.start()
        defer {
            player.stop()
            engine.stop()
        }
        let sem = DispatchSemaphore(value: 0)
        player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
            sem.signal()
        }
        player.play()
        let waitResult = sem.wait(timeout: .now() + 3.0)
        if waitResult == .timedOut {
            throw NSError(domain: "UltraSidecar", code: 15, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for ultrasonic burst playback"])
        }
        usleep(40_000) // Allow speaker hardware buffer to drain before restoring volume
    }

    // MARK: - CoreAudio Introspection

    private func deviceName(_ deviceID: AudioDeviceID) -> String {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &name) == noErr,
              let cfStr = name?.takeUnretainedValue() else {
            return "Unknown"
        }
        return cfStr as String
    }

    private func transportType(_ deviceID: AudioDeviceID) -> UInt32 {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &transport) == noErr else {
            return 0
        }
        return transport
    }

    private func hasStereoOutput(_ deviceID: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr, size > 0 else {
            return false
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let listPtr = raw.assumingMemoryBound(to: AudioBufferList.self)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, listPtr) == noErr else {
            return false
        }
        let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
        let channels = buffers.reduce(UInt32(0)) { $0 + $1.mNumberChannels }
        return channels >= 2
    }
}
