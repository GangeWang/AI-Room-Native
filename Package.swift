// swift-tools-version: 5.10
import PackageDescription

// The shared target uses portable packages for hashing and selected file operations.
// Platform adapters supply speech, image inspection, PDF and studio startup.
// The host's presentation strings depend on the domain types. Core builds alone.
// One package for every host: shared targets live in core/, those of one system in macos/ and windows/,
// and the core as a program of its own in cli/.

// Windows starts Git through the same process code as the CLIs. Not a `.when` condition:
// SwiftPM on Mac and Linux then leaves AIROOMProcesses out of the tests that link both.
#if os(Windows)
let gitDependencies: [Target.Dependency] = ["AIROOMProcesses"]
#else
let gitDependencies: [Target.Dependency] = []
#endif

var cxxStandard: CXXLanguageStandard? = nil
var targets: [Target] = [
    .target(name: "AIROOMIdentity", path: "core/Sources/AIROOMIdentity"),
    .target(name: "AIROOMStage", dependencies: ["AIROOMIdentity", "AIROOMTransport"], path: "core/Sources/AIROOMStage"),
    .target(name: "AIROOMTransport", path: "core/Sources/AIROOMTransport"),
    .target(name: "AIROOMCommandWire", dependencies: ["AIROOMTransport"], path: "core/Sources/AIROOMCommandWire"),
    .target(name: "AIROOMProcesses", path: "core/Sources/AIROOMProcesses"),
    .target(name: "AIROOMGit", dependencies: gitDependencies, path: "core/Sources/AIROOMGit"),
    .testTarget(name: "AIROOMExecutionTests", dependencies: ["AIROOMGit", "AIROOMProcesses", "AIROOMTransport", "AIROOMCommandWire"], path: "core/Tests/AIROOMExecutionTests"),
    .target(name: "AIROOMCore", dependencies: [
        "AIROOMIdentity", "AIROOMStage",
        "AIROOMProcesses", "AIROOMGit", "AIROOMTransport", "AIROOMCommandWire",
        .product(name: "AIROOMCrypto", package: "AIROOMCrypto"),
        .product(name: "AIROOMFiles", package: "AIROOMFiles")
    ], path: "core/Sources/AIROOMCore"),
    .target(name: "AIROOMPresentation", dependencies: ["AIROOMCore"], path: "core/Sources/AIROOMPresentation"),
    // Words for what Core reports. It reads Core's package-level notes, so it is not a product;
    // AIROOMPresentation keeps to Core's public API and can be built outside this package.
    .target(name: "AIROOMWording", dependencies: ["AIROOMCore", "AIROOMPresentation"], path: "core/Sources/AIROOMWording")
]
var products: [Product] = [
    .library(name: "AIROOMCore", targets: ["AIROOMCore"]),
    .library(name: "AIROOMPresentation", targets: ["AIROOMPresentation"])
]
#if os(Windows)
// C++/WinRT's asynchronous APIs use standard coroutines with Clang.
cxxStandard = .cxx20
// Tests describe a CLI as a shell script. Windows starts it through this program.
targets.append(.executableTarget(name: "TestProgramLauncher", path: "core/Tests/TestProgramLauncher"))
products += [
    .library(name: "AIROOMWindowsStorage", targets: ["AIROOMWindowsStorage"]),
    .executable(name: "airoom-host", targets: ["airoom-host"]),
    .executable(name: "airoom-body", targets: ["AIROOMBody"]),
    .executable(name: "airoom-command", targets: ["airoom-command"])
]
targets += [
    // The same MCP protocol and show logic on both platforms. Speech and
    // the standard handles are provided by the respective operating system.
    .executableTarget(name: "AIROOMBody", dependencies: ["AIROOMIdentity", "AIROOMStage", "AIROOMWindowsSpeech", "AIROOMTransport", "AIROOMWindowsTransport"], path: "macos/Sources/AIROOMBody"),
    .target(name: "CWindowsStudio", path: "windows/Sources/CWindowsStudio",
            linkerSettings: [.linkedLibrary("gdiplus"), .linkedLibrary("ole32")]),
    .target(name: "AIROOMWindowsStage", dependencies: ["AIROOMCore", "AIROOMStage", "AIROOMTransport",
            "AIROOMWindowsTransport", "AIROOMWindowsSpeech", "CWindowsStudio", .product(name: "AIROOMFiles", package: "AIROOMFiles")],
            path: "windows/Sources/AIROOMWindowsStage", linkerSettings: [.linkedLibrary("ws2_32"), .linkedLibrary("advapi32")]),
    .target(name: "CWindowsSpeech", path: "windows/Sources/CWindowsSpeech",
            linkerSettings: [.linkedLibrary("windowsapp"), .linkedLibrary("winmm")]),
    .target(name: "AIROOMWindowsSpeech", dependencies: ["AIROOMStage", "AIROOMIdentity", "CWindowsSpeech"], path: "windows/Sources/AIROOMWindowsSpeech"),
    .target(name: "AIROOMWindowsTransport", dependencies: ["AIROOMTransport", "CWindowsWebSocket"], path: "windows/Sources/AIROOMWindowsTransport"),
    .target(name: "CWindowsWebSocket", path: "windows/Sources/CWindowsWebSocket", linkerSettings: [.linkedLibrary("winhttp")]),
    .target(name: "AIROOMWindowsStorage", dependencies: ["AIROOMCore", .product(name: "AIROOMCrypto", package: "AIROOMCrypto")],
            path: "windows/Sources/AIROOMWindowsStorage",
            linkerSettings: [.linkedLibrary("crypt32"), .linkedLibrary("bcrypt")]),
    .target(name: "CWindowsPDF", path: "windows/Sources/CWindowsPDF", linkerSettings: [.linkedLibrary("windowsapp")]),
    .target(name: "AIROOMWindowsPDF", dependencies: ["AIROOMCore", "CWindowsPDF"], path: "windows/Sources/AIROOMWindowsPDF"),
    .testTarget(name: "AIROOMWindowsTests", dependencies: ["AIROOMWindowsStorage", "AIROOMCore", "AIROOMStage", "AIROOMTransport", "AIROOMWindowsTransport", "AIROOMWindowsSpeech", "AIROOMWindowsStage", "AIROOMIdentity", .product(name: "AIROOMFiles", package: "AIROOMFiles")],
                path: "windows/Tests/AIROOMWindowsTests", exclude: ["Fixtures"],
                linkerSettings: [.linkedLibrary("bcrypt"), .linkedLibrary("ws2_32")]),
    .executableTarget(name: "airoom-host", dependencies: ["AIROOMHostKit", "AIROOMCore", "AIROOMWindowsStorage", "AIROOMWindowsPDF",
                                                        "AIROOMWindowsStage", "AIROOMWindowsSpeech"], path: "cli/Sources/airoom-host"),
    // A command room's tools, as on the Mac. It has to lie beside airoom-host.exe.
    .executableTarget(name: "airoom-command", dependencies: ["AIROOMCommandWire"], path: "windows/Sources/AIROOMCommand")
]
#endif
var hostDependencies: [Target.Dependency] = ["AIROOMCore", "AIROOMIdentity", "AIROOMPresentation", "AIROOMWording"]
#if os(Windows)
hostDependencies.append(.product(name: "AIROOMFiles", package: "AIROOMFiles"))
#endif
targets += [
    .target(name: "AIROOMHostKit", dependencies: hostDependencies, path: "cli/Sources/AIROOMHostKit"),
    .testTarget(name: "AIROOMHostTests", dependencies: ["AIROOMHostKit", "AIROOMCore", "AIROOMIdentity", "AIROOMCommandWire", "AIROOMGit"], path: "cli/Tests/AIROOMHostTests")
]
// Existing interface-language and roundtable tests also exercise the host catalog.
var coreTestDependencies: [Target.Dependency] = [
    "AIROOMCore", "AIROOMPresentation", "AIROOMProcesses",
    // The command hub replay injects in-memory connections on Windows.
    .target(name: "AIROOMTransport", condition: .when(platforms: [.windows])),
    .product(name: "AIROOMFiles", package: "AIROOMFiles", condition: .when(platforms: [.windows]))
]

