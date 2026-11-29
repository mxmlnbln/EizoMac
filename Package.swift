// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "EizoMac",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "EizoMac",
            path: "Sources/EizoMac",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("ServiceManagement"),
            ]
        )
    ]
)
