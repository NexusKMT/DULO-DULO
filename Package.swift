import PackageDescription

let package = Package(
    name: "Dulo",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "DuloCore",
            path: "Sources",
            sources: [
                "Data",
                "Feed/ShuffledVideoQueue.swift",
                "Feed/PrewarmPolicy.swift",
                "Player/MediaContentMode.swift",
            ]
        ),
    ]
)
