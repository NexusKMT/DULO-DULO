import AVFoundation
import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

struct ProbeClip: Identifiable {
    let id: String
    let title: String
    let fileName: String
    let codec: String
    let profile: String
    let width: Int
    let height: Int
    let fps: Int
    let bitRate: Int64
    let bitDepth: Int
    let quality: String
    let format: String
    let source: String

    var url: URL? {
        Bundle.main.url(forResource: fileName, withExtension: "mp4")
            ?? Bundle.main.url(forResource: fileName, withExtension: "mp4", subdirectory: "Resources")
    }

    var detail: String {
        let mbps = Double(bitRate) / 1_000_000
        return "\(width)×\(height) · \(codec.uppercased()) \(profile) · \(fps)fps · \(String(format: "%.1f", mbps)) Mbps · \(bitDepth)-bit · \(quality) · \(format)"
    }

    static let all: [ProbeClip] = [
        ProbeClip(
            id: "up-540p30-h264-adaptlow",
            title: "Upstream 540p H.264 30 · low",
            fileName: "up_540p30_h264_adaptlow",
            codec: "h264",
            profile: "High",
            width: 576,
            height: 1024,
            fps: 30,
            bitRate: 1_036_554,
            bitDepth: 8,
            quality: "adapt_low",
            format: "mp4",
            source: "upstream:7712283809382747446"
        ),
        ProbeClip(
            id: "up-720p30-h264-low",
            title: "Upstream 720p H.264 30 · low",
            fileName: "up_720p30_h264_low",
            codec: "h264",
            profile: "High",
            width: 720,
            height: 1280,
            fps: 30,
            bitRate: 1_821_022,
            bitDepth: 8,
            quality: "low",
            format: "mp4",
            source: "upstream:7712283809382747446"
        ),
        ProbeClip(
            id: "up-1080p30-h264",
            title: "Upstream 1080p H.264 30 · normal",
            fileName: "up_1080p30_h264",
            codec: "h264",
            profile: "High",
            width: 1080,
            height: 1920,
            fps: 30,
            bitRate: 2_587_163,
            bitDepth: 8,
            quality: "normal",
            format: "mp4",
            source: "upstream:7712283809382747446"
        ),
        ProbeClip(
            id: "up-1080p30-hevc",
            title: "Upstream 1080p HEVC 30 · normal",
            fileName: "up_1080p30_hevc",
            codec: "hevc",
            profile: "Main",
            width: 1080,
            height: 1920,
            fps: 30,
            bitRate: 1_727_843,
            bitDepth: 8,
            quality: "normal",
            format: "mp4",
            source: "upstream:7712283809382747446"
        ),
        ProbeClip(
            id: "up-720p60-h264",
            title: "Upstream 720p H.264 60 · normal",
            fileName: "up_720p60_h264",
            codec: "h264",
            profile: "High",
            width: 720,
            height: 1280,
            fps: 60,
            bitRate: 5_126_045,
            bitDepth: 8,
            quality: "normal",
            format: "mp4",
            source: "upstream:7707955852087573386"
        ),
        ProbeClip(
            id: "up-1080p60-h264",
            title: "Upstream 1080p H.264 60 · normal",
            fileName: "up_1080p60_h264",
            codec: "h264",
            profile: "High",
            width: 1080,
            height: 1920,
            fps: 60,
            bitRate: 8_254_871,
            bitDepth: 8,
            quality: "normal",
            format: "mp4",
            source: "upstream:7707955852087573386"
        ),
        ProbeClip(
            id: "up-1440p60-hevc",
            title: "Upstream 1440p HEVC 60 · adapt_lowest",
            fileName: "up_1440p60_hevc",
            codec: "hevc",
            profile: "Main",
            width: 1440,
            height: 2560,
            fps: 60,
            bitRate: 2_844_248,
            bitDepth: 8,
            quality: "adapt_lowest",
            format: "mp4",
            source: "upstream:7712283809382747446"
        ),
        ProbeClip(
            id: "up-4k60-hevc",
            title: "Upstream 4K HEVC 60 · adapt_lowest",
            fileName: "up_4k60_hevc",
            codec: "hevc",
            profile: "Main",
            width: 2160,
            height: 3840,
            fps: 60,
            bitRate: 4_988_906,
            bitDepth: 8,
            quality: "adapt_lowest",
            format: "mp4",
            source: "upstream:7712283809382747446"
        ),
        ProbeClip(
            id: "synth-1440p30-hevc10",
            title: "Synthetic 1440p HEVC 10-bit 30",
            fileName: "hevc_1440p30_10bit",
            codec: "hevc",
            profile: "Main10",
            width: 2560,
            height: 1440,
            fps: 30,
            bitRate: 3_037_189,
            bitDepth: 10,
            quality: "synthetic",
            format: "mp4",
            source: "synthetic:testsrc2"
        ),
    ]
}

