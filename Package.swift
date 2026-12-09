// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacCommander",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Terminal-Emulator für das eingebettete Terminal (MIT-Lizenz)
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6"),
    ],
    targets: [
        .executableTarget(name: "MacCommander", dependencies: ["SwiftTerm"], path: "Sources/MacCommander"),
        .testTarget(name: "MacCommanderTests", dependencies: ["MacCommander"], path: "Tests/MacCommanderTests")
    ]
)
