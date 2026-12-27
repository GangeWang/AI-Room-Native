"""Validate the Windows XCTest runs and the required .NET cases in the client TRX."""
import hashlib
from collections import Counter
from pathlib import Path
import re
import subprocess
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
CLIENT_CASES = frozenset({
    "AIROOM.Client.Tests.DeskDraftTests.AMessageThatWentOutEmptiesTheEditor",
    "AIROOM.Client.Tests.DeskDraftTests.AfterARefusedChangeTheHostIsHeardAgain",
    "AIROOM.Client.Tests.DeskDraftTests.AfterTheHostWasRestartedItIsToldAgain",
    "AIROOM.Client.Tests.DeskDraftTests.AnEchoOfOlderTypingIsNotShown",
    "AIROOM.Client.Tests.DeskDraftTests.AnotherTopicBringsItsOwnWordsEvenWhenTheyAreTheSame",
    "AIROOM.Client.Tests.DeskDraftTests.TheFirstWordsComeFromTheHostAndCountingGoesOn",
    "AIROOM.Client.Tests.DeskDraftTests.WhatWasSentJustBeforeTheHostEndedDoesNotComeBack",
    "AIROOM.Client.Tests.HostClientTests.AHostThatCrashesComesBackWithTheOpenPages",
    "AIROOM.Client.Tests.HostClientTests.AnotherProtocolOrARefusalStopsBeforeAnythingIsOpened",
    "AIROOM.Client.Tests.HostClientTests.AnswersReachTheirCallsAndRefusalsKeepTheirCode",
    "AIROOM.Client.Tests.HostClientTests.OneThatKeepsCrashingIsLeftAlone",
    "AIROOM.Client.Tests.HostClientTests.QuittingAsksFirstWhenSomethingWouldBeLost",
    "AIROOM.Client.Tests.HostClientTests.ShowsWhatTheHostSaysAndKeepsWhatDidNotChange",
    "AIROOM.Client.Tests.RealHostTests.OldDataIsLookedForBeforeAnythingIsOpened",
    "AIROOM.Client.Tests.RealHostTests.TypedTextSurvivesACrashOfTheHostAndASecondHostIsRefused",
})
BODY_CASES = frozenset({
    "AIROOM.Client.Tests.RealBodyTests.MissingArgumentsHaveNoStdout",
    "AIROOM.Client.Tests.RealBodyTests.OnlyMcpRepliesUseStdoutAndThePipeControlsTheFloor",
})
# The stage 12 inventory includes every B case. This is a fixed floor, not
# the current discovery list. New tests are verified by check_run automatically.
REQUIRED = "windows/Scripts/windows-required.tsv"
REQUIRED_SHA256 = "537621e2c62d816a7e62267357848b04d540a3cdb0a330e65bef5694f94fe006"
EXCEPTIONS = "windows/Scripts/windows-exceptions.tsv"
# The first PR has no previous file. Pin the 9 main and 6 file-package link
# failures, plus 9 opt-in live skips, until the first copy reaches main.
INITIAL = "9548e021f3fbe7737d8e78242cc522ca990193d80c7a5a20eba94456dbc2715c"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def body_required(manifest, has_test_file):
    # Use the evaluated Windows manifest. Reading Package.swift as plain
    # text also finds the macOS-only product in a tree without Windows C3.
    products = {item["name"] for item in manifest["products"]}
    targets = {item["name"] for item in manifest["targets"]}
    has_body = "airoom-body" in products or bool(targets & {"AIROOMBody", "airoom-body"})
    require(has_body == has_test_file, "Windows airoom-body and RealBodyTests.cs must be present together")
    return has_body


def check_client(trx, needs_body):
    try:
        report = ET.parse(trx)
    except (OSError, ET.ParseError) as error:
        raise ValueError(f"Cannot read .NET test report: {error}") from error
    cases = report.findall(".//{*}UnitTestResult")
    passed = set()
    for node in cases:
        name = node.get("testName")
        require(name and name not in passed, f"Missing or repeated .NET test name: {name}")
        require(node.get("outcome") == "Passed", f".NET test {name}: {node.get('outcome')}")
        passed.add(name)
    expected = CLIENT_CASES | BODY_CASES if needs_body else CLIENT_CASES
    require(not expected - passed, f"Missing .NET tests: {sorted(expected - passed)}")
    counts = report.find(".//{*}ResultSummary/{*}Counters")
    require(counts is not None and all(counts.get(field) == str(len(cases)) for field in ("total", "executed", "passed"))
            and all(counts.get(field, "0") == "0" for field in ("notExecuted", "failed", "error", "aborted", "timeout")),
            "Incomplete .NET test summary")
    return len(cases)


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
    try:
        lines = (ROOT / REQUIRED).read_text(encoding="utf-8-sig").splitlines()
    except (OSError, UnicodeError) as error:
        raise ValueError(f"Cannot read the required Windows tests: {error}") from error
    # A count alone would allow a missing case to be replaced by an unrelated one.
    text = "\n".join(lines) + "\n"
    require(hashlib.sha256(text.encode()).hexdigest() == REQUIRED_SHA256,
            "The required Windows test list has changed")
    required = dict(row.split("\t") for row in lines[1:])
    missing = sorted(required.keys() - discovered)
    if missing:
        raise ValueError(f"Missing Windows tests by baseline: {[(required[name], name) for name in missing]}")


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
