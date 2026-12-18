// swift-tools-version: 5.10
import PackageDescription

var dependencies: [Target.Dependency] = []
var targets: [Target] = []
#if os(Linux)
// Swift's Glibc module does not expose statx. Keep this shim off other hosts.
targets.append(.target(name: "CFileBirth"))
dependencies.append("CFileBirth")
#endif
targets.append(.target(name: "AIROOMFiles", dependencies: dependencies))
targets.append(.testTarget(name: "AIROOMFilesTests", dependencies: ["AIROOMFiles"]))

let package = Package(
    name: "AIROOMFiles",
    platforms: [.macOS(.v14)],
    products: [.library(name: "AIROOMFiles", targets: ["AIROOMFiles"])],
    targets: targets
)
