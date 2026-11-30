import Darwin
import Foundation

enum ProbeDevice {
    static var machine: String {
        var system = utsname()
        guard uname(&system) == 0 else { return "unknown" }
        return withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 256) {
                String(cString: $0)
            }
        }
    }

    static var name: String {
        switch machine {
        case "iPhone8,1": return "iPhone 6s"
        case "iPhone8,2": return "iPhone 6s Plus"
        case "iPhone8,4": return "iPhone SE (第 1 代)"
        case "iPad6,11": return "iPad (第 5 代, 2017)"
        case "iPad6,12": return "iPad (第 5 代, 2017, 蜂窝版)"
        case "iPad5,3": return "iPad Air 2"
        case "iPad5,4": return "iPad Air 2 (蜂窝版)"
        case "iPad5,1": return "iPad mini 4"
        case "iPad5,2": return "iPad mini 4 (蜂窝版)"
        default: return "未识别设备 (\(machine))"
        }
    }
}

struct ProbeTask: Identifiable {
    let id: String
    let title: String
    let clipID: String
    let players: Int
    let mode: ProbeMode
    let warmup: TimeInterval
    let duration: TimeInterval
    let cooldown: TimeInterval

    var detail: String {
        let modeName: String
        switch mode {
        case .active: modeName = "active"
        case .prewarm: modeName = "prewarm"
        case .held: modeName = "held"
        }
        return "\(players)× · \(Int(duration))s · \(modeName)"
    }
}

enum ProbeTaskState: String {
    case pending
    case running
    case cooling
    case done
    case failed
    case cancelled

    var title: String {
        switch self {
        case .pending: return "等待"
        case .running: return "运行中"
        case .cooling: return "冷却"
        case .done: return "完成"
        case .failed: return "失败"
        case .cancelled: return "取消"
        }
    }
}

struct ProbeTaskRun: Identifiable {
    let task: ProbeTask
    var state: ProbeTaskState

    var id: String { task.id }
}

struct ProbePreset: Identifiable {
    let id: String
    let name: String
    let tasks: [ProbeTask]

    var estimatedSeconds: TimeInterval {
        tasks.reduce(0) { $0 + $1.duration + $1.cooldown }
    }

    var estimatedMinutes: Int {
        max(1, Int(ceil(estimatedSeconds / 60)))
    }

    static let iphoneA9 = ProbePreset(
        id: "iphone-a9",
        name: "A9 iPhone 全量",
        tasks: [
            t("baseline", "基线 · 3× 1080p30 H.264", "up-1080p30-h264", 3, .active, 60),
            t("1080p60-1", "单路 · 1080p60 H.264", "up-1080p60-h264", 1, .active, 60),
            t("1080p60-3", "三路 · 1080p60 H.264", "up-1080p60-h264", 3, .active, 120),
            t("1440p60-1", "单路 · 1440p60 HEVC", "up-1440p60-hevc", 1, .active, 60),
            t("1440p60-2", "双路 · 1440p60 HEVC", "up-1440p60-hevc", 2, .active, 120),
            t("1440p60-3", "三路 · 1440p60 HEVC", "up-1440p60-hevc", 3, .active, 120),
            t("4k30-1", "单路 · 4K30 HEVC 对照", "synth-4k30-hevc", 1, .active, 60, cooldown: 10),
            t("4k30-3", "三路 · 4K30 HEVC 对照", "synth-4k30-hevc", 3, .active, 120, cooldown: 10),
            t("4k60-1", "单路 · 4K60 HEVC", "up-4k60-hevc", 1, .active, 60, cooldown: 10),
            t("10bit-1440-3", "三路 · 1440p30 10-bit", "synth-1440p30-hevc10", 3, .active, 60),
            t("1440p60-prewarm", "预取 · 1440p60 双路", "up-1440p60-hevc", 2, .prewarm, 60),
            t("1440p60-held", "占位 · 1440p60 双路", "up-1440p60-hevc", 2, .held, 60),
            t("soak", "长稳 · 1440p60 双路", "up-1440p60-hevc", 2, .active, 600, cooldown: 0),
        ]
    )

    static let ipadA9 = ProbePreset(
        id: "ipad-a9",
        name: "iPad (第 5 代) 全量",
        tasks: [
            t("baseline", "基线 · 3× 1080p30 H.264", "up-1080p30-h264", 3, .active, 60),
            t("1080p60-1", "单路 · 1080p60 H.264", "up-1080p60-h264", 1, .active, 60),
            t("1080p60-3", "三路 · 1080p60 H.264", "up-1080p60-h264", 3, .active, 120),
            t("720p60-3", "三路 · 720p60 采样对照", "up-720p60-h264", 3, .active, 60),
            t("1440p60-1", "单路 · 1440p60 HEVC", "up-1440p60-hevc", 1, .active, 60),
            t("1440p60-2", "双路 · 1440p60 HEVC", "up-1440p60-hevc", 2, .active, 120),
            t("1440p60-3", "三路 · 1440p60 HEVC", "up-1440p60-hevc", 3, .active, 120),
            t("4k30-1", "单路 · 4K30 HEVC 对照", "synth-4k30-hevc", 1, .active, 60, cooldown: 10),
            t("4k30-3", "三路 · 4K30 HEVC 对照", "synth-4k30-hevc", 3, .active, 120, cooldown: 10),
            t("4k60-1", "单路 · 4K60 HEVC", "up-4k60-hevc", 1, .active, 60, cooldown: 10),
            t("10bit-1440-3", "三路 · 1440p30 10-bit", "synth-1440p30-hevc10", 3, .active, 60),
            t("1440p60-prewarm", "预取 · 1440p60 双路", "up-1440p60-hevc", 2, .prewarm, 60),
            t("1440p60-held", "占位 · 1440p60 双路", "up-1440p60-hevc", 2, .held, 60),
            t("soak", "长稳 · 1440p60 双路", "up-1440p60-hevc", 2, .active, 600, cooldown: 0),
        ]
    )

