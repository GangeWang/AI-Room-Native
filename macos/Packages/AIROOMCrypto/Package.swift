// swift-tools-version: 5.10
import PackageDescription

// Keep the Mac build offline. Other hosts use the same primitives through Swift Crypto.
var packages: [Package.Dependency] = []
var libraries: [Target.Dependency] = []
#if !os(macOS)
packages.append(.package(url: "https://github.com/apple/swift-crypto.git", exact: "3.15.1"))
libraries.append(.product(name: "Crypto", package: "swift-crypto"))
#endif

let package = Package(
    name: "AIROOMCrypto",
    platforms: [.macOS(.v14)],
    products: [.library(name: "AIROOMCrypto", targets: ["AIROOMCrypto"])],
    dependencies: packages,
    targets: [
        .target(name: "AIROOMCrypto", dependencies: libraries),
        .testTarget(name: "AIROOMCryptoTests", dependencies: ["AIROOMCrypto"])
    ]
)
