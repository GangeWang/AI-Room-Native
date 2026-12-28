// swift-tools-version: 5.10
import PackageDescription

// Swift's Glibc module does not expose statx, and WinSDK leaves out the shell's
// COM interfaces. Both shims are declared on every host so the target platform,
// not the machine running SwiftPM, decides when they are linked; their C sources
// compile to nothing elsewhere.
let package = Package(
    name: "AIROOMFiles",
    platforms: [.macOS(.v14)],
    products: [.library(name: "AIROOMFiles", targets: ["AIROOMFiles"])],
    targets: [
        .target(name: "CFileBirth"),
        .target(name: "CWindowsTrash", linkerSettings: [
            .linkedLibrary("ole32", .when(platforms: [.windows])), .linkedLibrary("shell32", .when(platforms: [.windows])),
            .linkedLibrary("uuid", .when(platforms: [.windows]))
        ]),
        .target(name: "AIROOMFiles", dependencies: [
            .target(name: "CFileBirth", condition: .when(platforms: [.linux])),
            .target(name: "CWindowsTrash", condition: .when(platforms: [.windows]))
        ]),
        .testTarget(name: "AIROOMFilesTests", dependencies: ["AIROOMFiles"])
    ]
)
