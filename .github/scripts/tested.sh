#!/bin/bash
# Avoid running a workflow twice on the same content: a push that only changes documents,
# or a merge into main that equals the pull request that already passed.
# Test this file with .github/scripts/test-tested.sh.
set -euo pipefail

# Files no build or test may read. CI removes them before testing (see drop), so a test that
# starts to depend on one fails there instead of being skipped later.
documents=('docs/**' '*.md' '*/*.md')

# Name the checked-out content without the documents. The workflows and this script count.
key() {
    git ls-files -s -z -- . "${documents[@]/#/:(exclude,glob)}" | git hash-object --stdin
}

drop() {
    # A local checkout may hold edits that are not committed yet.
    [[ "${GITHUB_ACTIONS:-}" == true ]] || { echo "drop deletes files and only runs in CI" >&2; return 1; }
    git ls-files -z -- "${documents[@]/#/:(glob)}" | xargs -0 rm -f --
}

# Print the id of a run that passed under this name, or nothing. Any doubt means the tests run.
passed() {
    # "Re-run all jobs" asks for a real run.
    [[ "${GITHUB_RUN_ATTEMPT:-1}" == 1 ]] || return 0
    local run
    # A fork can upload any name, so only runs of this repository's own branches count.
    # gh prints the error body to standard output, hence the check of what came back.
    if run="$(gh api "repos/$GITHUB_REPOSITORY/actions/artifacts?name=$1" --jq '
        [.artifacts[] | select(.expired == false) | .workflow_run
         | select(.repository_id != null and .head_repository_id == .repository_id) | .id][0] // empty
    ')" && [[ -z "$run" || "$run" =~ ^[0-9]+$ ]]; then
        echo "$run"
    else
        echo "::warning::Could not look up earlier results, so the tests run." >&2
    fi
}

# Read the results of the needed jobs. A part that did not succeed is only acceptable when the
# scope job found the run that passed before.
verdict() {
    jq -e '
        .scope.result == "success" and
        (((.scope.outputs.run // "") | test("^[0-9]+$")) or ([.[] | .result == "success"] | all))
    ' > /dev/null
}

"$@"
