import Combine
import Foundation

#if os(iOS)
import AVFoundation
import MediaPlayer
import UIKit
#endif

/// Temporarily boosts iPad system output volume and microphone input gain during ultrasonic
/// measurements and **always** restores the original values afterwards.
@MainActor
public final class VolumeAndGainGuard: ObservableObject {
    @Published public private(set) var isBoostActive = false
    @Published public private(set) var lastSavedVolume: Float?
    @Published public private(set) var lastSavedInputGain: Float?
    @Published public private(set) var currentOutputVolume: Float = 0.0
    @Published public private(set) var lastRestoreSummary: String?

    private var activeNestingDepth = 0
    private var savedVolume: Float?
    private var savedInputGain: Float?
    private var didBoostVolume = false
    private var didAdjustInputGain = false

    #if os(iOS)
    private var hiddenVolumeView: MPVolumeView?
    private weak var cachedVolumeSlider: UISlider?
    #endif

    public init() {
        #if os(iOS)
        currentOutputVolume = AVAudioSession.sharedInstance().outputVolume
        #endif
    }

    /// Executes `operation` while temporarily raising output volume (if lower than `targetVolume`)
    /// and setting microphone input gain to `1.0` (if supported).
    ///
    /// Original values are guaranteed to be restored on normal completion, thrown error, or task cancellation.
    public func withBoostedAudio<T>(
        enabled: Bool,
        targetVolume: Float = WireProtocol.defaultTargetVolume,
        operation: () async throws -> T
    ) async throws -> T {
        guard enabled else {
            return try await operation()
        }

        await beginBoost(targetVolume: targetVolume)
        do {
            let result = try await operation()
            await endBoost()
            return result
        } catch {
            await endBoost()
            throw error
        }
    }

    public func refreshCurrentVolume() {
        #if os(iOS)
        currentOutputVolume = AVAudioSession.sharedInstance().outputVolume
        #endif
    }

    private func beginBoost(targetVolume: Float) async {
        activeNestingDepth += 1
        guard activeNestingDepth == 1 else {
            return
        }

        let clampedTarget = min(max(targetVolume, 0.0), 1.0)
        didBoostVolume = false
        didAdjustInputGain = false

        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let originalVolume = session.outputVolume
        savedVolume = originalVolume
        lastSavedVolume = originalVolume
        currentOutputVolume = originalVolume

        if session.isInputGainSettable {
            let originalGain = session.inputGain
            savedInputGain = originalGain
            lastSavedInputGain = originalGain
            do {
                try session.setInputGain(1.0)
                didAdjustInputGain = true
            } catch {
                lastRestoreSummary = "输入增益提升失败：\(error.localizedDescription)"
            }
        } else {
            savedInputGain = nil
            lastSavedInputGain = nil
        }

        if originalVolume + 0.005 < clampedTarget {
            let applied = setSystemVolume(clampedTarget)
            if applied {
                didBoostVolume = true
                // Give iOS a brief window to propagate the hardware volume route change.
                try? await Task.sleep(for: .milliseconds(70))
                currentOutputVolume = session.outputVolume
            } else {
                lastRestoreSummary = "未能获取系统音量滑块（模拟器或无活动窗口）"
            }
        }
        #else
        savedVolume = nil
        savedInputGain = nil
        #endif

        isBoostActive = didBoostVolume || didAdjustInputGain
    }

    private func endBoost() async {
        guard activeNestingDepth > 0 else { return }
        activeNestingDepth -= 1
        guard activeNestingDepth == 0 else { return }

        var restoreNotes: [String] = []

        #if os(iOS)
        let session = AVAudioSession.sharedInstance()

        if didBoostVolume, let originalVolume = savedVolume {
            let restored = setSystemVolume(originalVolume)
            if restored {
                try? await Task.sleep(for: .milliseconds(40))
                currentOutputVolume = session.outputVolume
                restoreNotes.append(String(format: "音量恢复 %.0f%%", originalVolume * 100))
            } else {
                restoreNotes.append("音量恢复失败")
            }
        }

        if didAdjustInputGain, let originalGain = savedInputGain, session.isInputGainSettable {
            do {
                try session.setInputGain(originalGain)
                restoreNotes.append(String(format: "增益恢复 %.2f", originalGain))
            } catch {
                restoreNotes.append("增益恢复失败：\(error.localizedDescription)")
            }
        }

        currentOutputVolume = session.outputVolume
        #endif

        didBoostVolume = false
        didAdjustInputGain = false
        savedVolume = nil
        savedInputGain = nil
        isBoostActive = false

        if !restoreNotes.isEmpty {
            lastRestoreSummary = restoreNotes.joined(separator: " · ")
        }
    }

    #if os(iOS)
    @discardableResult
    private func setSystemVolume(_ value: Float) -> Bool {
        let clamped = min(max(value, 0.0), 1.0)
        guard let slider = resolveVolumeSlider() else {
            return false
        }
        slider.setValue(clamped, animated: false)
        slider.sendActions(for: .valueChanged)
        return true
    }

    private func resolveVolumeSlider() -> UISlider? {
        if let cachedVolumeSlider, cachedVolumeSlider.window != nil {
            return cachedVolumeSlider
        }

        guard let hostWindow = activeKeyWindow() else {
            return nil
        }

        let volumeView: MPVolumeView
        if let existing = hiddenVolumeView {
            volumeView = existing
        } else {
            // Keep view offscreen with tiny non-zero alpha so UIKit continues routing volume updates.
            volumeView = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 1, height: 1))
            volumeView.alpha = 0.01
            volumeView.isUserInteractionEnabled = false
            volumeView.showsVolumeSlider = true
            hiddenVolumeView = volumeView
        }

        if volumeView.superview !== hostWindow {
            volumeView.removeFromSuperview()
            hostWindow.addSubview(volumeView)
        }
        volumeView.layoutIfNeeded()

        let slider = volumeView.subviews.first(where: { $0 is UISlider }) as? UISlider
        cachedVolumeSlider = slider
        return slider
    }

    private func activeKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }

        for scene in scenes {
            if let keyWindow = scene.windows.first(where: \.isKeyWindow) {
                return keyWindow
            }
            if let firstWindow = scene.windows.first {
                return firstWindow
            }
        }
        return nil
    }
    #endif
}
