#!/bin/bash
# Portable execution adapters without AIROOMCore's remaining media dependencies.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" == 2 && "$1" == --stage ]]; then
    stage="$2"
    mkdir "$stage"
elif [[ "$#" == 0 ]]; then
    stage="$(mktemp -d "${TMPDIR:-/tmp}/airoom-execution.XXXXXXXX")"
    trap 'rm -rf -- "$stage"' EXIT
else
    echo "Usage: bash Scripts/test-execution.sh [--stage new-directory]" >&2
    exit 2
fi
mkdir "$stage/Sources" "$stage/Tests"
cp -R Sources/{AIROOMProcesses,AIROOMGit,AIROOMTransport,AIROOMCommandWire} "$stage/Sources/"
cp -R Tests/AIROOMExecutionTests "$stage/Tests/"
cat > "$stage/Package.swift" <<'SWIFT'
// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ExecutionReplay", platforms: [.macOS(.v14)],
    targets: [
        .target(name: "AIROOMProcesses"),
        .target(name: "AIROOMGit"),
        .target(name: "AIROOMTransport"),
        .target(name: "AIROOMCommandWire", dependencies: ["AIROOMTransport"]),
        .testTarget(name: "AIROOMExecutionTests", dependencies: ["AIROOMGit", "AIROOMProcesses", "AIROOMTransport", "AIROOMCommandWire"])
    ])
SWIFT
if [[ "$#" == 0 ]]; then
    swift test --package-path "$stage" -j 4
fi
