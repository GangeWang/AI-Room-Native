#!/bin/bash
# SwiftPM succeeds even when a test filter matches nothing. Check each shared scenario
# against both Core hosts, plus the workstation-only migration, before trusting a run.
set -euo pipefail
cases="$1"
module="$2"

require_case() {
    grep -Fxq "$module.$1/$2" "$cases" || {
        echo "Missing replay: $module.$1/$2" >&2
        exit 1
    }
}

for name in testRecordedDeskAndRecovery testDraftTimerReplacesAndCancelsPendingSaves \
            testRestoreDoesNotReplaceARunningDeskOrCancelItsRequest \
            testSettingsEditsReachTheArchiveWithoutStartingARequest \
            testLaunchAndRestoreCreateARoomOnlyForAnEmptyArchive; do
    require_case DeskReplayTests "$name"
    require_case DeliveryReplayTests "$name"
done
require_case DeliveryReplayTests testThreeLegacyFilesOnTwoColdStarts
