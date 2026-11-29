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
                "Player/MediaContentMode.swift",
            ]
        ),
    ]
)
