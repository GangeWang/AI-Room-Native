"""Compare every discovered Windows XCTest case with one complete run."""
import csv
import hashlib
from collections import Counter
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
EXCEPTIONS = "windows/Scripts/windows-exceptions.tsv"
# The first PR has no previous file. Pin the 9 main and 6 file-package link
# failures, plus 9 opt-in live skips, until the first copy reaches main.
INITIAL = "9548e021f3fbe7737d8e78242cc522ca990193d80c7a5a20eba94456dbc2715c"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def exceptions(text):
    lines = text.splitlines()
    require(lines and lines[0] == "case\tallow", "Bad Windows exceptions header")
    entries = {}
    for line in lines[1:]:
        name, reason = line.split("\t")
        require(name not in entries, f"Repeated exception for {name}")
        require(reason in ("1314", "live"), f"Unknown exception for {name}")
        entries[name] = reason
    return entries


def compare(current, previous):
    allowed = exceptions(current)
    if previous is None:
        normalized = "\n".join(current.splitlines()) + "\n"
        require(hashlib.sha256(normalized.encode()).hexdigest() == INITIAL, "Unexpected initial Windows exceptions")
    else:
        additions = allowed.items() - exceptions(previous).items()
        require(not additions, f"New or changed Windows exceptions: {sorted(additions)}")
    return allowed


def allowed_at(base):
    require(re.fullmatch(r"[0-9a-f]{40}", base), "Expected the full base commit id")

    def git(*args):
        return subprocess.check_output(["git", *args], cwd=ROOT, text=True, encoding="utf-8")

    previous = None
    if git("ls-tree", "--name-only", base, "--", EXCEPTIONS).strip():
        previous = git("show", f"{base}:{EXCEPTIONS}")
    else:
        require(not git("ls-tree", "--name-only", base, "--", ".github/workflows/windows.yml").strip(),
                "Previous Windows exceptions file is missing")
    return compare((ROOT / EXCEPTIONS).read_text(encoding="utf-8"), previous)


def check_baseline(discovered):
    path = ROOT / "docs/verification/BBaseline/cases.tsv"
    with path.open(encoding="utf-8-sig") as source:
        required = {row["case"] for row in csv.DictReader(source, delimiter="\t") if row["windows"] != "-"}
    require(len(required) >= 1169, "Incomplete B baseline")
    missing = required - discovered
    require(not missing, f"Windows cases removed from the B baseline: {sorted(missing)}")


def check_run(listing, log, exit_code, allowed):
    names = {}
    for line in listing.splitlines():
        if not line.startswith("AIROOM"):
            continue
        require(re.fullmatch(r"\w+\.\w+/test\w+", line), f"Unexpected test name: {line}")
        full = line.replace("/", ".")
        short = full.split(".", 1)[1]
        require(short not in names, f"Ambiguous test name: {short}")
        names[short] = full
    require(names, "No Windows tests discovered")

    started, complete, errors = Counter(), {}, Counter()
    for line in log.splitlines():
        if re.search(r"Fatal error|Exception code|Stack dump|[Cc]rashed|unexpected signal", line):
            raise ValueError(line)
        if "error:" in line:
            failure = re.match(r'^<EXPR>:0: error: (\w+\.test\w+) : threw error "Error Domain=NSCocoaErrorDomain Code=512 ', line)
            require(failure and "Win32Error(code: 1314)" in line, line)
            errors[failure[1]] += 1
        if not line.startswith("Test Case '"):
            continue
        match = re.match(r"^Test Case '([^']+)' (started at|passed \(|failed \(|skipped \()", line)
        require(match is not None, f"Unrecognized XCTest event: {line}")
        case, result = match[1], match[2].split()[0]
        require(case in names, f"Undiscovered test: {case}")
        if result == "started":
            started[case] += 1
            continue
        require(case not in complete and started[case] == 1, f"Duplicate or missing start: {case}")
        complete[case] = result

    require(started == Counter(names.keys()), "Tests did not start exactly once")
    require(complete.keys() == names.keys(), f"Incomplete cases: {sorted(names.keys() - complete.keys())}")
    failures = {case for case, result in complete.items() if result == "failed"}
    require(errors == Counter(failures), "Every failure must have exactly one Win32 error 1314 and no other error")
    require(exit_code == int(bool(failures)), f"Unexpected swift test exit {exit_code}")
    for case, result in complete.items():
        if result != "passed":
            expected = "1314" if result == "failed" else "live"
            require(allowed.get(names[case]) == expected, f"Unexpected {result}: {names[case]}")
    return {names[case]: result for case, result in complete.items()}
