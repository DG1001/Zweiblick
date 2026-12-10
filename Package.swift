// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Zweiblick",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Terminal-Emulator für das eingebettete Terminal (MIT-Lizenz)
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6"),
    ],
    targets: [
        .executableTarget(name: "Zweiblick", dependencies: ["SwiftTerm"], path: "Sources/Zweiblick",
                         // highlight.js für die Code-Vorschau (BSD-3-Clause)
                         resources: [.copy("Resources/hljs")]),
        .testTarget(name: "ZweiblickTests", dependencies: ["Zweiblick"], path: "Tests/ZweiblickTests")
    ]
)
