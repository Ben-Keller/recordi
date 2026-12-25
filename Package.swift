// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Recordi",
    platforms: [.macOS("14.2")],
    products: [.executable(name: "Recordi", targets: ["Recordi"])],
    targets: [
        .target(name: "CCaptureBuffer", path: "app/CaptureBuffer", publicHeadersPath: "include"),
        .target(
            name: "CSpeexDSP",
            path: "vendor/SpeexDSP",
            exclude: ["COPYING", "UPSTREAM.txt"],
            publicHeadersPath: "include",
            cSettings: [
                .define("FLOATING_POINT"), .define("USE_SMALLFT"),
                .define("EXPORT", to: ""), .headerSearchPath("src")
            ]
        ),
        .target(name: "RecordiCore", dependencies: ["CSpeexDSP", "CCaptureBuffer"], path: "app/Core"),
        .executableTarget(name: "Recordi", dependencies: ["RecordiCore", "CCaptureBuffer"], path: "app/Recordi"),
        .executableTarget(name: "RecordiTests", dependencies: ["RecordiCore", "CCaptureBuffer"], path: "tests", exclude: ["fixtures"])
    ]
)
