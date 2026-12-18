// swift-tools-version: 5.10
import PackageDescription

// The shared target uses portable packages for hashing and selected file operations.
// Only Mac hosts opt in to system speech, image inspection, PDF and studio startup.
// The host's presentation strings depend on the domain types. Core builds alone.
var targets: [Target] = [
    .target(name: "AIROOMIdentity"),
    .target(name: "AIROOMStage", dependencies: ["AIROOMIdentity", "AIROOMTransport"]),
    .target(name: "AIROOMTransport"),
    .target(name: "AIROOMCommandWire", dependencies: ["AIROOMTransport"]),
    .target(name: "AIROOMProcesses"),
    .target(name: "AIROOMGit"),
    .testTarget(name: "AIROOMExecutionTests", dependencies: ["AIROOMGit", "AIROOMProcesses", "AIROOMTransport", "AIROOMCommandWire"]),
    .target(name: "AIROOMCore", dependencies: [
        "AIROOMIdentity", "AIROOMStage",
        "AIROOMProcesses", "AIROOMGit", "AIROOMTransport", "AIROOMCommandWire",
        .product(name: "AIROOMCrypto", package: "AIROOMCrypto"),
        .product(name: "AIROOMFiles", package: "AIROOMFiles")
    ]),
    .target(name: "AIROOMPresentation", dependencies: ["AIROOMCore"])
]
var products: [Product] = [
    .library(name: "AIROOMCore", targets: ["AIROOMCore"]),
    .library(name: "AIROOMPresentation", targets: ["AIROOMPresentation"])
]
// Existing interface-language and roundtable tests also exercise the host catalog.
var coreTestDependencies: [Target.Dependency] = [
    "AIROOMCore", "AIROOMPresentation", "AIROOMProcesses",
    // The command hub replay injects in-memory connections on Windows.
    .target(name: "AIROOMTransport", condition: .when(platforms: [.windows])),
    .product(name: "AIROOMFiles", package: "AIROOMFiles", condition: .when(platforms: [.windows]))
]

#if os(macOS)
// Only the desktop app and real rendering tests compose runners with PDFKit.
coreTestDependencies += ["AIROOMAppleStage", "AIROOMApplePDF", "AIROOMAppleStorage"]
products += [
    .library(name: "AIROOMAppleStage", targets: ["AIROOMAppleStage"]),
    .library(name: "AIROOMAppleStorage", targets: ["AIROOMAppleStorage"]),
    .library(name: "AIROOMApplePDF", targets: ["AIROOMApplePDF"]),
    .executable(name: "AIROOMNative", targets: ["AIROOMNative"]),
    .executable(name: "airoom-body", targets: ["AIROOMBody"]),
    .executable(name: "airoom-command", targets: ["AIROOMCommand"])
]
targets += [
    .target(name: "AIROOMSpeech", dependencies: ["AIROOMStage", "AIROOMIdentity"]),
    .target(name: "AIROOMAppleStage", dependencies: ["AIROOMCore", "AIROOMStage", "AIROOMSpeech", "AIROOMTransport", "AIROOMProcesses"]),
    .target(name: "AIROOMAppleStorage", dependencies: ["AIROOMCore"]),
    .target(name: "AIROOMApplePDF", dependencies: ["AIROOMCore"]),
    .executableTarget(name: "AIROOMNative", dependencies: ["AIROOMCore", "AIROOMAppleStage", "AIROOMIdentity", "AIROOMPresentation", "AIROOMApplePDF", "AIROOMAppleStorage"], resources: [.process("Resources")]),
    // A member's body during a live show: the MCP server its own agent CLI runs.
    .executableTarget(name: "AIROOMBody", dependencies: ["AIROOMIdentity", "AIROOMStage", "AIROOMSpeech", "AIROOMTransport"]),
    // A command room's tools: the MCP server a commander's or worker's agent CLI runs.
    .executableTarget(name: "AIROOMCommand", dependencies: ["AIROOMCommandWire"]),
    .testTarget(name: "AIROOMNativeTests", dependencies: ["AIROOMNative", "AIROOMAppleStage", "AIROOMCore", "AIROOMPresentation", "AIROOMAppleStorage"])
]
#endif

// Tests open the checked-in samples relative to #filePath. Do not bundle them with the app.
targets.append(.testTarget(name: "AIROOMCoreTests", dependencies: coreTestDependencies,
                           exclude: ["Fixtures"]))

let package = Package(
    name: "AIROOMNative",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: [.package(path: "Packages/AIROOMCrypto"), .package(path: "Packages/AIROOMFiles")],
    targets: targets
)
