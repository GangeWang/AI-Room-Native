// swift-tools-version: 5.10
import PackageDescription

// Mac builds use CryptoKit and never compile Swift Crypto. Other hosts use the same
// primitives through it; the root Package.resolved pins it and swift-asn1 for them.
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
