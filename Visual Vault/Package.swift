// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VisualVault",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "VisualVault", targets: ["VisualVaultApp"])],
    targets: [
        .executableTarget(
            name: "VisualVaultApp",
            path: "Sources/VisualVaultApp",
            resources: [.copy("Resources")],
            linkerSettings: [
                .linkedFramework("AppKit"), .linkedFramework("WebKit"),
                .linkedFramework("Vision"), .linkedFramework("Security")
            ]
        )
    ]
)
