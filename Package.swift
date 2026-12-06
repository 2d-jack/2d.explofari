// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Explofari",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "Explofari",
            path: "Sources/Explofari",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("WebKit"),
                .linkedFramework("FoundationModels"),
                .linkedFramework("AuthenticationServices"),
                .linkedFramework("Security"),
            ]
        )
    ]
)
