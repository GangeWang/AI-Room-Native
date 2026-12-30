#!/bin/bash
# In an isolated copy, retain the complete replay selection, graph and assertions.
# The checked-in final loader check expects a macOS bundled XCTest executable.
set -euo pipefail
test "$(uname -s)" = Linux
original=core/Scripts/test-headless.sh
test -s "$original"
stage=$(mktemp core/Scripts/qa-headless-XXXXXX)
trap 'rm -f -- "$stage"' EXIT
grep -Fq '# SwiftPM can link a package-wide test bundle' "$original"
sed '/^# SwiftPM can link a package-wide test bundle/,$d' "$original" > "$stage"
cat >> "$stage" <<'LINUX'
bin=$(swift build --show-bin-path)
exe="$bin/HeadlessReplayTests-test-runner"
test -x "$exe"
file "$exe" | grep -F ELF
readelf -d "$exe" > links.txt
grep -F NEEDED links.txt
grep -Fq libswiftCore links.txt
if grep -E 'SwiftUI|AppKit|Combine|PDFKit|AVFAudio|AVFoundation|ImageIO|CoreGraphics' links.txt; then
    echo "Unexpected framework"; exit 1
fi
swift test --skip-build -j 5
LINUX
bash "$stage"
