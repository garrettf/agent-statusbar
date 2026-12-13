// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentStatusBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AgentStatusBar", targets: ["AgentStatusBar"])
    ],
    targets: [
        .executableTarget(
            name: "AgentStatusBar",
            path: "Sources/AgentStatusBar"
        )
    ]
)
