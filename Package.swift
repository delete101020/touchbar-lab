// swift-tools-version: 6.0
//
// touchbar-lab: a monorepo of MacBook Touch Bar experiments.
// One root package; each library/app lives under a custom path.
//
//   Packages/TouchBarKit  - reusable, app-agnostic system-wide Touch Bar helpers
//   Apps/ClaudeStatus     - Claude Code session status + permission answering on the Touch Bar,
//                           plus the clipboard and focus-sounds segments

import PackageDescription

// swift-testing with Command Line Tools only (no Xcode): the framework lives outside the
// default search paths, and CLT ships _Testing_Foundation without a swiftmodule, so skip
// that cross-import overlay. (Run tests via Apps/ClaudeStatus/scripts/test.)
let cltTestingFrameworks = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
let cltTestingSwiftSettings: [SwiftSetting] = [.unsafeFlags([
    "-F", cltTestingFrameworks,
    "-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing",
    "-Xfrontend", "-disable-cross-import-overlays",
])]
let cltTestingLinkerSettings: [LinkerSetting] = [.unsafeFlags([
    "-F", cltTestingFrameworks, "-Xlinker", "-rpath", "-Xlinker", cltTestingFrameworks,
])]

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
        // User config: a JSON file read through typed, clamping accessors (Foundation only).
        .target(
            name: "BarConfig",
            path: "Packages/TouchBarKit/Sources/BarConfig"
        ),
        .target(
            name: "TouchBarKit",
            dependencies: ["TouchBarPrivate", "BarConfig"],
            path: "Packages/TouchBarKit/Sources/TouchBarKit"
        ),

        // MARK: ClaudeStatus

        // Pure logic shared by the app, the hook CLI and the tests (no AppKit).
        .target(
            name: "ClaudeStatusCore",
            dependencies: ["BarConfig"],
            path: "Apps/ClaudeStatus/Sources/ClaudeStatusCore"
        ),
        // Clipboard-history segment logic: history/de-dup/eviction, pins, classification,
        // sensitive-type filtering, previews (Foundation only, no AppKit).
        .target(
            name: "ClipboardCore",
            dependencies: ["BarConfig"],
            path: "Apps/ClaudeStatus/Sources/ClipboardCore"
        ),
        // Focus-sounds segment logic: noise generators, gain ramp/mixer, timer, the
        // (user intent, meeting, Claude) -> gain policy, prefs (Foundation only).
        .target(
            name: "FocusCore",
            dependencies: ["BarConfig"],
            path: "Apps/ClaudeStatus/Sources/FocusCore"
        ),
        // Window-snapping segment logic: target rects per action, AX <-> Cocoa coordinate
        // flip, screen choice, gaps, restore history, settings (Foundation/CoreGraphics only).
        .target(
            name: "WindowCore",
            dependencies: ["BarConfig"],
            path: "Apps/ClaudeStatus/Sources/WindowCore"
        ),
        // Quick-notes and today's-tasks segment logic: note line format, daily file append,
        // recent-notes parsing, task list + day rollover, persistence, settings (Foundation only).
        .target(
            name: "NotesCore",
            dependencies: ["BarConfig"],
            path: "Apps/ClaudeStatus/Sources/NotesCore"
        ),
        // Break / water reminder segment logic: the (time, idle) -> work time / nudges state
        // machine, settings, today's glass count (Foundation only, no timers or system calls).
        .target(
            name: "BreakCore",
            dependencies: ["BarConfig"],
            path: "Apps/ClaudeStatus/Sources/BreakCore"
        ),
        .executableTarget(
            name: "ClaudeStatus",
            dependencies: ["BarConfig", "ClaudeStatusCore", "ClipboardCore", "FocusCore", "TouchBarKit", "WindowCore", "NotesCore", "BreakCore"],
            path: "Apps/ClaudeStatus/Sources/ClaudeStatus"
        ),
        .executableTarget(
            name: "claude-status-hook",
            dependencies: ["ClaudeStatusCore"],
            path: "Apps/ClaudeStatus/Sources/claude-status-hook"
        ),
        .testTarget(
            name: "TouchBarKitTests",
            dependencies: ["TouchBarKit"],
            path: "Packages/TouchBarKit/Tests/TouchBarKitTests",
            swiftSettings: cltTestingSwiftSettings,
            linkerSettings: cltTestingLinkerSettings
        ),
        .testTarget(
            name: "BarConfigTests",
            dependencies: ["BarConfig"],
            path: "Packages/TouchBarKit/Tests/BarConfigTests",
            swiftSettings: cltTestingSwiftSettings,
            linkerSettings: cltTestingLinkerSettings
        ),
        .testTarget(
            name: "ClaudeStatusCoreTests",
            dependencies: ["ClaudeStatusCore", "BarConfig"],
            path: "Apps/ClaudeStatus/Tests/ClaudeStatusCoreTests",
            swiftSettings: cltTestingSwiftSettings,
            linkerSettings: cltTestingLinkerSettings
        ),
        .testTarget(
            name: "ClipboardCoreTests",
            dependencies: ["ClipboardCore", "BarConfig"],
            path: "Apps/ClaudeStatus/Tests/ClipboardCoreTests",
            swiftSettings: cltTestingSwiftSettings,
            linkerSettings: cltTestingLinkerSettings
        ),
        .testTarget(
            name: "FocusCoreTests",
            dependencies: ["FocusCore", "BarConfig"],
            path: "Apps/ClaudeStatus/Tests/FocusCoreTests",
            swiftSettings: cltTestingSwiftSettings,
            linkerSettings: cltTestingLinkerSettings
        ),
        .testTarget(
            name: "WindowCoreTests",
            dependencies: ["WindowCore", "BarConfig"],
            path: "Apps/ClaudeStatus/Tests/WindowCoreTests",
            swiftSettings: cltTestingSwiftSettings,
            linkerSettings: cltTestingLinkerSettings
        ),
        .testTarget(
            name: "NotesCoreTests",
            dependencies: ["NotesCore", "BarConfig"],
            path: "Apps/ClaudeStatus/Tests/NotesCoreTests",
            swiftSettings: cltTestingSwiftSettings,
            linkerSettings: cltTestingLinkerSettings
        ),
        .testTarget(
            name: "BreakCoreTests",
            dependencies: ["BreakCore", "BarConfig"],
            path: "Apps/ClaudeStatus/Tests/BreakCoreTests",
            swiftSettings: cltTestingSwiftSettings,
            linkerSettings: cltTestingLinkerSettings
        ),
    ]
)