    static let ipadAir2 = ProbePreset(
        id: "ipad-air2",
        name: "iPad Air 2 全量",
        tasks: [
            t("baseline", "基线 · 3× 1080p30 H.264", "up-1080p30-h264", 3, .active, 60),
            t("1080p60-1", "单路 · 1080p60 H.264", "up-1080p60-h264", 1, .active, 60),
            t("1080p60-3", "三路 · 1080p60 H.264", "up-1080p60-h264", 3, .active, 120),
            t("720p60-1", "单路 · 720p60 采样对照", "up-720p60-h264", 1, .active, 60),
            t("1440p60-1", "单路 · 1440p60 HEVC", "up-1440p60-hevc", 1, .active, 60),
            t("1440p60-3", "三路 · 1440p60 HEVC", "up-1440p60-hevc", 3, .active, 60),
            t("4k30-1", "单路 · 4K30 HEVC 对照", "synth-4k30-hevc", 1, .active, 60, cooldown: 10),
            t("4k60-1", "单路 · 4K60 HEVC", "up-4k60-hevc", 1, .active, 60, cooldown: 10),
            t("10bit-1440-1", "单路 · 1440p30 10-bit", "synth-1440p30-hevc10", 1, .active, 60),
            t("soak", "长稳 · 1080p60 单路", "up-1080p60-h264", 1, .active, 300, cooldown: 0),
        ]
    )

    static let ipadMini4 = ProbePreset(
        id: "ipad-mini4",
        name: "iPad mini 4 全量",
        tasks: [
            t("1080p30-1", "单路 · 1080p30 H.264", "up-1080p30-h264", 1, .active, 60),
            t("1080p30-3", "三路 · 1080p30 H.264", "up-1080p30-h264", 3, .active, 60),
            t("720p60-1", "单路 · 720p60 H.264", "up-720p60-h264", 1, .active, 60),
            t("1440p60-1", "单路 · 1440p60 HEVC", "up-1440p60-hevc", 1, .active, 60),
            t("4k30-1", "单路 · 4K30 HEVC 对照", "synth-4k30-hevc", 1, .active, 60, cooldown: 10),
            t("4k60-1", "单路 · 4K60 HEVC", "up-4k60-hevc", 1, .active, 60, cooldown: 10),
            t("10bit-1440-1", "单路 · 1440p30 10-bit", "synth-1440p30-hevc10", 1, .active, 60),
            t("soak", "长稳 · 1080p30 单路", "up-1080p30-h264", 1, .active, 300, cooldown: 0),
        ]
    )

    static let generic = ProbePreset(
        id: "generic",
        name: "通用兜底",
        tasks: [
            t("baseline", "基线 · 3× 1080p30 H.264", "up-1080p30-h264", 3, .active, 60),
            t("1080p60-1", "单路 · 1080p60 H.264", "up-1080p60-h264", 1, .active, 60),
            t("1440p60-1", "单路 · 1440p60 HEVC", "up-1440p60-hevc", 1, .active, 60),
            t("4k30-1", "单路 · 4K30 HEVC 对照", "synth-4k30-hevc", 1, .active, 60, cooldown: 10),
            t("4k60-1", "单路 · 4K60 HEVC", "up-4k60-hevc", 1, .active, 60, cooldown: 10),
            t("10bit-1440-1", "单路 · 1440p30 10-bit", "synth-1440p30-hevc10", 1, .active, 60),
            t("soak", "长稳 · 1080p30 三路", "up-1080p30-h264", 3, .active, 300, cooldown: 0),
        ]
    )

    static let all = [iphoneA9, ipadA9, ipadAir2, ipadMini4, generic]

    static var current: ProbePreset {
        forMachine(ProbeDevice.machine)
    }

    static func forMachine(_ machine: String) -> ProbePreset {
        switch machine {
        case "iPhone8,1", "iPhone8,2", "iPhone8,4":
            return iphoneA9
        case "iPad6,11", "iPad6,12":
            return ipadA9
        case "iPad5,3", "iPad5,4":
            return ipadAir2
        case "iPad5,1", "iPad5,2":
            return ipadMini4
        default:
            return generic
        }
    }

    private static func t(
        _ id: String,
        _ title: String,
        _ clipID: String,
        _ players: Int,
        _ mode: ProbeMode,
        _ duration: TimeInterval,
        warmup: TimeInterval = 10,
        cooldown: TimeInterval = 5
    ) -> ProbeTask {
        ProbeTask(
            id: id,
            title: title,
            clipID: clipID,
            players: players,
            mode: mode,
            warmup: warmup,
            duration: duration,
            cooldown: cooldown
        )
    }
}
