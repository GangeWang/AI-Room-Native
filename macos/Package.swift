// swift-tools-version: 5.10
import PackageDescription

// Only Apple platforms are supported for now. AIROOMCore reaches hashing, speech and
// picked-file access through PlatformServices.swift; another platform needs its own
// implementations there before the core builds (see the #error checks in that file).
let baseTargets: [Target] = [
    .target(name: "AIROOMCore"),
    .target(name: "AIROOMApplePDF", dependencies: ["AIROOMCore"]),
    .testTarget(name: "AIROOMCoreTests", dependencies: ["AIROOMCore", "AIROOMApplePDF"])
]
#if os(macOS)
let products: [Product] = [
    .library(name: "AIROOMCore", targets: ["AIROOMCore"]),
    .library(name: "AIROOMApplePDF", targets: ["AIROOMApplePDF"]),
    .executable(name: "AIROOMNative", targets: ["AIROOMNative"]),
    .executable(name: "airoom-body", targets: ["AIROOMBody"]),
    .executable(name: "airoom-command", targets: ["AIROOMCommand"])
]
let targets = baseTargets + [
    .executableTarget(name: "AIROOMNative", dependencies: ["AIROOMCore", "AIROOMApplePDF"], resources: [.process("Resources")]),
    // A member's body during a live show: the MCP server its own agent CLI runs.
    .executableTarget(name: "AIROOMBody", dependencies: ["AIROOMCore"]),
    // A command room's tools: the MCP server a commander's or worker's agent CLI runs.
    .executableTarget(name: "AIROOMCommand", dependencies: ["AIROOMCore"]),
    .testTarget(name: "AIROOMNativeTests", dependencies: ["AIROOMNative", "AIROOMCore"])
]
#else
let products: [Product] = [.library(name: "AIROOMCore", targets: ["AIROOMCore"])]
let targets = baseTargets
#endif

let package = Package(
    name: "AIROOMNative",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
