import PackageDescription

let package = Package(
    name: "Dulo",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "DuloCore",
            path: "Sources",
            sources: [
                "Core",
                "Features/Feed/FeedState.swift",
                "Features/Feed/Playback/PlayerSurface.swift",
            ]
        ),
    ]
)
