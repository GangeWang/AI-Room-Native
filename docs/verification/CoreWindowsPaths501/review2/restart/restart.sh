#!/bin/bash
set -euo pipefail
for mode in before after; do
    export AIROOM_513_CASE="$(uuidgen)"
    code=0
    AIROOM_513_STAGE="$mode" xcrun xctest -XCTest AIROOMCoreTests.RestartProbe513/testOneProcess .build/debug/AIROOMCoreTests.xctest || code=$?
    echo "writer $mode code $code"
    if [[ "$mode" == before ]]; then test "$code" = 86; else test "$code" = 87; fi
    AIROOM_513_STAGE=read xcrun xctest -XCTest AIROOMCoreTests.RestartProbe513/testOneProcess .build/debug/AIROOMCoreTests.xctest
done
