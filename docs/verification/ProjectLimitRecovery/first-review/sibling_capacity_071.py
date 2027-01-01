"""From the repository root on macOS, run with python3 -B. Uses temporary, synthetic projects only."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from kept_edits_071 import HERE, git, legacy, reader

CASES = ("testKeptAdditionFitsAfterSiblingFreedAnUntouchedFile",
         "testSiblingReductionCanRestartBetweenBaselineAndDraft",
         "testCapacityDoesNotAuthorizeRemovingANewDraft",
         "testAcceptOnlyPendingDeletionAfterAlignment")


def main():
    if not __debug__ or sys.platform != "darwin" or sys.argv[1:] not in ([], ["--worktree"]):
        raise SystemExit("Use python3 -B on macOS with --worktree for local changes or no arguments for HEAD.")
    for key in ("AIROOM_LIVE_CLI", "AIROOM_LIVE_VTS", "QA526_READ", "QA526_DIR", "QA526_CUT", "QA2B_STOP", "QA2B_CASE"):
        os.environ.pop(key, None)
    assert git("rev-parse", legacy.TAG + "^{commit}").decode().strip() == legacy.PRODUCER
    print("Producer", legacy.TAG, legacy.PRODUCER, flush=True)
    with tempfile.TemporaryDirectory(prefix="capacity-071-") as tmp:
        base = Path(tmp).resolve()
        producer, candidate, case = base / "producer", base / "candidate", base / "project"
        reader(candidate, sys.argv[1] if len(sys.argv) > 1 else "HEAD")
        legacy.checkout(legacy.PRODUCER, producer)
        legacy.instrument(producer)
        for folder in [producer, candidate]:
            probe = folder / legacy.TESTS / "SiblingCapacity071.swift"
            assert not probe.exists()
            shutil.copyfile(HERE / probe.name, probe)
        case.mkdir()
        old = subprocess.run(["swift", "test", "-j", "5", "-Xswiftc", "-DQA530_PRODUCER", "--filter", "SiblingCapacity071"],
                             cwd=producer, env=dict(os.environ, QA526_DIR=str(case), QA526_CUT="1"),
                             capture_output=True, text=True, timeout=720)
        print(old.stderr, old.stdout, flush=True)
        assert old.returncode and "testOriginalWrite" in old.stdout + old.stderr
        assert ": error: " not in old.stdout + old.stderr
        journal, = case.glob("flows/*/tasks/*/write-back.json")
        records = json.loads(journal.read_bytes())
        assert [e["path"] for e in records["edits"]] == ["a", "z"]
        work, = case.glob("flows/*/rounds/*/work")
        assert Path(records["destination"]).samefile(work)
        assert len(list(case.glob("flows/*/rounds/*/merged/*"))) == 1
        assert len(list(work.iterdir())) == 2001
        assert all((work / file).is_file() for file in ["a", "b", "z"]) and not (work / "y").exists()
        journal.write_bytes(b"{")
        print("INTRO530 writes=1 round=2001 B=merged A=interrupted journal=truncated", flush=True)
        result = subprocess.run(["swift", "test", "-j", "5", "--filter", "|".join(CASES)],
                                cwd=candidate, env=dict(os.environ, QA530_071=str(case)), timeout=900,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        print(result.stdout, flush=True)
        if result.returncode:
            raise SystemExit(result.returncode)
        for method in CASES:
            assert result.stdout.count(method + "]' passed") == 1, method
        assert result.stdout.count("CAPACITY530 ") == 1
        assert any(path.read_bytes() == b"b" for path in case.glob("round-recovery/*/before-0"))
        print("VERIFIED530 4/4 including production limit and retained backup of b")


if __name__ == "__main__":
    main()
