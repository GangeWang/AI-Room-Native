#!/bin/bash
# macOS only. Exchange interrupted on-disk transactions with the pre-14B implementation.
set -euo pipefail
cd "$(dirname "$0")/../../.."
base=6ea99b6e5f855b0f4ede73699a83d4530f052d6b
tmp="$(mktemp -d "${TMPDIR:-/tmp}/airoom-compat.XXXXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT
git show "$base:macos/Sources/AIROOMCore/MaterialTransaction.swift" >"$tmp/Old.swift"
git show "$base:macos/Sources/AIROOMCore/LocalState.swift" |
    sed -n '/^struct AttachmentRollbackError: Error {/,/^}/p' >"$tmp/Error.swift"
cat >"$tmp/main.swift" <<'SWIFT'
import Foundation

let args = CommandLine.arguments
let root = URL(fileURLWithPath: args[1], isDirectory: true)
let encrypted = args[2] == "encrypted"
let committed = args[3] == "after"
let files = FileManager.default
let tx = MaterialTransaction(root: root)
let id = UUID(uuidString: "45E78910-2216-405B-81AF-DA473AE1E1A1")!
let relative = "attachments/\(id).aesgcm"
let filename = encrypted ? "state.aesgcm" : "state.json"
let bytes = Data([0, 255, 1])
try tx.locked {
    if args[4] == "prepare" {
        let stage = try tx.begin(ids: [id], encrypted: encrypted)
        try files.createDirectory(at: stage.appendingPathComponent("attachments"), withIntermediateDirectories: false)
        try bytes.write(to: stage.appendingPathComponent(relative))
        try Data([1]).write(to: stage.appendingPathComponent(filename))
        try tx.install(id, from: stage)
        if committed {
            try files.moveItem(at: stage.appendingPathComponent(filename), to: root.appendingPathComponent(filename))
        }
        return
    }
    precondition(files.fileExists(atPath: root.appendingPathComponent(relative).path))
    try tx.recover()
    try tx.recover()
    let listing = try files.contentsOfDirectory(atPath: root.path)
    precondition(!listing.contains { $0.hasPrefix(".material-") })
    precondition(listing.contains(filename) == committed)
    let link = root.appendingPathComponent(relative)
    precondition(files.fileExists(atPath: link.path) == committed)
    if committed {
        let saved = try Data(contentsOf: link)
        precondition(saved == bytes)
    }
}
SWIFT
swiftc "$tmp/Old.swift" "$tmp/Error.swift" "$tmp/main.swift" -o "$tmp/old"
swiftc -module-name AIROOMFiles -emit-module -emit-module-path "$tmp/AIROOMFiles.swiftmodule" \
    -whole-module-optimization -emit-object macos/Packages/AIROOMFiles/Sources/AIROOMFiles/*.swift -o "$tmp/Files.o"
swiftc -I "$tmp" "$tmp/Files.o" macos/Sources/AIROOMCore/MaterialTransaction.swift "$tmp/main.swift" -o "$tmp/new"
for writer in old new; do
    if [[ "$writer" == old ]]; then reader=new; else reader=old; fi
    for format in encrypted legacy; do
        for point in before after; do
            root="$tmp/$writer-$format-$point"
            mkdir -p "$root/attachments"
            "$tmp/$writer" "$root" "$format" "$point" prepare
            "$tmp/$reader" "$root" "$format" "$point" recover
            echo "PASS $writer -> $reader / $format / $point"
        done
    done
done