enum ProbeMode: String, CaseIterable, Identifiable {
    case active
    case prewarm
    case held

    var id: String { rawValue }

    var title: String {
        switch self {
        case .active: return "All playing"
        case .prewarm: return "Active + first-frame prewarm"
        case .held: return "Held paused"
        }
    }
}

struct ProbeRow: Identifiable {
    let id: Int
    var status: String
    var frames: Int
    var fps: Double
    var ready: Bool
    var error: String?
}

@MainActor
final class ProbeRunner: ObservableObject {
    @Published var selectedClipID = "up-1080p30-h264"
    @Published var playerCount = 3
    @Published var mode: ProbeMode = .active
    @Published private(set) var rows: [ProbeRow] = []
    @Published private(set) var isRunning = false
    @Published private(set) var summary = "Ready"

    private var players: [AVPlayer] = []
    private var outputs: [AVPlayerItemVideoOutput] = []
    private var observations: [NSKeyValueObservation] = []
    private var loopObservers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var runID = ""
    private var startedAt = Date()
    private var lastSampleAt = Date()
    private var lastTelemetryAt = Date()
    private var lastFrames: [Int] = []

    var selectedClip: ProbeClip? {
        ProbeClip.all.first { $0.id == selectedClipID }
    }

    func start() {
        guard !isRunning else { return }
        guard let clip = selectedClip, let url = clip.url else {
            summary = "Missing bundled clip"
            return
        }

        runID = UUID().uuidString
        startedAt = Date()
        lastSampleAt = startedAt
        lastTelemetryAt = startedAt
        rows = (0..<playerCount).map {
            ProbeRow(id: $0, status: "waiting", frames: 0, fps: 0, ready: false, error: nil)
        }
        lastFrames = Array(repeating: 0, count: playerCount)
        summary = "Running \(playerCount)× \(clip.title) · \(mode.title)"

        for index in 0..<playerCount {
            let item = AVPlayerItem(asset: AVURLAsset(url: url))
            item.preferredForwardBufferDuration = 2.0
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ])
            item.add(output)
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            player.actionAtItemEnd = .none
            players.append(player)
            outputs.append(output)
            observations.append(item.observe(\.status, options: [.new, .initial]) { [weak self] item, _ in
                guard item.status == .failed else { return }
                Task { @MainActor [weak self] in
                    self?.handleFailure(index: index, error: item.error)
                }
            })
            loopObservers.append(NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self, weak player] _ in
                Task { @MainActor [weak self, weak player] in
                    self?.rewind(player: player, index: index)
                }
            })
        }

        switch mode {
        case .active:
            for player in players {
                player.playImmediately(atRate: 1.0)
            }
        case .prewarm:
            for (index, player) in players.enumerated() {
                player.playImmediately(atRate: 1.0)
                if index == 0 { continue }
                rows[index].status = "prewarming"
            }
        case .held:
            for player in players {
                player.pause()
            }
        }

        isRunning = true
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sample()
            }
        }
        ProbeTelemetry.shared.emit(baseEvent("start").merging([
            "clip": clip.id,
            "codec": clip.codec,
            "profile": clip.profile,
            "width": clip.width,
            "height": clip.height,
            "fps": clip.fps,
            "bitrate": clip.bitRate,
            "bit_depth": clip.bitDepth,
            "quality": clip.quality,
            "format": clip.format,
            "source": clip.source,
            "sample_hz": 60,
            "n": playerCount,
            "mode": mode.rawValue,
        ]) { _, new in new })
    }

    func stop() {
        guard isRunning else { return }
        finish(reason: "manual")
    }

    private func finish(reason: String) {
        timer?.invalidate()
        timer = nil
        isRunning = false
        sample()
        let event = baseEvent("stop").merging([
            "reason": reason,
            "elapsed": Date().timeIntervalSince(startedAt),
            "rows": rows.map(rowEvent),
        ]) { _, new in new }
        ProbeTelemetry.shared.emit(event)
        summary = "Stopped: \(reason)"
        for player in players {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        for observation in observations {
            observation.invalidate()
        }
        for observer in loopObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        players.removeAll()
        outputs.removeAll()
        observations.removeAll()
        loopObservers.removeAll()
    }

    private func rewind(player: AVPlayer?, index: Int) {
        guard isRunning, let player, index < players.count else { return }
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        if mode == .active || index == 0 {
            player.playImmediately(atRate: 1.0)
        }
    }

    private func sample() {
        guard isRunning, !players.isEmpty else { return }
        let now = Date()
        let delta = now.timeIntervalSince(lastSampleAt)
        var updated = rows

        for index in players.indices {
            let player = players[index]
            let output = outputs[index]
            let itemTime = player.currentTime()
            var frameCount = updated[index].frames
            if output.hasNewPixelBuffer(forItemTime: itemTime),
               output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) != nil {
                frameCount += 1
            }
            updated[index].frames = frameCount
            if let item = player.currentItem {
                updated[index].status = statusString(item.status)
            }
            if frameCount > 0 {
                updated[index].ready = true
            }
            if mode == .prewarm, index > 0, updated[index].ready, player.rate != 0 {
                player.pause()
                player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }

        if delta > 0 {
            for index in updated.indices {
                updated[index].fps = Double(updated[index].frames - lastFrames[index]) / delta
            }
        }
        rows = updated

        if now.timeIntervalSince(lastTelemetryAt) >= 1.0 {
            lastTelemetryAt = now
            lastFrames = updated.map(\.frames)
            lastSampleAt = now
            let event = baseEvent("sample").merging([
                "elapsed": now.timeIntervalSince(startedAt),
                "memory_mb": memoryFootprintMB(),
                "thermal": ProcessInfo.processInfo.thermalState.rawValue,
                "rows": rows.map(rowEvent),
            ]) { _, new in new }
            ProbeTelemetry.shared.emit(event)
        }
    }

    private func handleFailure(index: Int, error: Error?) {
        let text = error.map(describe) ?? "unknown"
        guard rows.indices.contains(index) else { return }
        rows[index].error = text
        rows[index].status = "failed"
        ProbeTelemetry.shared.emit(baseEvent("error").merging([
            "index": index,
            "error": text,
        ]) { _, new in new })
        finish(reason: "item failed")
    }

    private func rowEvent(_ row: ProbeRow) -> [String: Any] {
        var event: [String: Any] = [
            "index": row.id,
            "status": row.status,
            "frames": row.frames,
            "fps": row.fps,
            "ready": row.ready,
        ]
        if let error = row.error {
            event["error"] = error
        }
        return event
    }

    private func baseEvent(_ event: String) -> [String: Any] {
        [
            "run_id": runID,
            "event": event,
            "device": UIDevice.current.model,
            "machine": machineIdentifier(),
            "ios": UIDevice.current.systemVersion,
            "ts": Date().timeIntervalSince1970,
        ]
    }

    private func machineIdentifier() -> String {
        var system = utsname()
        guard uname(&system) == 0 else { return "unknown" }
        return withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 256) {
                String(cString: $0)
            }
        }
    }

    private func statusString(_ status: AVPlayerItem.Status) -> String {
        switch status {
        case .unknown: return "unknown"
        case .readyToPlay: return "ready"
        case .failed: return "failed"
        @unknown default: return "unknown"
        }
    }

    private func describe(_ error: Error) -> String {
        let ns = error as NSError
        var parts = ["\(ns.domain):\(ns.code)", ns.localizedDescription]
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("\(underlying.domain):\(underlying.code)")
        }
        return parts.joined(separator: " | ")
    }

    private func memoryFootprintMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / 1024 / 1024
    }
}
