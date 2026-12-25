// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacPulse",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MacPulse", targets: ["MacPulse"]),
        .executable(name: "macpulse-smc", targets: ["MacPulseSMC"])
    ],
    targets: [
        .executableTarget(
            name: "MacPulse",
            path: "Sources/MacPulse",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("SystemConfiguration")
            ]
        ),
        .executableTarget(
            name: "MacPulseSMC",
            path: "Sources/MacPulseSMC",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .testTarget(
            name: "MacPulseTests",
            dependencies: ["MacPulse", "MacPulseSMC"],
            path: "Tests/MacPulseTests"
        )
    ]
)
