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
    let width: Int
    let height: Int
    let fps: Int

    var url: URL? {
        Bundle.main.url(forResource: fileName, withExtension: "mp4")
            ?? Bundle.main.url(forResource: fileName, withExtension: "mp4", subdirectory: "Resources")
    }

    static let all: [ProbeClip] = [
        ProbeClip(
            id: "h264-1080",
            title: "H.264 1080p30",
            fileName: "h264_1080p30",
            codec: "h264",
            width: 1920,
            height: 1080,
            fps: 30
        ),
        ProbeClip(
            id: "hevc-1080-10",
            title: "HEVC 10-bit 1080p30",
            fileName: "hevc_1080p30_10bit",
            codec: "hevc",
            width: 1920,
            height: 1080,
            fps: 30
        ),
        ProbeClip(
            id: "hevc-1440-10",
            title: "HEVC 10-bit 1440p30",
            fileName: "hevc_1440p30_10bit",
            codec: "hevc",
            width: 2560,
            height: 1440,
            fps: 30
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
    @Published var selectedClipID = "hevc-1440-10"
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
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sample()
            }
        }
        ProbeTelemetry.shared.emit(baseEvent("start").merging([
            "clip": clip.id,
            "codec": clip.codec,
            "width": clip.width,
            "height": clip.height,
            "fps": clip.fps,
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
