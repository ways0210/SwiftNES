// swift-tools-version: 6.0

// Builds the SwiftNES core as a WebAssembly module for the browser frontend
// in `../Web`. It's a separate package so the core's manifest (and the Apple
// frontend that depends on it) stays untouched. Build it with `./build.sh`.

import PackageDescription

let package = Package(
    name: "SwiftNESWasm",
    dependencies: [
        .package(name: "SwiftNES", path: "..")
    ],
    targets: [
        .executableTarget(
            name: "SwiftNESWasm",
            dependencies: [.product(name: "SwiftNES", package: "SwiftNES")],
            linkerSettings: [
                // A reactor exports `_initialize` instead of running `main`,
                // so JavaScript can call into the module for as long as the
                // page lives.
                .unsafeFlags(["-Xclang-linker", "-mexec-model=reactor"])
            ]
        )
    ],
    swiftLanguageModes: [.v6]
)
