import Darwin

/// 播放能力白名单：集合里的机型实测能跑 1440p60（含 HEVC）。
/// 命中 → 1440p60 + HEVC；不命中 → 1080p30，且只选 H.264。
///
/// 只维护这一个集合：不建否定清单、不按机型写例外分支、不在注释里点名被拒机型。
/// 新机型先进测试矩阵，测出来能跑再进集合；集合就是全部语义。
enum FleetDeviceCatalog {
    private static let highCapability: Set<String> = [
        "iPhone8,1", "iPhone8,2", "iPhone8,4",
        "iPad6,11", "iPad6,12",
    ]

    private static let whitelistedResolution = 1440
    private static let whitelistedFrameRate = 60
    private static let conservativeResolution = 1080
    private static let conservativeFrameRate = 30

    static var allowsHEVC: Bool { highCapability.contains(machine) }

    static var maxVideoResolution: Int {
        allowsHEVC ? whitelistedResolution : conservativeResolution
    }

    static var maxVideoFrameRate: Int {
        allowsHEVC ? whitelistedFrameRate : conservativeFrameRate
    }

    static var machine: String {
        var system = utsname()
        guard uname(&system) == 0 else { return "" }
        return withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 256) {
                String(cString: $0)
            }
        }
    }
}
