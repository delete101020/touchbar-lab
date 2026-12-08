// swift-tools-version: 6.0
//
// touchbar-lab: a monorepo of MacBook Touch Bar experiments.
// One root package; each library/app lives under a custom path.
//
//   Packages/TouchBarKit  - reusable, app-agnostic system-wide Touch Bar helpers
//   Apps/ClaudeStatus     - Claude Code session status + permission answering on the Touch Bar

import PackageDescription

let cltTestingFrameworks = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"

let package = Package(
    name: "touchbar-lab",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TouchBarKit", targets: ["TouchBarKit"]),
        .executable(name: "ClaudeStatus", targets: ["ClaudeStatus"]),
        .executable(name: "claude-status-hook", targets: ["claude-status-hook"]),
    ],
    targets: [
        // MARK: TouchBarKit (reusable)

        // Tiny ObjC shim declaring the private NSTouchBar / DFRFoundation APIs.
        // Every call is guarded at runtime (respondsToSelector / weak-import NULL checks).
        .target(
            name: "TouchBarPrivate",
            path: "Packages/TouchBarKit/Sources/TouchBarPrivate",
            linkerSettings: [
                .linkedFramework("AppKit"),
                // DFRFoundation is a private framework. The CLT SDK ships a .tbd stub under
                // <sdk>/System/Library/PrivateFrameworks; ld prefixes -F paths with -syslibroot.
                // Weak-linked so a missing framework/symbol yields NULL instead of a launch crash.
                .unsafeFlags([
                    "-F/System/Library/PrivateFrameworks",
                    "-Xlinker", "-weak_framework", "-Xlinker", "DFRFoundation",
                ]),
            ]
        ),
        .target(
            name: "TouchBarKit",
            dependencies: ["TouchBarPrivate"],
            path: "Packages/TouchBarKit/Sources/TouchBarKit"
        ),

        // MARK: ClaudeStatus

        // Pure logic shared by the app, the hook CLI and the tests (no AppKit).
        .target(
            name: "ClaudeStatusCore",
            path: "Apps/ClaudeStatus/Sources/ClaudeStatusCore"
        ),
        .executableTarget(
            name: "ClaudeStatus",
            dependencies: ["ClaudeStatusCore", "TouchBarKit"],
            path: "Apps/ClaudeStatus/Sources/ClaudeStatus"
        ),
        .executableTarget(
            name: "claude-status-hook",
            dependencies: ["ClaudeStatusCore"],
            path: "Apps/ClaudeStatus/Sources/claude-status-hook"
        ),
        .testTarget(
            name: "ClaudeStatusCoreTests",
            dependencies: ["ClaudeStatusCore"],
            path: "Apps/ClaudeStatus/Tests/ClaudeStatusCoreTests",
            // swift-testing with Command Line Tools only (no Xcode): the framework lives
            // outside the default search paths, so point the compiler/linker at it.
            swiftSettings: [.unsafeFlags(["-F", cltTestingFrameworks,
                                          "-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing",
                                          // CLT ships _Testing_Foundation without a swiftmodule; skip the overlay.
                                          "-Xfrontend", "-disable-cross-import-overlays"])],
            linkerSettings: [.unsafeFlags(["-F", cltTestingFrameworks,
                                           "-Xlinker", "-rpath", "-Xlinker", cltTestingFrameworks])]
        ),
    ]
)
