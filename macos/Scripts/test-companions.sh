#!/bin/bash
# Compile the same companion entry points without the app, full Core, speech,
# PDF, process runner or Git. Production body opts in to speech in Package.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "${TMPDIR:-/tmp}/airoom-companions.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
mkdir "$stage/Sources"
cp -R ../core/Sources/{AIROOMTransport,AIROOMIdentity,AIROOMStage,AIROOMCommandWire} Sources/{AIROOMCommand,AIROOMBody} "$stage/Sources/"
cd "$stage"
cat > Package.swift <<'SWIFT'
// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "Companions", platforms: [.macOS(.v14)],
    products: [
        .executable(name: "airoom-command", targets: ["AIROOMCommand"]),
        .executable(name: "airoom-body", targets: ["AIROOMBody"])
    ],
    targets: [
        .target(name: "AIROOMIdentity"),
        .target(name: "AIROOMTransport"),
        .target(name: "AIROOMStage", dependencies: ["AIROOMIdentity", "AIROOMTransport"]),
        .target(name: "AIROOMCommandWire", dependencies: ["AIROOMTransport"]),
        .executableTarget(name: "AIROOMCommand", dependencies: ["AIROOMCommandWire"]),
        .executableTarget(name: "AIROOMBody", dependencies: ["AIROOMIdentity", "AIROOMStage", "AIROOMTransport"])
    ])
SWIFT
configuration="${1:-debug}"
for tool in airoom-command airoom-body; do
    swift build -j 4 -c "$configuration" --product "$tool"
    otool -L ".build/$configuration/$tool" > "$tool.links"
    grep -q 'libSystem' "$tool.links"
    if grep -E '/(AppKit|SwiftUI|PDFKit|AVFoundation|AVFAudio|Speech)\.framework/' "$tool.links"; then
        echo "$tool unexpectedly depends on an app or media framework" >&2
        exit 1
    fi
    echo "$tool standalone $configuration passed"
done
