// swift-tools-version: 5.10
import PackageDescription

// Swift's Glibc module does not expose statx. The shim is declared on every
// host so the target platform, not the machine running SwiftPM, decides when
// it is linked; its C source compiles to nothing outside Linux.
let package = Package(
    name: "AIROOMFiles",
    platforms: [.macOS(.v14)],
    products: [.library(name: "AIROOMFiles", targets: ["AIROOMFiles"])],
    targets: [
        .target(name: "CFileBirth"),
        .target(name: "AIROOMFiles", dependencies: [
            .target(name: "CFileBirth", condition: .when(platforms: [.linux]))
        ]),
        .testTarget(name: "AIROOMFilesTests", dependencies: ["AIROOMFiles"])
    ]
)
