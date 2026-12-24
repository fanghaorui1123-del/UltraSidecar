import SwiftUI

struct ContentView: View {
    @ObservedObject var client: MacCompanionClient
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var motion: MotionTrigger { client.motionTrigger }
    private var recorder: UltrasonicRecorder { client.recorder }
    private var volumeGuard: VolumeAndGainGuard { client.volumeGuard }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    statusHeaderCard

                    if let errorMessage = client.lastErrorMessage {
                        errorBanner(errorMessage)
                    }

                    positionHeroCard

                    metricsGridCard

                    if horizontalSizeClass == .compact {
                        VStack(spacing: 16) {
                            imuStatusCard
                            controlsCard
                        }
                    } else {
                        HStack(alignment: .top, spacing: 20) {
                            imuStatusCard
                            controlsCard
                        }
                    }

                    if !client.history.isEmpty {
                        historyCard
                    }
                }
                .padding(24)
                .frame(maxWidth: 1120)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("UltraSidecar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    connectionPill
                }
            }
        }
    }

    // MARK: - Header & Alerts

    private var statusHeaderCard: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(client.connectionState.displayText)
                    .font(.headline)
                HStack(spacing: 12) {
                    Label(
                        String(format: "%.0f Hz", recorder.actualSampleRate),
                        systemImage: "waveform"
                    )
                    Label(
                        client.backgroundKeepAliveEnabled ? "后台保活开" : "仅前台模式",
                        systemImage: client.backgroundKeepAliveEnabled ? "bolt.fill" : "display"
                    )
                    if volumeGuard.isBoostActive {
                        Label("已临时提音", systemImage: "speaker.wave.3.fill")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                client.reconnectNow()
            } label: {
                Label("重连", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.bordered)

            Button {
                Task {
                    await client.triggerMeasurementIfReady(yawDeltaDeg: 0.0, reason: .manual)
                }
            } label: {
                HStack(spacing: 8) {
                    if client.isMeasuring {
                        ProgressView()
                            .tint(.white)
                        Text(client.measuringStage ?? "测位中...")
                    } else {
                        Image(systemName: "dot.radiowaves.left.and.right")
                        Text("立即测位")
                    }
                }
                .font(.headline)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!client.connectionState.isConnected || client.isMeasuring)
        }
        .padding(18)
        .background(cardBackground)
    }

    private var connectionPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(connectionColor)
                .frame(width: 8, height: 8)
            Text(connectionShortLabel)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(connectionColor.opacity(0.14), in: Capsule())
        .foregroundStyle(connectionColor)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.subheadline)
            Spacer()
            Button {
                client.clearError()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Position Hero

    private var positionHeroCard: some View {
        let result = client.latestResult
        let position = result?.position

        return VStack(spacing: 18) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("检测位置")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(position?.displayTitle ?? "等待首次测位")
                            .font(.system(size: 42, weight: .bold, design: .rounded))
                            .foregroundStyle(positionColor(position))
                        if let position {
                            Text(position.englishLabel)
                                .font(.title3.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let record = client.latestRecord {
                        HStack(spacing: 8) {
                            Text("\(record.reason.rawValue) · \(record.timestamp.formatted(date: .omitted, time: .standard))")
                            if let vp = record.result.verticalPosition, vp != .unknown {
                                Text("· \(vp.displayTitle)")
                                    .foregroundStyle(vp == .above ? .mint : (vp == .below ? .orange : .secondary))
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 8) {
                    Text("置信度")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(result.map { String(format: "%.0f%%", $0.confidence * 100) } ?? "—")
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                    if let result {
                        Label(
                            result.sidecarMoved ? "Sidecar 已自动切换" : "Sidecar 位置保持",
                            systemImage: result.sidecarMoved ? "checkmark.circle.fill" : "equal.circle"
                        )
                        .font(.caption.weight(.medium))
                        .foregroundStyle(result.sidecarMoved ? .green : .secondary)
                    }
                }
            }

            spatialDiagram(for: position)

            if let result {
                ProgressView(value: min(max(result.confidence, 0), 1))
                    .tint(positionColor(position))
            }
        }
        .padding(22)
        .background(cardBackground)
    }

    private func spatialDiagram(for position: DetectedPosition?) -> some View {
        VStack(spacing: 10) {
            deviceSlot(label: "正上方", active: position == .top)
                .frame(width: 112, height: 42)
            HStack(spacing: 16) {
                deviceSlot(label: "左侧", active: position == .left)
                VStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.secondary.opacity(position == .center ? 0.25 : 0.14))
                        .frame(width: 112, height: 64)
                        .overlay(
                            VStack(spacing: 2) {
                                Image(systemName: "laptopcomputer")
                                    .font(.title2)
                                Text("MacBook")
                                    .font(.caption2.weight(.medium))
                            }
                            .foregroundStyle(position == .center ? .primary : .secondary)
                        )
                    if position == .center {
                        Text("居中")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                }
                deviceSlot(label: "右侧", active: position == .right)
            }
            deviceSlot(label: "正下方", active: position == .bottom)
                .frame(width: 112, height: 42)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    private func deviceSlot(label: String, active: Bool) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(active ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: active ? 2.5 : 1)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(active ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .frame(width: 92, height: 64)
            .overlay(
                VStack(spacing: 3) {
                    Image(systemName: "ipad.landscape")
                        .font(.title3)
                    Text(label)
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(active ? Color.accentColor : .secondary)
            )
    }

    // MARK: - Telemetry Metrics

    private var metricsGridCard: some View {
        let result = client.latestResult
        let columns = [
            GridItem(.adaptive(minimum: 150), spacing: 14)
        ]

        return VStack(alignment: .leading, spacing: 12) {
            Text("声学测距指标")
                .font(.headline)

            LazyVGrid(columns: columns, spacing: 12) {
                metricTile(
                    title: "Δt 时间差",
                    value: result.map { String(format: "%+.3f ms", $0.deltaMs) } ?? "—",
                    subtitle: result.map { String(format: "%+.1f samples", $0.deltaSamples) } ?? "等待数据"
                )
                metricTile(
                    title: "声程差",
                    value: result.map { String(format: "%+.1f cm", $0.pathDiffCm) } ?? "—",
                    subtitle: "声速 343 m/s"
                )
                metricTile(
                    title: "SNR 左声道",
                    value: result.map { String(format: "%.1f", $0.snrLeft) } ?? "—",
                    subtitle: "Chirp 17.8–19.3 kHz"
                )
                metricTile(
                    title: "SNR 右声道",
                    value: result.map { String(format: "%.1f", $0.snrRight) } ?? "—",
                    subtitle: "Chirp 17.8–19.3 kHz"
                )
                metricTile(
                    title: "有效配对",
                    value: result.map { "\($0.validPairs)" } ?? "—",
                    subtitle: "Chirp Pair"
                )
                metricTile(
                    title: "采样率",
                    value: String(format: "%.0f Hz", client.latestRecord?.sampleRate ?? recorder.actualSampleRate),
                    subtitle: ".measurement 模式"
                )
            }
        }
        .padding(18)
        .background(cardBackground)
    }

    private func metricTile(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - IMU & Controls

    private var imuStatusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("IMU 姿态触发")
                    .font(.headline)
                Spacer()
                Text(motion.state.displayTitle)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(imuColor.opacity(0.16), in: Capsule())
                    .foregroundStyle(imuColor)
            }

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("线加速度")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.2f g", motion.linearAccelG))
                        .font(.headline.monospacedDigit())
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("角速度")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.2f rad/s", motion.gyroRadPerSec))
                        .font(.headline.monospacedDigit())
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("相对偏航 ΔYaw")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%+.1f°", motion.yawDeltaDeg))
                        .font(.headline.monospacedDigit())
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("屏幕俯仰 Pitch")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(motion.pitchDeg.map { String(format: "%+.1f°", $0) } ?? "—")
                        .font(.headline.monospacedDigit())
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("高度变化 Δh")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(motion.altitudeDeltaM.map { String(format: "%+.2fm", $0) } ?? "—")
                        .font(.headline.monospacedDigit())
                }
            }

            if motion.state == .cooldown {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(format: "冷却剩余 %.1fs", motion.cooldownRemaining))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ProgressView(value: max(0, 3.0 - motion.cooldownRemaining), total: 3.0)
                        .tint(.orange)
                }
            }

            if let status = motion.statusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("纯陀螺仪参考系 (xArbitraryZVertical) · 25 Hz · 无磁力计干扰")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private var controlsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("运行设置")
                .font(.headline)

            Toggle(isOn: $client.autoIMUTriggerEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动 IMU 触发")
                        .font(.subheadline.weight(.medium))
                    Text("移动并放稳 1.2s 后自动发起超声测位")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            Toggle(isOn: $client.backgroundKeepAliveEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("后台保活模式")
                        .font(.subheadline.weight(.medium))
                    Text("Sidecar 前台时保持音频与 IMU 会话活跃")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            Toggle(isOn: $client.autoVolumeBoostEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("测位自动提音与恢复")
                        .font(.subheadline.weight(.medium))
                    Text("测试前提高双端音量/增益，完成后立即恢复原值")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if client.autoVolumeBoostEnabled {
                HStack {
                    Text("目标音量")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(value: $client.targetVolume, in: 0.5...1.0, step: 0.05)
                    Text(String(format: "%.0f%%", client.targetVolume * 100))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .frame(width: 40, alignment: .trailing)
                }
            }

            if let restoreSummary = volumeGuard.lastRestoreSummary {
                Text("上次恢复：\(restoreSummary)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    // MARK: - History

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("最近测位记录")
                .font(.headline)

            ForEach(client.history.prefix(8)) { record in
                HStack(spacing: 12) {
                    Text(record.result.position.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(positionColor(record.result.position))
                        .frame(width: 56, alignment: .leading)
                    Text(record.reason.rawValue)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(String(format: "Δt %+.2fms", record.result.deltaMs))
                        .font(.caption.monospacedDigit())
                    Text(String(format: "置信度 %.0f%%", record.result.confidence * 100))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(record.timestamp.formatted(date: .omitted, time: .standard))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
            }
        }
        .padding(18)
        .background(cardBackground)
    }

    // MARK: - Styling Helpers

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.05), lineWidth: 1)
            )
    }

    private var connectionColor: Color {
        switch client.connectionState {
        case .connected:
            return .green
        case .searching, .connecting:
            return .orange
        case .disconnected:
            return .red
        case .idle:
            return .gray
        }
    }

    private var connectionShortLabel: String {
        switch client.connectionState {
        case .connected:
            return "已连接"
        case .searching:
            return "搜索中"
        case .connecting:
            return "连接中"
        case .disconnected:
            return "已断开"
        case .idle:
            return "未启动"
        }
    }

    private var imuColor: Color {
        switch motion.state {
        case .idle:
            return .secondary
        case .moving:
            return .blue
        case .settled:
            return .green
        case .cooldown:
            return .orange
        }
    }

    private func positionColor(_ position: DetectedPosition?) -> Color {
        guard let position else { return .secondary }
        switch position {
        case .left:
            return .indigo
        case .right:
            return .teal
        case .top:
            return .mint
        case .bottom, .center:
            return .blue
        case .uncertain:
            return .orange
        }
    }
}
