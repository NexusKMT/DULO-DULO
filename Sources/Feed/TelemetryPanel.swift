import SwiftUI

/// Full diagnostics sheet behind the HUD's waveform button: what the player is
/// doing, what the device is doing, and whether the queue is leaving the phone.
///
/// Grouped cards instead of a `List`: the sheet is read as one screen while a
/// video plays behind it, and iOS 15 has no `scrollContentBackground`.
struct TelemetryPanel: View {
    @ObservedObject var model: TelemetryDashboardModel
    @ObservedObject private var perf = PerformanceMonitor.shared
    @ObservedObject private var tracker = AVTelemetryTracker.shared

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 12) {
                    playbackCard
                    systemCard
                    uploadCard
                    footnote
                }
                .padding(16)
            }
            .background(ObsidianCanvas.ignoresSafeArea())
            .navigationTitle("诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(DuloCoral)
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .onAppear { model.refresh() }
    }

    // MARK: Playback

    private var playbackCard: some View {
        PanelCard(title: "播放") {
            PanelRow(label: "帧率", value: String(format: "%.1f fps", perf.currentSnapshot.fps))
            PanelRow(
                label: "卡顿",
                value: String(format: "%.1f ms/s", perf.currentSnapshot.hitchRatioMsPerSec),
                tint: perf.currentSnapshot.hitchRatioMsPerSec > 10 ? ErrorRed : nil
            )
            PanelRow(
                label: "首帧",
                value: tracker.latestTelemetry.map { String(format: "%.0f ms", $0.ttffMs) } ?? "—"
            )
            PanelRow(label: "缓存层级", value: tracker.latestTelemetry?.cacheTier ?? "—")
            PanelRow(
                label: "硬件解码器",
                value: "\(tracker.activeDecoderCount) / 2",
                tint: tracker.activeDecoderCount > 2 ? ErrorRed : nil
            )
            PanelRow(label: "丢帧", value: "\(perf.currentSnapshot.droppedFramesCount)")
        }
    }

    // MARK: System

    private var systemCard: some View {
        PanelCard(title: "系统") {
            PanelRow(
                label: "内存占用",
                value: String(format: "%.0f MB", perf.currentSnapshot.memoryFootprintMB)
            )
            PanelRow(
                label: "CPU",
                value: String(format: "%.0f %%", perf.currentSnapshot.cpuUsagePercent)
            )
            PanelRow(label: "热状态", value: thermalText(perf.currentSnapshot.thermalState))
            PanelRow(label: "会话", value: String(TelemetrySessionContext.current.id.prefix(8)))
        }
    }

    // MARK: Upload

    private var uploadCard: some View {
        PanelCard(title: "上报") {
            Toggle(isOn: Binding(
                get: { model.status.isEnabled },
                set: { model.setEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("允许匿名分析")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                    Text("只有计时、状态码与计数，不含内容、链接或设备标识")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.4))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(SwitchToggleStyle(tint: DuloCoral))
            .padding(.vertical, 2)

            Divider().overlay(Color.white.opacity(0.06))

            PanelRow(
                label: "待上传",
                value: "\(model.status.spooledEvents) 条 · \(byteText(model.status.spooledBytes))"
            )
            PanelRow(label: "上次响应", value: statusText)
            PanelRow(label: "上次成功", value: lastSuccessText)
            PanelRow(
                label: "连续失败",
                value: "\(model.status.consecutiveFailures)",
                tint: model.status.consecutiveFailures > 0 ? DuloApricot : nil
            )
            PanelRow(
                label: "已丢弃批次",
                value: "\(model.status.droppedBatches)",
                tint: model.status.droppedBatches > 0 ? ErrorRed : nil
            )

            if let error = model.status.lastError {
                Text(error)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(ErrorRed.opacity(0.85))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 8) {
                PanelButton(title: "立即上报", symbol: "arrow.up.circle") {
                    model.flush()
                }
                PanelButton(title: "清空队列", symbol: "trash", isDestructive: true) {
                    model.clear()
                }
            }
            .padding(.top, 2)
        }
    }

    private var footnote: some View {
        Text("崩溃、卡顿与启动耗时由系统的 MetricKit 采集，需在 设置 › 隐私 › 分析与改进 中开启共享；该部分不受上方开关控制。")
            .font(.system(size: 10))
            .foregroundStyle(.white.opacity(0.32))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }

    // MARK: Formatting

    private var statusText: String {
        guard let code = model.status.lastStatusCode else { return "—" }
        return "HTTP \(code)"
    }

    private var lastSuccessText: String {
        guard let date = model.status.lastSuccessAt else { return "—" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private func byteText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func thermalText(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "正常"
        case .fair: return "一般"
        case .serious: return "严重"
        case .critical: return "危急"
        @unknown default: return "未知"
        }
    }
}

// MARK: - Pieces

private struct PanelCard<Content: View>: View {
    let title: String
    let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.38))
            VStack(alignment: .leading, spacing: 7) {
                content
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(ObsidianSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5)
        )
    }
}

private struct PanelRow: View {
    let label: String
    let value: String
    var tint: Color?

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.55))
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(tint ?? .white.opacity(0.9))
                .lineLimit(1)
        }
    }
}

private struct PanelButton: View {
    let title: String
    let symbol: String
    var isDestructive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(isDestructive ? ErrorRed : DuloCoral)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill((isDestructive ? ErrorRed : DuloCoral).opacity(0.12))
            )
        }
        .buttonStyle(.plain)
    }
}
