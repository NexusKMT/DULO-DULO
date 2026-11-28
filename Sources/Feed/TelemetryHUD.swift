import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

// MARK: - Model

/// Live view of the telemetry queue.
///
/// Polls once a second: `status()` reads a cached record count plus one `stat`,
/// never the WAL itself, so an always-visible HUD cannot cost frames on an A9.
final class TelemetryDashboardModel: ObservableObject {
    @Published private(set) var status = TelemetryStatus()

    private var timer: Timer?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    deinit {
        timer?.invalidate()
    }

    /// `status()` is thread-safe and cheap; publishing from whatever thread the
    /// timer landed on is not, so the assignment always hops to the main queue.
    func refresh() {
        let snapshot = TelemetryClient.shared.status()
        if Thread.isMainThread {
            status = snapshot
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.status = snapshot
            }
        }
    }

    func setEnabled(_ enabled: Bool) {
        TelemetryClient.shared.isEnabled = enabled
        refresh()
    }

    func flush() {
        Task {
            await TelemetryClient.shared.flush()
            refresh()
        }
    }

    func clear() {
        TelemetryClient.shared.store.removeAll()
        refresh()
    }
}

// MARK: - HUD

/// Bottom-left playback HUD: identity, the three numbers that explain a slow
/// page, and the two actions worth having on a device in your hand.
///
/// Deliberately monochrome: a value is neutral until it is actually bad, so the
/// eye goes to the one number that is wrong instead of to five colours.
struct FeedDebugHUD: View {
    @ObservedObject var store: FeedStreamStore
    @ObservedObject private var perf = PerformanceMonitor.shared
    @ObservedObject private var tracker = AVTelemetryTracker.shared
    @StateObject private var dashboard = TelemetryDashboardModel()

    @State private var copied = false
    @State private var dislikedIds: Set<String> = []
    @State private var showPanel = false

    var body: some View {
        if let video = store.items.first(where: { $0.streamId == store.activeStreamId })?.video {
            VStack(alignment: .leading, spacing: 9) {
                header(video)
                metrics
                statusStrip
                if !video.title.isEmpty {
                    Text(video.title)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(11)
            .frame(maxWidth: 296, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .environment(\.colorScheme, .dark)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.5)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, 14)
            .padding(.bottom, 28)
            .sheet(isPresented: $showPanel) {
                TelemetryPanel(model: dashboard)
            }
        }
    }

    // MARK: Rows

    private func header(_ video: VideoItem) -> some View {
        HStack(spacing: 6) {
            Text(AppVersion.displayString)
                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.45))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 3, style: .continuous))

            Button {
                copy(video.id)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 8, weight: .bold))
                    Text(copied ? "已复制" : Self.shortID(video.id))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                }
                .foregroundStyle(copied ? DuloCoral : .white.opacity(0.85))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            let isDisliked = dislikedIds.contains(video.id)
            iconButton(
                isDisliked ? "heart.slash.fill" : "hand.thumbsdown",
                tint: isDisliked ? DuloCoral : .white.opacity(0.55)
            ) {
                guard !isDisliked else { return }
                recordDislike(video.id)
            }

            iconButton("waveform.path.ecg", tint: .white.opacity(0.55)) {
                showPanel = true
            }
        }
    }

    private var metrics: some View {
        HStack(alignment: .top, spacing: 0) {
            metric(
                "FPS",
                value: String(format: "%.0f", perf.currentSnapshot.fps),
                unit: "fps"
            )
            metricDivider
            metric(
                "HITCH",
                value: String(format: "%.1f", perf.currentSnapshot.hitchRatioMsPerSec),
                unit: "ms/s",
                tint: perf.currentSnapshot.hitchRatioMsPerSec > 10 ? ErrorRed : nil
            )
            metricDivider
            metric(
                "TTFF",
                value: ttffText,
                unit: "ms",
                tint: isSlowFirstFrame ? DuloApricot : nil
            )
        }
    }

    private var statusStrip: some View {
        HStack(spacing: 0) {
            chip(
                "RAM",
                String(format: "%.0f MB", perf.currentSnapshot.memoryFootprintMB)
            )
            chip("CPU", String(format: "%.0f%%", perf.currentSnapshot.cpuUsagePercent))
            chip("DEC", "\(tracker.activeDecoderCount)/2", isWarning: tracker.activeDecoderCount > 2)
        }
    }

    // MARK: Pieces

    private func metric(_ label: String, value: String, unit: String, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 8, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.4))
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint ?? .white.opacity(0.95))
                Text(unit)
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.white.opacity(0.38))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metricDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(width: 0.5, height: 26)
            .padding(.horizontal, 8)
    }

    private func chip(_ label: String, _ value: String, isWarning: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.white.opacity(0.35))
            Text(value)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(isWarning ? ErrorRed : .white.opacity(0.75))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func iconButton(_ symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 20)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: Derived

    private var ttffText: String {
        guard let telemetry = tracker.latestTelemetry, telemetry.ttffMs > 0 else { return "—" }
        return String(format: "%.0f", telemetry.ttffMs)
    }

    private var isSlowFirstFrame: Bool {
        (tracker.latestTelemetry?.ttffMs ?? 0) > 400
    }

    /// Ids are long and the interesting end is the suffix Douyin's own tooling
    /// prints, so show the tail instead of the head.
    private static func shortID(_ id: String) -> String {
        guard id.count > 12 else { return id }
        return "…" + id.suffix(10)
    }

    // MARK: Actions

    private func copy(_ id: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = id
        #endif
        withAnimation(.easeInOut(duration: 0.15)) { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation(.easeInOut(duration: 0.15)) { copied = false }
        }
    }

    private func recordDislike(_ id: String) {
        withAnimation(.easeInOut(duration: 0.15)) { dislikedIds.insert(id) }
        guard let url = URL(string: "\(AppSettings.assetsBaseUrl)/dislike/\(id)") else { return }
        var request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 10)
        request.httpMethod = "POST"
        // The sink's own append is the record of a dislike; it does not need a
        // telemetry event on top (`docs/TELEMETRY.md` §2).
        Task.detached {
            _ = try? await URLSession.shared.data(for: request)
        }
    }
}
