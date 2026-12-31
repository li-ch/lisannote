// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "lisannote",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "LisannoteCore", targets: ["LisannoteCore"]),
        .executable(name: "lisannote", targets: ["LisannoteApp"])
    ],
    targets: [
        .target(
            name: "LisannoteCore",
            dependencies: [],
            path: "Sources/LisannoteCore"
        ),
        .executableTarget(
            name: "LisannoteApp",
            dependencies: ["LisannoteCore"],
            path: "Sources/LisannoteApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("PDFKit"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "lisannote-test",
            dependencies: ["LisannoteCore"],
            path: "Tests/LisannoteCoreTests"
        )
    ]
)
