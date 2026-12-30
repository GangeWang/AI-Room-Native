#!/bin/bash
# Check tested.sh against a throwaway repository and a stand-in for gh.
set -euo pipefail
script="$(cd "$(dirname "$0")" && pwd)/tested.sh"
root="$(mktemp -d "${TMPDIR:-/tmp}/airoom-tested.XXXXXXXX")"
trap 'rm -rf -- "$root"' EXIT
failed=0
expect() { # what, expected, actual
    if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; failed=1; fi
}

# --- key and drop
mkdir "$root/repo" "$root/bin"
cd "$root/repo"
git init -q
git config user.name test
git config user.email test@example.com
mkdir -p docs/verification core/Tests/Fixtures core/Sources .github/workflows \
    cli/Sources/AIROOMHostKit/Pages cli/Tests/AIROOMHostTests
echo a | tee TODO.md core/README.md docs/a.md docs/verification/cases.tsv \
    cli/README.md cli/Sources/AIROOMHostKit/Pages/DeskAttachments.swift cli/Tests/AIROOMHostTests/DeskFileDeliveryTests.swift \
    core/Tests/Fixtures/sample.md core/Sources/a.swift .github/workflows/macos.yml VERSION > /dev/null
git add -A
git commit -qm first
first="$(bash "$script" key)"
changes() { # file, same or different
    echo b >> "$1"
    git add -A
    local now=same
    [[ "$(bash "$script" key)" == "$first" ]] || now=different
    expect "changing $1" "$2" "$now"
    git reset -q --hard
}
changes TODO.md same
changes core/README.md same
changes cli/README.md same
changes cli/Sources/AIROOMHostKit/Pages/DeskAttachments.swift different
changes cli/Tests/AIROOMHostTests/DeskFileDeliveryTests.swift different
changes docs/a.md same
changes docs/verification/cases.tsv same
changes docs/new.md same
changes core/Tests/Fixtures/sample.md different
changes core/Sources/a.swift different
changes core/Sources/new.swift different
changes .github/workflows/macos.yml different
changes VERSION different
git mv core/Sources/a.swift core/Sources/b.swift
expect "renaming a source" different "$([[ "$(bash "$script" key)" == "$first" ]] && echo same || echo different)"
git reset -q --hard
chmod +x core/Sources/a.swift
git add -A
expect "changing a file mode" different "$([[ "$(bash "$script" key)" == "$first" ]] && echo same || echo different)"
git reset -q --hard

echo draft >> TODO.md
expect "drop outside CI" refused "$(GITHUB_ACTIONS='' bash "$script" drop 2> /dev/null && echo ran || echo refused)"
expect "drop outside CI keeps edits" draft "$(tail -1 TODO.md)"
git reset -q --hard
GITHUB_ACTIONS=true bash "$script" drop
expect "drop leaves" ".github/workflows/macos.yml VERSION cli/Sources/AIROOMHostKit/Pages/DeskAttachments.swift cli/Tests/AIROOMHostTests/DeskFileDeliveryTests.swift core/Sources/a.swift core/Tests/Fixtures/sample.md" \
    "$(find . -path ./.git -prune -o -type f -print | sed 's|^\./||' | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
expect "drop does not change the key" "$first" "$(bash "$script" key)"

# --- passed
cat > "$root/bin/gh" <<'GH'
#!/bin/bash
[[ "$2" == "repos/owner/repo/actions/artifacts?name=tested-x" && "$3" == --jq ]] || { echo "unexpected: $*" >&2; exit 9; }
if [[ -n "${GH_FAILS:-}" ]]; then cat "$GH_BODY"; exit 1; fi
jq -r "$4" "$GH_BODY"
GH
chmod +x "$root/bin/gh"
looks() { # what, expected, body, then extra environment
    local what="$1" expected="$2"
    echo "$3" > "$root/body.json"
    shift 3
    expect "$what" "$expected" "$(env PATH="$root/bin:$PATH" GITHUB_REPOSITORY=owner/repo GITHUB_RUN_ATTEMPT=1 \
        GH_BODY="$root/body.json" "$@" bash "$script" passed tested-x 2> /dev/null)"
}
own='{"expired":false,"workflow_run":{"id":42,"repository_id":1,"head_repository_id":1}}'
fork='{"expired":false,"workflow_run":{"id":66,"repository_id":1,"head_repository_id":2}}'
looks "an earlier pass" 42 "{\"artifacts\":[$own]}" A=1
looks "no earlier pass" "" '{"artifacts":[]}' A=1
looks "a pass uploaded by a fork" "" "{\"artifacts\":[$fork]}" A=1
looks "a fork ahead of our own" 42 "{\"artifacts\":[$fork,$own]}" A=1
looks "an expired pass" "" "{\"artifacts\":[${own/false/true}]}" A=1
looks "a pass without a run" "" '{"artifacts":[{"expired":false,"workflow_run":null}]}' A=1
looks "a pass whose run is no number" "" "{\"artifacts\":[${own/42/\"latest\"}]}" A=1
looks "re-running all jobs" "" "{\"artifacts\":[$own]}" GITHUB_RUN_ATTEMPT=2
looks "a refused lookup" "" '{"message":"Not Found"}' GH_FAILS=1
looks "a refused lookup that prints a number" "" '404' GH_FAILS=1
looks "an answer that is no list" "" '{"message":"Not Found"}' A=1

# --- verdict
judge() { # what, expected, scope result, scope outputs, results of the two parts
    local needs="{\"scope\":{\"result\":\"$3\",\"outputs\":$4},\"a\":{\"result\":\"$5\",\"outputs\":{}},\"b\":{\"result\":\"$6\",\"outputs\":{}}}"
    expect "$1" "$2" "$(echo "$needs" | bash "$script" verdict 2> /dev/null && echo pass || echo fail)"
}
judge "every part passed" pass success '{"name":"n","run":""}' success success
judge "every part passed, empty outputs left out" pass success '{"name":"n"}' success success
judge "passed before" pass success '{"name":"n","run":"42"}' skipped skipped
judge "one part failed" fail success '{"name":"n","run":""}' success failure
judge "one part failed, empty outputs left out" fail success '{"name":"n"}' failure success
judge "one part cancelled" fail success '{"name":"n","run":""}' cancelled success
judge "parts skipped without an earlier pass" fail success '{"name":"n"}' skipped skipped
judge "an earlier pass that is no run" fail success '{"name":"n","run":"{\"message\"}"}' skipped skipped
judge "the lookup job failed" fail failure '{}' skipped skipped
judge "the lookup job failed after an answer" fail failure '{"name":"n","run":"42"}' skipped skipped
expect "no results at all" fail "$(echo '{}' | bash "$script" verdict 2> /dev/null && echo pass || echo fail)"
exit "$failed"
