// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ScreenPadWorkspace",
    platforms: [.macOS(.v12)],
    products: [
        .executable(name: "ScreenPadWorkspace", targets: ["ScreenPadWorkspace"]),
        .executable(name: "FanControl", targets: ["FanControl"]),
    ],
    targets: [
        .target(name: "WorkspaceCore"),
        .target(
            name: "WorkspaceBridge",
            linkerSettings: [
                .linkedFramework("Carbon"), .linkedFramework("CoreGraphics"), .linkedFramework("IOKit"),
            ]),
        .target(
            name: "PanelRegistry",
            linkerSettings: [
                .linkedFramework("CoreFoundation"), .linkedFramework("CoreGraphics"), .linkedFramework("IOKit"),
            ]),
        .target(name: "FanControls", dependencies: ["WorkspaceCore", "WorkspaceBridge"]),
        .target(
            name: "WorkspaceMac", dependencies: ["WorkspaceCore", "WorkspaceBridge", "PanelRegistry", "FanControls"]),
        .executableTarget(name: "ScreenPadWorkspace", dependencies: ["WorkspaceMac"]),
        .executableTarget(name: "FanControl", dependencies: ["FanControls"]),
    ],
    swiftLanguageVersions: [.v5]
)
