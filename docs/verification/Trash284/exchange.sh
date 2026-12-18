#!/bin/bash
# Use two disposable copies of macos, already built with ReceiptExchangeTests.swift.
set -euo pipefail
old="${1:?Path to the built #378 macos copy}"
new="${2:?Path to the built candidate macos copy}"
parent="$(mktemp -d "${TMPDIR:-/tmp}/airoom-14d-exchange.XXXXXXXX")"
trap 'rm -rf -- "$parent"' EXIT
for writer in old new; do
    if [[ "$writer" == old ]]; then from="$old"; to="$new"; else from="$new"; to="$old"; fi
    export AIROOM_RECEIPT_FIXTURE="$parent/airoom-14d-$writer"
    mkdir "$AIROOM_RECEIPT_FIXTURE"
    AIROOM_RECEIPT_ACTION=write swift test --package-path "$from" --skip-build --filter ReceiptExchangeTests
    receipt="$AIROOM_RECEIPT_FIXTURE/.pending-project-281E3360-025C-43DD-A6FA-9E3A9BCFA445"
    shasum -a 256 "$receipt" > "$parent/bytes"
    AIROOM_RECEIPT_ACTION=read swift test --package-path "$to" --skip-build --filter ReceiptExchangeTests
    shasum -a 256 -c "$parent/bytes"
    echo "EXCHANGE_OK writer=$writer"
done
