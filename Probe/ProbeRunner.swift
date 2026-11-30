import AVFoundation
import Combine
import Darwin
import Foundation
import os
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
            id: "synth-4k30-hevc",
            title: "4K HEVC 30 · 5 Mbps · control",
            fileName: "up_4k30_hevc",
            codec: "hevc",
            profile: "Main",
            width: 2160,
            height: 3840,
            fps: 30,
            bitRate: 5_016_134,
            bitDepth: 8,
            quality: "synthetic",
            format: "mp4",
            source: "synthetic:up_4k60_hevc@30"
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
    var timeControl: String = "unknown"
    var waitingReason: String = ""
    var bufferEmpty: Bool = false
    var likelyToKeepUp: Bool = true
}

@MainActor
final class ProbeRunner: ObservableObject {
    @Published var selectedClipID = "up-1080p30-h264"
    @Published var playerCount = 3
    @Published var mode: ProbeMode = .active
    @Published private(set) var rows: [ProbeRow] = []
    @Published private(set) var isRunning = false
    @Published private(set) var summary = "Ready"
    @Published private(set) var taskRuns: [ProbeTaskRun] = []
    @Published private(set) var isSuiteRunning = false
    @Published private(set) var suiteStatus = "Ready"
    @Published private(set) var currentTaskProgress = 0.0
    @Published private(set) var currentTaskRemaining: TimeInterval = 0
    @Published private(set) var cooldownRemaining: TimeInterval = 0

    private var players: [AVPlayer] = []
    private var outputs: [AVPlayerItemVideoOutput] = []
    private var observations: [NSKeyValueObservation] = []
    private var loopObservers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var runID = ""
    private var startedAt = Date()
    private var lastSampleAt = Date()
    private var lastTelemetryAt = Date()
    private var lastUIAt = Date.distantPast
    private var lastFrames: [Int] = []
    private var frameCounts: [Int] = []
    private var suiteID = ""
    private var suiteActive = false
    private var currentTaskIndex: Int?
    private var taskEndAt: Date?
    private var cooldownTask: Task<Void, Never>?

    var preset: ProbePreset { ProbePreset.current }
    var deviceName: String { ProbeDevice.name }

    var currentTaskRun: ProbeTaskRun? {
        guard let currentTaskIndex, taskRuns.indices.contains(currentTaskIndex) else { return nil }
        return taskRuns[currentTaskIndex]
    }

    var doneTaskCount: Int {
        taskRuns.filter { $0.state == .done }.count
    }

    var failedTaskCount: Int {
        taskRuns.filter { $0.state == .failed }.count
    }

