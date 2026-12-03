import Darwin

/// 机型相关的播放上限。
///
/// 1440p60 实测只有 A9 及以上能稳住。iOS 15 上能装本 App 的非 A9 设备只有两台：
/// iPad Air 2（A8X，iPad5,3 / iPad5,4）和 iPad mini 4（A8，iPad5,1 / iPad5,2）；
/// 这两档都没有 HEVC 硬解，候选里必须排掉 is_h265 的档位。
enum FleetDeviceCatalog {
    struct PlaybackCap {
        let maxResolution: Int
        let maxFrameRate: Int
        let allowsHEVC: Bool
    }

    /// A9 及以上：维持现状。
    static let a9OrNewer = PlaybackCap(maxResolution: 1440, maxFrameRate: 60, allowsHEVC: true)
    /// A8X：1080p60 H.264（探针套件里 1080p60 单路 / 三路与 1080p60 长稳都跑在这台上）。
    static let a8x = PlaybackCap(maxResolution: 1080, maxFrameRate: 60, allowsHEVC: false)
    /// A8：1080p30 H.264（iPad mini 4 的长稳只到 1080p30，1080p60 未进测试矩阵）。
    static let a8 = PlaybackCap(maxResolution: 1080, maxFrameRate: 30, allowsHEVC: false)

    static var current: PlaybackCap { cap(for: machine) }

    static func cap(for machine: String) -> PlaybackCap {
        switch machine {
        case "iPad5,3", "iPad5,4":
            return a8x
        case "iPad5,1", "iPad5,2":
            return a8
        default:
            return a9OrNewer
        }
    }

    static var machine: String {
        var system = utsname()
        guard uname(&system) == 0 else { return "unknown" }
        return withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 256) {
                String(cString: $0)
            }
        }
    }
}
