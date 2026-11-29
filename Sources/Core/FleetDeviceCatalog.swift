import Darwin

enum FleetDeviceCatalog {
    private static let hevcMachines: Set<String> = [
        "iPhone8,1", "iPhone8,2", "iPhone8,4",
        "iPad6,11", "iPad6,12",
    ]

    static let maxHEVCHeight = 1440

    static var allowsHEVC: Bool {
        allowsHEVC(machine: machineIdentifier)
    }

    static func allowsHEVC(machine: String) -> Bool {
        hevcMachines.contains(machine)
    }

    static let machineIdentifier: String = {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafeBytes(of: systemInfo.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }()
}
