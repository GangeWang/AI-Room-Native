#!/bin/bash
# Stage only the production transaction, its platform package and the tests.
# --stage creates a new source-only directory for native Windows SwiftPM.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" == 2 && "$1" == --stage ]]; then
    stage="$2"
    mkdir "$stage"
elif [[ "$#" == 0 ]]; then
    stage="$(mktemp -d "${TMPDIR:-/tmp}/airoom-material.XXXXXXXX")"
    trap 'rm -rf -- "$stage"' EXIT
else
    echo "Usage: bash Scripts/test-material.sh [--stage new-directory]" >&2
    exit 2
fi
mkdir -p "$stage/AIROOMFiles" "$stage/Sources/AIROOMCore" "$stage/Sources/MaterialLockCheck" "$stage/Tests/MaterialReplayTests"
cp -R Packages/AIROOMFiles/{Package.swift,Sources,Tests} "$stage/AIROOMFiles/"
for target in AIROOMCore MaterialLockCheck; do
    cp Sources/AIROOMCore/MaterialTransaction.swift "$stage/Sources/$target/"
done
cp Tests/MaterialReplay/main.swift "$stage/Sources/MaterialLockCheck/"
cp Tests/AIROOMCoreTests/MaterialTransactionTests.swift "$stage/Tests/MaterialReplayTests/"
cat > "$stage/Package.swift" <<'SWIFT'
// swift-tools-version: 5.10
import PackageDescription

let files = Target.Dependency.product(name: "AIROOMFiles", package: "AIROOMFiles")
let package = Package(
    name: "MaterialReplay",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "AIROOMFiles")],
    targets: [
        .target(name: "AIROOMCore", dependencies: [files]),
        .testTarget(name: "MaterialReplayTests", dependencies: ["AIROOMCore"]),
        .executableTarget(name: "MaterialLockCheck", dependencies: [files])
    ]
)
SWIFT
if [[ "$#" == 0 ]]; then
    cd "$stage"
    swift test
    swift run MaterialLockCheck
fi
