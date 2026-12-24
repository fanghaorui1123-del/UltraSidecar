import Combine
import Foundation

#if os(iOS)
import AVFoundation
#endif

/// Temporarily boosts iPad microphone input gain (when supported by the hardware audio route)
/// during ultrasonic capture and **always** restores the original input gain afterwards.
///
/// Note: iPad is strictly the acoustic receiver (Mac emits the chirps), so system playback
/// volume is intentionally NOT manipulated via private/fragile `MPVolumeView` slider hacks.
@MainActor
public final class VolumeAndGainGuard: ObservableObject {
    @Published public private(set) var isBoostActive = false
    @Published public private(set) var lastSavedVolume: Float?
    @Published public private(set) var lastSavedInputGain: Float?
    @Published public private(set) var currentOutputVolume: Float = 0.0
    @Published public private(set) var lastRestoreSummary: String?

    private var activeNestingDepth = 0
    private var savedInputGain: Float?
    private var didAdjustInputGain = false

    public init() {
        #if os(iOS)
        currentOutputVolume = AVAudioSession.sharedInstance().outputVolume
        #endif
    }

    /// Executes `operation` while temporarily maximizing microphone input gain (if settable).
    /// Original input gain is guaranteed to be restored on normal completion, thrown error, or cancellation.
    public func withBoostedAudio<T>(
        enabled: Bool,
        targetVolume: Float = WireProtocol.defaultTargetVolume,
        operation: @MainActor () async throws -> T
    ) async throws -> T {
        guard enabled else {
            return try await operation()
        }

        beginBoost()
        do {
            let result = try await operation()
            endBoost()
            return result
        } catch {
            endBoost()
            throw error
        }
    }

    public func refreshCurrentVolume() {
        #if os(iOS)
        currentOutputVolume = AVAudioSession.sharedInstance().outputVolume
        #endif
    }

    private func beginBoost() {
        activeNestingDepth += 1
        guard activeNestingDepth == 1 else { return }

        didAdjustInputGain = false

        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        currentOutputVolume = session.outputVolume
        lastSavedVolume = currentOutputVolume

        if session.isInputGainSettable {
            let originalGain = session.inputGain
            savedInputGain = originalGain
            lastSavedInputGain = originalGain
            do {
                try session.setInputGain(1.0)
                didAdjustInputGain = true
            } catch {
                lastRestoreSummary = "麦克风增益提升失败：\(error.localizedDescription)"
            }
        } else {
            savedInputGain = nil
            lastSavedInputGain = nil
        }
        #else
        savedInputGain = nil
        #endif

        isBoostActive = didAdjustInputGain
    }

    private func endBoost() {
        guard activeNestingDepth > 0 else { return }
        activeNestingDepth -= 1
        guard activeNestingDepth == 0 else { return }

        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if didAdjustInputGain, let originalGain = savedInputGain, session.isInputGainSettable {
            do {
                try session.setInputGain(originalGain)
                lastRestoreSummary = String(format: "麦克风增益已恢复 %.2f", originalGain)
            } catch {
                lastRestoreSummary = "麦克风增益恢复失败：\(error.localizedDescription)"
            }
        }
        currentOutputVolume = session.outputVolume
        #endif

        didAdjustInputGain = false
        savedInputGain = nil
        isBoostActive = false
    }
}
