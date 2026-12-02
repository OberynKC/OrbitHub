// swift-tools-version: 6.0
// OrbitHub — Native radial launcher for macOS
// Licensed under GNU General Public License v3.0 or later (GPL-3.0-or-later)

import Foundation
import PackageDescription

// macOS Command Line Tools places Swift Testing macro plugins and runtime libraries in dedicated subdirectories.
// Detecting them dynamically keeps `swift build` / `swift test` working out-of-the-box without full Xcode.app,
// while remaining completely transparent when opened in Xcode.
private let cltTestingMacroPlugin = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
private let cltDeveloperFrameworks = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
private let cltDeveloperUsrLib = "/Library/Developer/CommandLineTools/Library/Developer/usr/lib"
private let isUsingCommandLineTools: Bool = {
    if let devDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], !devDir.isEmpty {
        return devDir.contains("CommandLineTools")
    }
    if let selectedPath = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link") {
        return selectedPath.contains("CommandLineTools")
    }
    if FileManager.default.fileExists(atPath: "/Applications/Xcode.app") {
        return false
    }
    return FileManager.default.fileExists(atPath: cltTestingMacroPlugin)
}()

private var testSwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6)
]
private var testLinkerSettings: [LinkerSetting] = []

if isUsingCommandLineTools {
    testSwiftSettings.append(
        .unsafeFlags([
            "-Xfrontend", "-load-plugin-library",
            "-Xfrontend", cltTestingMacroPlugin,
            "-F", cltDeveloperFrameworks
        ])
    )
    testLinkerSettings.append(
        .unsafeFlags([
            "-F", cltDeveloperFrameworks,
            "-L", cltDeveloperUsrLib,
            "-Xlinker", "-rpath", "-Xlinker", cltDeveloperFrameworks,
            "-Xlinker", "-rpath", "-Xlinker", cltDeveloperUsrLib
        ])
    )
}

let package = Package(
    name: "OrbitHub",
    defaultLocalization: "en",
    platforms: [
        .macOS("14.6")
    ],
    products: [
        .executable(
            name: "OrbitHub",
            targets: ["OrbitHub"]
        )
    ],
    targets: [
        .executableTarget(
            name: "OrbitHub",
            path: "Sources/OrbitHub",
            resources: [
                .process("Resources")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "OrbitHubTests",
            dependencies: ["OrbitHub"],
            path: "Tests/OrbitHubTests",
            swiftSettings: testSwiftSettings,
            linkerSettings: testLinkerSettings
        )
    ]
)
