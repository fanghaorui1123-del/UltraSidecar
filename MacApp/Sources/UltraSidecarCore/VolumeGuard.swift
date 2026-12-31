import Foundation
import CoreAudio
import AudioToolbox

/// Saves and temporarily boosts the Mac built-in speaker's output volume & mute state
/// during ultrasonic positioning, guaranteeing restoration afterward.
public final class MacVolumeGuard: @unchecked Sendable {
    private struct SavedState {
        let deviceID: AudioDeviceID
        let muteMaster: UInt32?
        let muteChannels: [(UInt32, UInt32)]
        let volumeMaster: Float32?
        let volumeChannels: [(UInt32, Float32)]
    }

    private let deviceID: AudioDeviceID
    private var saved: SavedState?

    public init(deviceID: AudioDeviceID) {
        self.deviceID = deviceID
    }

    /// Maximum volume target allowed when another application is actively playing media on this speaker,
    /// preventing music/video from suddenly blasting at 100% during seamless background measurements.
    public static let activeMediaMaxBoostVolume: Float32 = 0.35

    /// Pure helper for computing effective target boost volume (unit-testable without hardware).
    public static func effectiveBoostTarget(
        requestedTarget: Float32,
        otherAudioActive: Bool,
        avoidBlastingActiveAudio: Bool = true
    ) -> (target: Float32, allowUnmute: Bool) {
        let clamped = max(0.05, min(1.0, requestedTarget))
        if avoidBlastingActiveAudio && otherAudioActive {
            return (min(clamped, activeMediaMaxBoostVolume), false)
        }
        return (clamped, true)
    }

    /// Queries CoreAudio to check if any process is currently rendering audio to `deviceID`.
    /// Call this BEFORE starting our own `AVAudioEngine` so we only detect external media playback.
    public func isDeviceRunningSomewhere() -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &running) == noErr else {
            return false
        }
        return running != 0
    }

    /// Executes `body` while the target audio device is raised to at least `targetVolume`
    /// (and unmuted when `allowUnmute` is true).
    /// When `avoidBlastingActiveAudio` is true and another app is currently playing audio on the
    /// speaker, master volume lift is capped so active music/video is never suddenly blasted.
    /// Original mute & volume settings are always restored before returning.
    public func withBoostedVolume<T>(
        enabled: Bool,
        targetVolume: Float32 = 1.0,
        allowUnmute: Bool = true,
        avoidBlastingActiveAudio: Bool = true,
        body: () throws -> T
    ) rethrows -> T {
        guard enabled else {
            return try body()
        }
        let otherPlaying = avoidBlastingActiveAudio ? isDeviceRunningSomewhere() : false
        let policy = Self.effectiveBoostTarget(
            requestedTarget: targetVolume,
            otherAudioActive: otherPlaying,
            avoidBlastingActiveAudio: avoidBlastingActiveAudio
        )
        captureAndBoost(to: policy.target, allowUnmute: allowUnmute && policy.allowUnmute)
        defer { restore() }
        return try body()
    }

    private func captureAndBoost(to target: Float32, allowUnmute: Bool) {
        let muteMaster = readMute(element: kAudioObjectPropertyElementMain)
        var muteChannels: [(UInt32, UInt32)] = []
        for ch: UInt32 in 1...2 {
            if let m = readMute(element: ch) {
                muteChannels.append((ch, m))
            }
        }

        let volumeMaster = readVolume(element: kAudioObjectPropertyElementMain)
        var volumeChannels: [(UInt32, Float32)] = []
        for ch: UInt32 in 1...2 {
            if let v = readVolume(element: ch) {
                volumeChannels.append((ch, v))
            }
        }

        saved = SavedState(
            deviceID: deviceID,
            muteMaster: muteMaster,
            muteChannels: muteChannels,
            volumeMaster: volumeMaster,
            volumeChannels: volumeChannels
        )

        // Unmute if currently muted and allowed by local policy
        if allowUnmute {
            if let m = muteMaster, m != 0 {
                writeMute(0, element: kAudioObjectPropertyElementMain)
            }
            for (ch, m) in muteChannels where m != 0 {
                writeMute(0, element: ch)
            }
        }

        // Only raise volume if lower than target (never lower user's volume if already louder)
        if let v = volumeMaster {
            if v < target {
                writeVolume(target, element: kAudioObjectPropertyElementMain)
            }
        } else {
            for (ch, v) in volumeChannels where v < target {
                writeVolume(target, element: ch)
            }
        }
    }

    public func restore() {
        guard let state = saved else { return }
        saved = nil

        if let v = state.volumeMaster {
            writeVolume(v, element: kAudioObjectPropertyElementMain)
        } else {
            for (ch, v) in state.volumeChannels {
                writeVolume(v, element: ch)
            }
        }

        if let m = state.muteMaster {
            writeMute(m, element: kAudioObjectPropertyElementMain)
        }
        for (ch, m) in state.muteChannels {
            writeMute(m, element: ch)
        }
    }

    // MARK: - CoreAudio Property Helpers

    private func readMute(element: UInt32) -> UInt32? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private func writeMute(_ value: UInt32, element: UInt32) {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(deviceID, &addr),
              AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr,
              settable.boolValue else { return }
        var v = value
        _ = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v)
    }

    private func readVolume(element: UInt32) -> Float32? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private func writeVolume(_ value: Float32, element: UInt32) {
        if element == kAudioObjectPropertyElementMain {
            var vAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            var vSettable: DarwinBoolean = false
            if AudioObjectHasProperty(deviceID, &vAddr),
               AudioObjectIsPropertySettable(deviceID, &vAddr, &vSettable) == noErr,
               vSettable.boolValue {
                var v = value
                _ = AudioObjectSetPropertyData(deviceID, &vAddr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
            }
        }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(deviceID, &addr),
              AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr,
              settable.boolValue else { return }
        var v = value
        _ = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }
}
