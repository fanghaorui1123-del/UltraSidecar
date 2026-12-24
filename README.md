# UltraSidecar

零额外硬件的 **MacBook + iPad 随航（Sidecar）自动排屏工具**：利用 MacBook 内建双扬声器发射同步时分复用（TDM）超声波 Chirp（`17.8–19.3 kHz`）+ iPad 单麦解析包络首达峰 TDOA 测向 + 陀螺仪搬动触发，自动识别 iPad 位于 Mac 的**左侧、右侧或正下方**，并调用 macOS CoreGraphics 自动调整随航副屏排列位置。

## 核心特性

- **TDM 同频对称超声波测向**：左右声道均使用 `17.8–19.3 kHz` 黄金频段（避开 iPad 麦克风 `>19.5 kHz` 硬件低通衰减），右声道在同一 DAC 时钟下精确延迟 `100 ms` 发射，单次 `Accelerate/vDSP` FFT 匹配滤波（Hamming 窗 `-42 dB` 旁瓣抑制）+ 首达峰检测抗桌面多径反射。
- **双端音量自动保护**：测位期间自动取消静音并临时调大音量（默认 `85%`），测位结束后立即恢复原音量与静音状态。
- **自动随航排屏**：基于 `CGConfigureDisplayOrigin` 自动将随航副屏移至主屏左侧、右侧或正下方，并支持随航刚接入时自动触发一次测位。
- **两种使用形态**：
  - **原生全后台版 (`MacApp/` + `iPadApp/`)**：`iPadApp` 开启后台音频保活后，可在随航全屏显示 Mac 画面时继续由纯陀螺仪感知搬动并自动后台测位；内置 GitHub Actions 云端打包 `.ipa` 工作流（免本机安装 Xcode）。
  - **免安装网页版 (`prototype/`)**：Mac 运行本地 HTTPS 服务，iPad 直接用 Safari 打开即可按需测位（平时关闭麦克风，仅在随航连接或陀螺仪搬动后唤醒 `1.2s`）。

## 目录结构

```text
.
├── MacApp/                             # 原生 macOS 菜单栏端 & UltraSidecarCore / CLI (SwiftPM)
├── iPadApp/                            # 原生 iPadOS SwiftUI 伴侣端 (IMU 触发 + 后台保活)
├── prototype/                          # 免安装 HTTPS 桥接服务 & iPad Safari 网页端
└── .github/workflows/build-ipad-ipa.yml # GitHub Actions 免 Xcode 云端编译未签名 IPA
```

## 快速开始

### 1. 编译并运行 macOS 端
```bash
cd MacApp
swift build -c release
swift run UltraSidecarSelfTest   # 运行 12 项合成信号与几何自测
.build/release/UltraSidecarMac   # 启动原生菜单栏端（配合 iPadApp 使用）
```

### 2. 免安装网页版（无需 iPad App）
```bash
python3 prototype/server.py --port 8443
```
在 iPad Safari 打开终端打印的 `https://<Mac局域网IP>:8443` 即可使用。

### 3. 免 Xcode 获取 iPad 原生 App（`.ipa`）
1. 推送本仓库到 GitHub 后，打开仓库的 **Actions → Build iPad Companion IPA**，下载产物 `UltraSidecarCompanion.ipa`。
2. 使用 [Sideloadly](https://sideloadly.io/) 将 `.ipa` 签名安装到 iPad（使用个人 Apple ID，不越狱、不影响 AppleCare+）。
3. 在 iPad App 中打开 **“后台保活”** 与 **“陀螺仪自动触发”**，即可在随航全屏下无感自动排屏。
