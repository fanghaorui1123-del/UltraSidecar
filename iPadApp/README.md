# UltraSidecar iPadOS Companion App

原生 SwiftUI iPadOS 伴侣应用，负责：
- 通过 Bonjour (`_ultrasidecar._tcp`) 自动发现并连接 Mac 端（含连接超时回退与 `measurementID` 请求关联）；
- 监听 25 Hz 纯陀螺仪 IMU 动作（`xArbitraryZVertical`，无磁力计干扰），结合重力倾角（`pitchDeg`）与 `CMAltimeter` 气压计相对高度变化（`altitudeDeltaM`）辅助上下方位（`top` / `bottom`）判别，在“移动 → 放稳 1.2s”后自动触发测位（支持冷却期内二次搬动追测与挂起时间跨度保护）；
- 以 `.measurement` 模式采集 48 kHz / 1.20s 单声道 `Float32` PCM 超声 Chirp（关闭 AGC / 降噪 / 高通）；
- 在测位期间仅在硬件支持时临时提高 iPad 麦克风输入增益（`AVAudioSession.setInputGain`），结束后无论成功或失败均保证恢复原值（不触碰 iPad 系统播放音量 / 不使用 `MPVolumeView`；扬声器播放音量提升与恢复仅在 Mac 端执行）；
- 通过 `remoteTriggerEnabled` 开关控制是否允许响应 Mac 端 `remote_trigger` 菜单栏一键远程测位，并支持 Sidecar 前台下的 **后台保活模式**。

## 目录结构

```text
iPadApp/
├── project.yml
├── README.md
├── Sources/
│   ├── App/
│   │   ├── UltraSidecarCompanionApp.swift
│   │   └── ContentView.swift
│   ├── Audio/
│   │   ├── UltrasonicRecorder.swift
│   │   └── VolumeAndGainGuard.swift
│   ├── Motion/
│   │   ├── MotionStateMachine.swift
│   │   └── MotionTrigger.swift
│   ├── Network/
│   │   └── MacCompanionClient.swift
│   └── Protocol/
│       └── WireProtocol.swift
└── Tests/
    └── MotionStateMachineTests.swift
```

## 在 Xcode 中构建与运行

1. **安装 XcodeGen**（如尚未安装）：
   ```bash
   brew install xcodegen
   ```
2. **生成 `.xcodeproj` 工程**：
   ```bash
   cd iPadApp
   xcodegen generate
   open UltraSidecarCompanion.xcodeproj
   ```
3. **配置签名**：
   - 在 Xcode 左侧选择 `UltraSidecarCompanion` target → **Signing & Capabilities**；
   - 选择你的 Apple Developer Team，如需避免 Bundle ID 冲突，将 `com.ultrasidecar.companion` 改为你的唯一标识。
4. **连接 iPad 真机并运行**（真机才能使用 IMU、气压计、麦克风超声频段及输入增益调节）：
   - 首次启动时允许 **本地网络**、**麦克风** 与 **运动与健身** 权限；
   - 确保 Mac 与 iPad 处于同一局域网（或支持点对点 Wi-Fi）。
5. **Sidecar 后台保活与远程触发说明**：
   - 开启“后台保活模式”后，应用使用 `AVAudioSession.Category.playAndRecord` + `.measurement` + `.mixWithOthers` 并循环播放零能量静音缓冲，使 iPad 处于 Sidecar 前台时仍可持续监听 IMU 并响应 `remote_trigger`。
   - 可在“运行设置”中通过“允许 Mac 远程触发测位”（`remoteTriggerEnabled`）随时开启或屏蔽来自 Mac 菜单栏的远程测位指令。
   - 若仅在前台使用，可随时切换为“仅前台模式”。

## 无 Xcode 时运行纯 Swift 单元测试（macOS CommandLineTools）

`WireProtocol.swift` 与 `MotionStateMachine.swift` 不依赖 UIKit / CoreMotion / AVFoundation，可直接在 macOS 上通过 `swiftc` 编译验证：

```bash
swiftc -parse-as-library -swift-version 6 -DSTANDALONE_TEST_RUNNER \
  Sources/Protocol/WireProtocol.swift \
  Sources/Motion/MotionStateMachine.swift \
  Tests/MotionStateMachineTests.swift \
  -o /tmp/ultrasidecar_tests && /tmp/ultrasidecar_tests && rm -f /tmp/ultrasidecar_tests
```

在 Xcode 中，`Tests/MotionStateMachineTests.swift` 会自动作为标准 `XCTestCase` 单元测试运行。
