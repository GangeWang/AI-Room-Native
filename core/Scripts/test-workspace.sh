#!/bin/bash
# Build the production workspace policies and platform operations outside the app.
# --stage creates a source-only package for native SwiftPM on Windows.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" == 2 && "$1" == --stage ]]; then
    stage="$2"
    mkdir "$stage"
elif [[ "$#" == 0 ]]; then
    stage="$(mktemp -d "${TMPDIR:-/tmp}/airoom-workspace.XXXXXXXX")"
    trap 'rm -rf -- "$stage"' EXIT
else
    echo "Usage: bash Scripts/test-workspace.sh [--stage new-directory]" >&2
    exit 2
fi

core="$stage/Sources/AIROOMCore"
mkdir -p "$core" "$stage/Tests/WorkspaceReplayTests"
for package in AIROOMFiles AIROOMCrypto; do
    mkdir "$stage/$package"
    cp -R "Packages/$package/"{Package.swift,Sources,Tests} "$stage/$package/"
done
cp Sources/AIROOMCore/{WorkspaceDirectory,WorkspaceStaging,WorkspaceWriteInputs,WorkspacePaths,InterruptedTaskMerge,DeletionReview,FileLockTable,PrivacyGuard}.swift "$core/"
cp Sources/AIROOMCore/{NoteTemplate,FailureNote,RuntimeNote}.swift "$core/"
cp Sources/AIROOMCore/{ProjectDeletionJournal,StateProtector,DeskWorkspace,DeskWrittenVersions,DeskRecovery,ProjectWriteIdentity,RecoveryIntegrity}.swift "$core/"
cp Tests/AIROOMCoreTests/{WorkspaceReplayTests,TrashReplayTests}.swift "$stage/Tests/WorkspaceReplayTests/"
# The CLI prompt and environment builders are not used by this replay. Any
# unexpected invocation must fail visibly. Use the real SHA-256 for release checks.
cat > "$core/ReplayHost.swift" <<'SWIFT'
import Foundation
import AIROOMCrypto

enum CLIRunOptions { static var promptLimit: Int { fatalError("unexpected prompt") } }
enum ContentHash {
    static func sha256(_ data: Data) -> Data { PlatformSHA256().hash(data) }
    static func sha256Hex(_ data: Data) -> String { hex(sha256(data)) }
    static func sha256Stream() -> any SHA256Stream { PlatformSHA256().makeStream() }
    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}
// Only the fields consumed by the production journals. The full model
// and pre-refactor receipts are checked separately in the Mac tests.
public struct MemberID: Codable, Equatable { let handle: String }
struct ProjectFlow: Codable, Equatable {
    var id: UUID
    var title: String
    var folder: String
    var members: [MemberID]
    var roomID: UUID?
    var paused = false
}
struct TeamRoom: Codable, Equatable {
    var id: UUID
    var title: String
    var projectID: UUID?
}
struct SavedState {
    var rooms: [TeamRoom] = []
    var projectFlows: [ProjectFlow] = []
}
SWIFT
cat > "$stage/Package.swift" <<'SWIFT'
// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "WorkspaceReplay",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "AIROOMFiles"), .package(path: "AIROOMCrypto")],
    targets: [
        .target(name: "AIROOMCore", dependencies: [
            .product(name: "AIROOMFiles", package: "AIROOMFiles"),
            .product(name: "AIROOMCrypto", package: "AIROOMCrypto")
        ]),
        .testTarget(name: "WorkspaceReplayTests", dependencies: ["AIROOMCore"])
    ]
)
SWIFT
if [[ "$#" == 0 ]]; then
    cd "$stage"
    swift test -j 4
fi
