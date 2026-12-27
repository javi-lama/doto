// swift-tools-version: 6.2
import PackageDescription

// The testing macro plugin is not on the default search path when only the Command Line Tools are installed.
let testingPlugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"

let package = Package(
    name: "doto",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "DotoCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "doto", dependencies: ["DotoCore"]),
        .executableTarget(name: "doto-mcp", dependencies: ["DotoCore"]),
        .testTarget(
            name: "DotoCoreTests",
            dependencies: ["DotoCore"],
            swiftSettings: [.unsafeFlags(["-plugin-path", testingPlugins])]
        ),
    ]
)