#if os(Windows)
coreTestDependencies += ["TestProgramLauncher", "AIROOMWindowsStorage", "AIROOMWindowsPDF"]
#endif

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
    .target(name: "AIROOMSpeech", dependencies: ["AIROOMStage", "AIROOMIdentity"], path: "macos/Sources/AIROOMSpeech"),
    .target(name: "AIROOMAppleStage", dependencies: ["AIROOMCore", "AIROOMStage", "AIROOMSpeech", "AIROOMTransport", "AIROOMProcesses"], path: "macos/Sources/AIROOMAppleStage"),
    .target(name: "AIROOMAppleStorage", dependencies: ["AIROOMCore"], path: "macos/Sources/AIROOMAppleStorage"),
    .target(name: "AIROOMApplePDF", dependencies: ["AIROOMCore"], path: "macos/Sources/AIROOMApplePDF"),
    .executableTarget(name: "AIROOMNative", dependencies: ["AIROOMCore", "AIROOMAppleStage", "AIROOMIdentity", "AIROOMPresentation", "AIROOMWording", "AIROOMApplePDF", "AIROOMAppleStorage"], path: "macos/Sources/AIROOMNative", resources: [.process("Resources")]),
    // A member's body during a live show: the MCP server its own agent CLI runs.
    .executableTarget(name: "AIROOMBody", dependencies: ["AIROOMIdentity", "AIROOMStage", "AIROOMSpeech", "AIROOMTransport"], path: "macos/Sources/AIROOMBody"),
    // A command room's tools: the MCP server a commander's or worker's agent CLI runs.
    .executableTarget(name: "AIROOMCommand", dependencies: ["AIROOMCommandWire"], path: "macos/Sources/AIROOMCommand"),
    .testTarget(name: "AIROOMNativeTests", dependencies: ["AIROOMNative", "AIROOMAppleStage", "AIROOMCore", "AIROOMPresentation", "AIROOMWording", "AIROOMAppleStorage"], path: "macos/Tests/AIROOMNativeTests")
]
#endif

// Tests open the checked-in samples relative to #filePath. Do not bundle them with the app.
targets.append(.testTarget(name: "AIROOMCoreTests", dependencies: coreTestDependencies, path: "core/Tests/AIROOMCoreTests",
                           exclude: ["Fixtures"]))

let package = Package(
    name: "AIROOMNative",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: [.package(path: "core/Packages/AIROOMCrypto"), .package(path: "core/Packages/AIROOMFiles")],
    targets: targets,
    cxxLanguageStandard: cxxStandard
)
