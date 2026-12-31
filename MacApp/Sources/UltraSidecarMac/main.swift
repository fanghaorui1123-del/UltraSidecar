import AppKit
import Foundation
import UltraSidecarCore

@MainActor
final class MenuBarController: NSObject, NSApplicationDelegate, CompanionServerDelegate {
    private var statusItem: NSStatusItem!
    private let server = CompanionServer()

    private static let defaultsAutoArrangeKey = "ultrasidecar.autoArrange"
    private static let defaultsBoostVolumeKey = "ultrasidecar.boostVolume"
    private static let defaultsAllowUnmuteKey = "ultrasidecar.allowUnmute"
    private static let defaultsQuietModeKey = "ultrasidecar.quietModeFirst"

    private let statusMenuItem = NSMenuItem(title: "状态: 等待 iPad 连接...", action: nil, keyEquivalent: "")
    private let resultMenuItem = NSMenuItem(title: "最近测位: 暂无", action: nil, keyEquivalent: "")
    private let autoArrangeItem = NSMenuItem(title: "自动调整随航屏幕位置", action: #selector(toggleAutoArrange), keyEquivalent: "")
    private let quietModeItem = NSMenuItem(title: "无感温和发声优先 (失败自动增强重试)", action: #selector(toggleQuietMode), keyEquivalent: "")
    private let boostVolumeItem = NSMenuItem(title: "测位时临时提音并恢复 (媒体播放自动防炸音)", action: #selector(toggleBoostVolume), keyEquivalent: "")
    private let allowUnmuteItem = NSMenuItem(title: "允许测位时自动解除静音", action: #selector(toggleAllowUnmute), keyEquivalent: "")
    private let restoreLayoutItem = NSMenuItem(title: "恢复上次随航布局", action: #selector(restoreLayout), keyEquivalent: "z")

    private func boolPref(_ key: String, default defaultValue: Bool = true) -> Bool {
        if UserDefaults.standard.object(forKey: key) == nil {
            return defaultValue
        }
        return UserDefaults.standard.bool(forKey: key)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "🦇"

        let menu = NSMenu()
        statusMenuItem.isEnabled = false
        resultMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)
        menu.addItem(resultMenuItem)
        menu.addItem(.separator())

        let triggerItem = NSMenuItem(title: "立即测位 (通知 iPad)", action: #selector(triggerMeasure), keyEquivalent: "m")
        triggerItem.target = self
        menu.addItem(triggerItem)

        let testEmitItem = NSMenuItem(title: "测试本机超声波发射", action: #selector(testEmit), keyEquivalent: "t")
        testEmitItem.target = self
        menu.addItem(testEmitItem)

        restoreLayoutItem.target = self
        menu.addItem(restoreLayoutItem)

        menu.addItem(.separator())

        server.autoArrangeSidecar = boolPref(Self.defaultsAutoArrangeKey, default: true)
        server.quietModeFirst = boolPref(Self.defaultsQuietModeKey, default: true)
        server.boostVolumeOnMeasure = boolPref(Self.defaultsBoostVolumeKey, default: true)
        server.allowUnmuteOnMeasure = boolPref(Self.defaultsAllowUnmuteKey, default: true)

        autoArrangeItem.target = self
        autoArrangeItem.state = server.autoArrangeSidecar ? .on : .off
        menu.addItem(autoArrangeItem)

        quietModeItem.target = self
        quietModeItem.state = server.quietModeFirst ? .on : .off
        menu.addItem(quietModeItem)

        boostVolumeItem.target = self
        boostVolumeItem.state = server.boostVolumeOnMeasure ? .on : .off
        menu.addItem(boostVolumeItem)

        allowUnmuteItem.target = self
        allowUnmuteItem.state = server.allowUnmuteOnMeasure ? .on : .off
        menu.addItem(allowUnmuteItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 Bat (UltraSidecar)", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu

        server.delegate = self
        do {
            try server.start()
        } catch {
            statusMenuItem.title = "启动失败: \(error.localizedDescription)"
        }
    }

    @objc private func triggerMeasure() {
        server.sendRemoteTrigger()
    }

    @objc private func testEmit() {
        server.testEmit()
    }

    @objc private func restoreLayout() {
        _ = server.restorePreviousLayout()
    }

    @objc private func toggleAutoArrange() {
        server.autoArrangeSidecar.toggle()
        UserDefaults.standard.set(server.autoArrangeSidecar, forKey: Self.defaultsAutoArrangeKey)
        autoArrangeItem.state = server.autoArrangeSidecar ? .on : .off
    }

    @objc private func toggleQuietMode() {
        server.quietModeFirst.toggle()
        UserDefaults.standard.set(server.quietModeFirst, forKey: Self.defaultsQuietModeKey)
        quietModeItem.state = server.quietModeFirst ? .on : .off
    }

    @objc private func toggleBoostVolume() {
        server.boostVolumeOnMeasure.toggle()
        UserDefaults.standard.set(server.boostVolumeOnMeasure, forKey: Self.defaultsBoostVolumeKey)
        boostVolumeItem.state = server.boostVolumeOnMeasure ? .on : .off
    }

    @objc private func toggleAllowUnmute() {
        server.allowUnmuteOnMeasure.toggle()
        UserDefaults.standard.set(server.allowUnmuteOnMeasure, forKey: Self.defaultsAllowUnmuteKey)
        allowUnmuteItem.state = server.allowUnmuteOnMeasure ? .on : .off
    }

    @objc private func quitApp() {
        server.stop()
        NSApplication.shared.terminate(nil)
    }

    // MARK: - CompanionServerDelegate

    nonisolated func serverDidUpdateConnectionCount(_ count: Int) {
        Task { @MainActor in
            if count > 0 {
                statusMenuItem.title = "状态: 已连接 \(count) 台 iPad"
            } else {
                statusMenuItem.title = "状态: 等待 iPad 连接..."
            }
        }
    }

    nonisolated func serverDidProduceMeasurement(_ result: MeasurementResult, arrangeOutcome: ArrangeOutcome) {
        Task { @MainActor in
            let label: String
            switch result.position {
            case .left:
                statusItem.button?.title = "🦇⬅️"
                label = "左侧"
            case .right:
                statusItem.button?.title = "🦇➡️"
                label = "右侧"
            case .top:
                statusItem.button?.title = "🦇⬆️"
                label = "正上方"
            case .bottom, .center:
                statusItem.button?.title = "🦇⬇️"
                label = result.position == .bottom ? "正下方" : "居中"
            case .uncertain:
                statusItem.button?.title = "🦇⚠️"
                label = "不确定"
            }
            let vTag: String
            if result.position == .left || result.position == .right {
                switch result.verticalPosition {
                case .above: vTag = "·高于Mac"
                case .below: vTag = "·低于Mac"
                default: vTag = ""
                }
            } else {
                vTag = ""
            }
            let movedTag: String
            switch arrangeOutcome {
            case .moved: movedTag = " · 已排屏"
            case .alreadyAligned: movedTag = " · 已在目标位置"
            case .failed: movedTag = " · 排屏失败"
            case .notFound, .uncertain: movedTag = ""
            }
            resultMenuItem.title = String(
                format: "最近测位: %@%@ (Δt=%+.2fms, SNR=%.0f/%.0f, %d/3)%@",
                label, vTag, result.deltaMs, result.snrLeft, result.snrRight, result.validPairs, movedTag
            )
            print("[UltraSidecarMac] \(resultMenuItem.title)")
        }
    }

    nonisolated func serverDidLog(_ message: String) {
        print("[UltraSidecarMac] \(message)")
    }
}

setbuf(stdout, nil)
setbuf(stderr, nil)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = MenuBarController()
app.delegate = controller
app.run()
