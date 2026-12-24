#!/bin/bash
# No Apple SDKs or active devices. Stage the real stage and layout sources.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" == 2 && "$1" == --stage ]]; then
    stage="$2"
    mkdir "$stage"
elif [[ "$#" == 0 ]]; then
    stage="$(mktemp -d "${TMPDIR:-/tmp}/airoom-media.XXXXXXXX")"
    trap 'rm -rf -- "$stage"' EXIT
else
    echo "Usage: bash Scripts/test-media.sh [--stage new-directory]" >&2
    exit 2
fi
mkdir -p "$stage/Sources/AIROOMCore" "$stage/Tests/MediaReplayTests"
cp -R Sources/{AIROOMStage,AIROOMIdentity,AIROOMTransport} "$stage/Sources/"
cp Sources/AIROOMCore/{StageServices,LiveStage,LiveStageDirector,LiveStageFeedback,OBSSettings,VTubeStudioLauncher,MediaInspection}.swift "$stage/Sources/AIROOMCore/"
cp Tests/AIROOMCoreTests/PortableMediaTests.swift "$stage/Tests/MediaReplayTests/"
cat > "$stage/Package.swift" <<'SWIFT'
// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MediaReplay", platforms: [.macOS(.v14)],
    targets: [
        .target(name: "AIROOMIdentity"),
        .target(name: "AIROOMTransport"),
        .target(name: "AIROOMStage", dependencies: ["AIROOMIdentity", "AIROOMTransport"]),
        .target(name: "AIROOMCore", dependencies: ["AIROOMIdentity", "AIROOMStage", "AIROOMTransport"]),
        .testTarget(name: "MediaReplayTests", dependencies: ["AIROOMCore"])
    ])
SWIFT
if [[ "$#" == 0 ]]; then
    swift test --package-path "$stage" -j 4
fi
