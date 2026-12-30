# UltraSidecar

[中文](README.md) | [English](README_EN.md) · [在线演示与下载站](https://fanghaorui1123-del.github.io/UltraSidecar/)

<p align="center">
  <img src="website/assets/app-cover.png" alt="UltraSidecar Cover" width="100%" />
</p>

零额外硬件的 **MacBook + iPad 随航（Sidecar）自动排屏工具**：利用 MacBook 内建双扬声器发射同步时分复用（TDM）超声波 Chirp（`17.8–19.3 kHz`）+ iPad 单麦解析包络首达峰 TDOA 测向 + 屏幕倾角 / 气压计高低判断 + 陀螺仪搬动触发，自动识别 iPad 位于 Mac 的**左侧、右侧、正上方或正下方**，并调用 macOS CoreGraphics 自动调整随航副屏排列位置。

## 核心特性

- **TDM 同频对称超声波测向**：左右声道均使用 `17.8–19.3 kHz` 频段（避开部分 iPad 麦克风 `>19.5 kHz` 的高频滚降；实测 SNR 视机型、距离、朝向和环境而异），右声道在同一 DAC 时钟下精确延迟 `100 ms` 发射，单次 `Accelerate/vDSP` FFT 匹配滤波（Hamming 窗）+ 首达峰检测抗桌面多径反射。要求至少 `2/3` 组有效且离散度 `≤ 0.25 ms` 的一致脉冲才允许自动排屏。
- **上下高低方位判断（`top` / `bottom`）**：纯双扬声器 TDOA 因左右水平轴圆柱对称无法区分上下；UltraSidecar 结合 iPad 重力倾角 `pitchDeg`（横竖屏无关：`0°` 竖直、`+90°` 平放、负值前倾）与原生 `CMAltimeter` 气压计相对高度变化 `altitudeDeltaM`，在超声居中时拆分**正上方 / 正下方**，在左右摆放时也额外标注 **高于 Mac / 低于 Mac**。
- **Mac 本机音量保护与安全排屏**：仅绑定并校验 Mac 内建双扬声器（拒绝回退到蓝牙耳机/外接音响），发声与音量保护全局串行化；本机菜单栏开关（增音、允许自动解静音、自动排屏）始终优先于远端请求。仅识别明确的 `Sidecar`/`iPad` 副屏（不会误排普通 HDMI/USB-C 外接屏），使用会话级 `.forSession` 排列并提供 **“恢复上次随航布局”**。
- **两种使用形态**：
  - **原生全后台版 (`MacApp/` + `iPadApp/`)**：`iPadApp` 开启后台音频保活后，可在随航全屏显示 Mac 画面时继续由纯陀螺仪感知搬动并自动后台测位（实际保活时长受 iPadOS 系统策略制约）；提供独立 `允许 Mac 远程触发测位` 开关；内置 GitHub Actions 云端验证与打包 `.ipa` 工作流（免本机安装 Xcode）。
  - **免安装网页版 (`prototype/`)**：Mac 运行本地 HTTPS 服务，iPad 直接用 Safari 打开即可按需测位（平时关闭麦克风，仅在随航连接或陀螺仪搬动后唤醒 `1.2s`；支持可选 `--auth-token` 和 `--disable-auto-arrange`）。

## 目录结构

```text
.
├── MacApp/                             # 原生 macOS 菜单栏端 & UltraSidecarCore / CLI (SwiftPM)
├── iPadApp/                            # 原生 iPadOS SwiftUI 伴侣端 (IMU + 气压计 + 后台保活)
├── prototype/                          # 免安装 HTTPS 桥接服务 & iPad Safari 网页端
└── .github/workflows/build-ipad-ipa.yml # GitHub Actions 跨端测试 + 免 Xcode 云端编译未签名 IPA
```

## 快速开始

### 1. 编译并运行 macOS 端
```bash
cd MacApp
swift build -c release
swift run UltraSidecarSelfTest               # 运行全部 16 项合成信号、融合、协议、几何与硬件检测
swift run UltraSidecarSelfTest --pure-only   # 无扬声器的 CI 环境跳过硬件检测
.build/release/UltraSidecarMac               # 启动原生菜单栏端（配合 iPadApp 使用）
```

> CLI 说明：`UltraSidecarCLI analyze` 默认关闭 `--auto-arrange`（默认 `0`），避免独立调用时意外移动显示器；需要自动排屏时请显式传 `--auto-arrange 1`。

### 2. 免安装网页版（无需 iPad App）
```bash
python3 prototype/server.py --port 8443
```
在 iPad Safari 打开终端打印的 `https://<Mac局域网IP>:8443` 即可使用。共享网络/演示环境可加：
```bash
python3 prototype/server.py --port 8443 --auth-token <口令> --disable-auto-arrange
```

### 3. 免 Xcode 获取 iPad 原生 App（`.ipa`）
1. 推送本仓库到 GitHub 后，打开仓库的 **Actions → Build & Verify UltraSidecar**，下载产物 `UltraSidecarCompanion-IPA`（包含未签名 `UltraSidecarCompanion.ipa`）。
2. 使用 [Sideloadly](https://sideloadly.io/) 将 `.ipa` 用个人 Apple ID 签名安装到 iPad（不越狱、不影响 AppleCare+）。
3. 在 iPad App 中打开 **“后台保活”** 与 **“陀螺仪自动触发”**，即可在随航前台下自动测位与排屏。

## 安全与局限提示

- **超声并非对所有人完全不可闻**：`17.8–19.3 kHz` 在部分年轻听觉或近距离高音量下仍可能被察觉。
- **局域网传输边界**：当前原生 Bonjour+TCP 协议面向个人可信局域网，尚未启用首次设备配对与 TLS 双向认证；请勿在不可信公共 Wi-Fi 上开启自动排屏与远程触发。
- **物理定位边界**：`left`/`right` 依据左右扬声器声程差，`top`/`bottom` 依据屏幕倾角与可选气压计变化量；如 iPad 置于高支架仍明显后仰（`>25°`），请优先使用原生 `iPadApp`（含 `CMAltimeter` 气压计辅助）。
