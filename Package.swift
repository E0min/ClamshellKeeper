// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "ClamshellKeeper",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "ClamshellKeeper", targets: ["ClamshellKeeper"]),
        .executable(name: "ClamshellKeeperWatchdog", targets: ["ClamshellKeeperWatchdog"])
    ],
    targets: [
        .target(name: "ClamshellKeeperCore"),
        .executableTarget(
            name: "ClamshellKeeper",
            dependencies: ["ClamshellKeeperCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .executableTarget(
            name: "ClamshellKeeperWatchdog",
            dependencies: ["ClamshellKeeperCore"]
        ),
        .testTarget(
            name: "ClamshellKeeperCoreTests",
            dependencies: ["ClamshellKeeperCore"]
        )
    ]
)
