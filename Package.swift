// swift-tools-version: 6.0
import PackageDescription

// There is no Xcode on this machine, so XCTest and swift-testing are both
// unavailable and a test target cannot build. The checks live in HoursKit's
// SelfCheck.swift instead and are run by the `hours-check` executable.
let package = Package(
    name: "Hours",
    platforms: [.macOS(.v14)],
    targets: [
        // Everything except the entry point.
        .target(
            name: "HoursKit",
            path: "Sources/HoursKit",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Hours",
            dependencies: ["HoursKit"],
            path: "Sources/Hours",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "hours-check",
            dependencies: ["HoursKit"],
            path: "Sources/HoursCheck",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
