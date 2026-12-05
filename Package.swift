// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BarTuck",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "BarTuck", targets: ["BarTuck"])
    ],
    targets: [
        .executableTarget(
            name: "BarTuck",
            path: ".",
            exclude: ["script", "dist", ".codex", "AGENTS.md", "Resources", "_icon-backup-20261205"]
        )
    ]
)
