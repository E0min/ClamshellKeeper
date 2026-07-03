// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "ClamshellKeeper",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "ClamshellKeeper", targets: ["ClamshellKeeper"])
    ],
    targets: [
        .executableTarget(
            name: "ClamshellKeeper",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications")
            ]
        )
    ]
)