    var selectedClip: ProbeClip? {
        ProbeClip.all.first { $0.id == selectedClipID }
    }

    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        taskRuns = preset.tasks.map { ProbeTaskRun(task: $0, state: .pending) }
    }

    func startPreset() {
        guard !isSuiteRunning, !isRunning else { return }
        let preset = self.preset
        guard !preset.tasks.isEmpty else { return }

        suiteID = UUID().uuidString
        suiteActive = true
        isSuiteRunning = true
        currentTaskIndex = nil
        taskEndAt = nil
        cooldownTask?.cancel()
        cooldownTask = nil
        currentTaskProgress = 0
        currentTaskRemaining = 0
        cooldownRemaining = 0
        taskRuns = preset.tasks.map { ProbeTaskRun(task: $0, state: .pending) }
        suiteStatus = "准备运行 \(preset.tasks.count) 项任务"
        UIApplication.shared.isIdleTimerDisabled = true
        ProbeTelemetry.shared.emit(suiteEvent("suite_start").merging([
            "preset_id": preset.id,
            "preset_name": preset.name,
            "task_count": preset.tasks.count,
            "planned_seconds": preset.estimatedSeconds,
            "planned_minutes": preset.estimatedMinutes,
        ]) { _, new in new })
        runTask(at: 0)
    }

    func stopSuite() {
        guard isSuiteRunning || isRunning else { return }
        suiteActive = false
        isSuiteRunning = false
        cooldownTask?.cancel()
        cooldownTask = nil
        cooldownRemaining = 0
        UIApplication.shared.isIdleTimerDisabled = false
        if isRunning {
            finish(reason: "suite-cancelled")
        } else if let currentTaskIndex {
            setTaskState(.cancelled, at: currentTaskIndex)
        }
        currentTaskIndex = nil
        cancelRemaining()
        suiteStatus = "预设已停止"
        ProbeTelemetry.shared.emit(suiteEvent("suite_stop").merging([
            "reason": "cancelled",
            "done": doneTaskCount,
            "failed": failedTaskCount,
            "task_count": taskRuns.count,
        ]) { _, new in new })
    }

    private func runTask(at index: Int) {
        guard suiteActive, isSuiteRunning, !isRunning, taskRuns.indices.contains(index) else { return }
        let task = taskRuns[index].task
        currentTaskIndex = index
        taskRuns[index].state = .running
        selectedClipID = task.clipID
        playerCount = task.players
        mode = task.mode
        currentTaskProgress = 0
        currentTaskRemaining = task.duration
        cooldownRemaining = 0
        suiteStatus = "任务 \(index + 1)/\(taskRuns.count) · \(task.title)"
        taskEndAt = Date().addingTimeInterval(task.duration)

        guard startRun(task: task, index: index) else {
            taskEndAt = nil
            setTaskState(.failed, at: index)
            currentTaskIndex = nil
            scheduleNext(after: index, task: task)
            return
        }
    }

    private func startRun(task: ProbeTask?, index: Int?) -> Bool {
        guard !isRunning else { return false }
        guard let clip = selectedClip, let url = clip.url else {
            summary = "Missing bundled clip"
            ProbeTelemetry.shared.emit(baseEvent("error").merging([
                "error": "missing bundled clip",
                "task_id": task?.id ?? "",
            ]) { _, new in new })
            return false
        }

        runID = UUID().uuidString
        startedAt = Date()
        lastSampleAt = startedAt
        lastTelemetryAt = startedAt
        lastUIAt = startedAt
        rows = (0..<playerCount).map {
            ProbeRow(id: $0, status: "waiting", frames: 0, fps: 0, ready: false, error: nil)
        }
        lastFrames = Array(repeating: 0, count: playerCount)
        frameCounts = Array(repeating: 0, count: playerCount)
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

        var event = baseEvent("start").merging([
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
        ]) { _, new in new }
        if let task, let index {
            event["task_id"] = task.id
            event["task_title"] = task.title
            event["task_index"] = index
            event["task_count"] = taskRuns.count
            event["planned_seconds"] = task.duration
            event["warmup_seconds"] = task.warmup
        }
        ProbeTelemetry.shared.emit(event)
        return true
    }

    private func finish(reason: String) {
        guard isRunning else { return }
        let now = Date()
        let elapsed = now.timeIntervalSince(startedAt)
        let index = currentTaskIndex
        let task = index.flatMap { taskRuns.indices.contains($0) ? taskRuns[$0].task : nil }
        let wasSuiteActive = suiteActive && isSuiteRunning

        timer?.invalidate()
        timer = nil
        isRunning = false

        var event = baseEvent("stop").merging([
            "reason": reason,
            "elapsed": elapsed,
            "rows": rows.map(rowEvent),
        ]) { _, new in new }
        if let task, let index {
            event["task_id"] = task.id
            event["task_index"] = index
            event["planned_seconds"] = task.duration
            event["task_completed"] = reason == "task-complete"
        }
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
        taskEndAt = nil
        currentTaskProgress = 0
        currentTaskRemaining = 0
        currentTaskIndex = nil

        guard let index, let task else { return }
        if wasSuiteActive {
            setTaskState(reason == "task-complete" ? .done : .failed, at: index)
            scheduleNext(after: index, task: task)
        } else {
            setTaskState(.cancelled, at: index)
        }
    }

    private func scheduleNext(after index: Int, task: ProbeTask) {
        guard suiteActive, isSuiteRunning else { return }
        let next = index + 1
        guard next < taskRuns.count else {
            completeSuite()
            return
        }
        let wait = max(0, task.cooldown)
        cooldownRemaining = wait
        suiteStatus = "冷却 \(Int(ceil(wait)))s · 下一项 \(taskRuns[next].task.title)"
        if wait <= 0 {
            cooldownRemaining = 0
            runTask(at: next)
            return
        }
        cooldownTask?.cancel()
        cooldownTask = Task { @MainActor [weak self] in
            let start = Date()
            while !Task.isCancelled {
                guard let self, self.suiteActive, self.isSuiteRunning else { return }
                let remaining = wait - Date().timeIntervalSince(start)
                if remaining <= 0 { break }
                self.cooldownRemaining = remaining
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            guard !Task.isCancelled, let self, self.suiteActive, self.isSuiteRunning else { return }
            self.cooldownRemaining = 0
            self.cooldownTask = nil
            self.runTask(at: next)
        }
    }

    private func completeSuite() {
        guard isSuiteRunning else { return }
        suiteActive = false
        isSuiteRunning = false
        cooldownRemaining = 0
        UIApplication.shared.isIdleTimerDisabled = false
        let done = doneTaskCount
        let failed = failedTaskCount
        suiteStatus = "预设完成 · \(done)/\(taskRuns.count) 完成 · \(failed) 失败"
        ProbeTelemetry.shared.emit(suiteEvent("suite_stop").merging([
            "reason": "complete",
            "done": done,
            "failed": failed,
            "task_count": taskRuns.count,
        ]) { _, new in new })
    }

    private func cancelRemaining() {
        for index in taskRuns.indices {
            switch taskRuns[index].state {
            case .pending, .running, .cooling:
                taskRuns[index].state = .cancelled
            case .done, .failed, .cancelled:
                break
            }
        }
    }

    private func setTaskState(_ state: ProbeTaskState, at index: Int) {
        guard taskRuns.indices.contains(index) else { return }
        taskRuns[index].state = state
    }

    private func suiteEvent(_ event: String) -> [String: Any] {
        var value = baseEvent(event)
        value["run_id"] = suiteID
        value["suite_id"] = suiteID
        value["preset_id"] = preset.id
        value["preset_name"] = preset.name
        value["device_model"] = deviceName
        return value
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
        let elapsed = now.timeIntervalSince(startedAt)
        let delta = now.timeIntervalSince(lastSampleAt)
        let task = currentTaskIndex.flatMap { taskRuns.indices.contains($0) ? taskRuns[$0].task : nil }
        var updated = rows

        for index in players.indices {
            let player = players[index]
            let output = outputs[index]
            let itemTime = player.currentTime()
            var frameCount = frameCounts[index]
            if output.hasNewPixelBuffer(forItemTime: itemTime),
               output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) != nil {
                frameCount += 1
            }
            frameCounts[index] = frameCount
            updated[index].frames = frameCount
            updated[index].timeControl = timeControlString(player.timeControlStatus)
            updated[index].waitingReason = player.reasonForWaitingToPlay.map { String(describing: $0) } ?? ""
            if let item = player.currentItem {
                updated[index].status = statusString(item.status)
                updated[index].bufferEmpty = item.isPlaybackBufferEmpty
                updated[index].likelyToKeepUp = item.isPlaybackLikelyToKeepUp
            }
            if frameCount > 0 {
                updated[index].ready = true
            }
            if mode == .prewarm, index > 0, updated[index].ready, player.rate != 0 {
                player.pause()
                player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                updated[index].status = "prewarmed"
            }
        }

        if delta > 0 {
            for index in updated.indices {
                updated[index].fps = Double(frameCounts[index] - lastFrames[index]) / delta
            }
        }

        let shouldPublish = now.timeIntervalSince(lastUIAt) >= 0.1
        if shouldPublish {
            rows = updated
            lastUIAt = now
            if let task {
                currentTaskProgress = min(1, max(0, elapsed / task.duration))
                currentTaskRemaining = max(0, task.duration - elapsed)
            }
        }

        if now.timeIntervalSince(lastTelemetryAt) >= 1.0 {
            lastTelemetryAt = now
            lastFrames = frameCounts
            lastSampleAt = now
            let memory = memoryMetrics()
            var event = baseEvent("sample").merging([
                "elapsed": elapsed,
                "memory_mb": memory.resident,
                "resident_mb": memory.resident,
                "footprint_mb": memory.footprint,
                "available_mb": availableMemoryMB(),
                "thermal": ProcessInfo.processInfo.thermalState.rawValue,
                "rows": updated.map(rowEvent),
            ]) { _, new in new }
            if let task, let currentTaskIndex {
                event["task_id"] = task.id
                event["task_index"] = currentTaskIndex
                event["task_elapsed"] = elapsed
                event["task_remaining"] = max(0, task.duration - elapsed)
                event["phase"] = elapsed < task.warmup ? "warmup" : "measure"
            }
            ProbeTelemetry.shared.emit(event)
        }

        if let taskEndAt, now >= taskEndAt {
            finish(reason: "task-complete")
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
            "time_control": row.timeControl,
            "waiting_reason": row.waitingReason,
            "buffer_empty": row.bufferEmpty,
            "likely_keep_up": row.likelyToKeepUp,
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
            "device_model": deviceName,
            "machine": ProbeDevice.machine,
            "ios": UIDevice.current.systemVersion,
            "suite_id": suiteID,
            "low_power": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "battery": Double(UIDevice.current.batteryLevel),
            "battery_state": Int(UIDevice.current.batteryState.rawValue),
            "ts": Date().timeIntervalSince1970,
        ]
    }

    private func timeControlString(_ status: AVPlayer.TimeControlStatus) -> String {
        switch status {
        case .paused: return "paused"
        case .waitingToPlayAtSpecifiedRate: return "waiting"
        case .playing: return "playing"
        @unknown default: return "unknown"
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

    private func memoryMetrics() -> (resident: Double, footprint: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (
            Double(info.resident_size) / 1024 / 1024,
            Double(info.phys_footprint) / 1024 / 1024
        )
    }

    private func availableMemoryMB() -> Double {
        Double(os_proc_available_memory()) / 1024 / 1024
    }
}
