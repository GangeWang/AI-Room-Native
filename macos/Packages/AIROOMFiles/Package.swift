// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AIROOMFiles",
    platforms: [.macOS(.v14)],
    products: [.library(name: "AIROOMFiles", targets: ["AIROOMFiles"])],
    targets: [
        .target(name: "AIROOMFiles"),
        .testTarget(name: "AIROOMFilesTests", dependencies: ["AIROOMFiles"])
    ]
)
