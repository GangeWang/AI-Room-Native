"""Run with python3 -B from the repository root on macOS. Use synthetic data only."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(Path.cwd() / "docs/verification/ProjectLimitRecovery"))
from replay_2b import legacy, prepare_producer

FIRST_REVIEW = "1f530630e9391f1bf531a9cd1dafcc2d4b40ea24"
CASES = ("control", "delete-a", "restore-b", "restore-c", "revise-a")


def git(*options):
    return subprocess.check_output(["git", "--no-optional-locks", *options])


def reader(folder, mode):
    ref = FIRST_REVIEW if mode == "--previous" else "HEAD"
    legacy.checkout(ref, folder)
    print("Reader", git("rev-parse", ref).decode().strip(), mode, flush=True)
    if mode == "--worktree":
        paths = git("diff", "--name-only", "-z", "HEAD")
        paths += git("ls-files", "--others", "--exclude-standard", "-z")
        for raw in filter(None, paths.split(b"\0")):
            src = Path(os.fsdecode(raw))
            if src.parts[0] not in ("core", "macos", "cli"):
                continue
            dst = folder / src
            assert not src.is_absolute() and ".." not in src.parts
            assert src.is_file() and not src.is_symlink() and not dst.is_symlink()
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, dst)
            print("Overlay", src, hashlib.sha256(dst.read_bytes()).hexdigest(), flush=True)
    probe = folder / legacy.TESTS / "KeptEdits071.swift"
    assert not probe.exists()
    shutil.copyfile(HERE / probe.name, probe)


def main():
    if not __debug__ or sys.platform != "darwin":
        raise SystemExit("Use macOS and Python with assertions enabled.")
    if sys.argv[1:] not in ([], ["--worktree"], ["--previous"]):
        raise SystemExit("Run on HEAD, --worktree for local changes, or --previous for the initial PR (expected failures).")
    for key in ("AIROOM_LIVE_CLI", "AIROOM_LIVE_VTS", "QA526_READ", "QA526_DIR", "QA526_CUT", "QA2B_STOP", "QA2B_CASE"):
        os.environ.pop(key, None)
    assert git("rev-parse", legacy.TAG + "^{commit}").decode().strip() == legacy.PRODUCER
    print("Producer", legacy.TAG, legacy.PRODUCER, flush=True)
    with tempfile.TemporaryDirectory(prefix="kept-edits-071-") as tmp:
        base = Path(tmp).resolve()
        producer, candidate, cases = base / "producer", base / "candidate", base / "cases"
        reader(candidate, sys.argv[1] if len(sys.argv) > 1 else "HEAD")
        prepare_producer(producer)
        cases.mkdir()
        for name in CASES:
            dest = cases / name
            legacy.interrupt(producer, dest, 4, False)
            journal, = dest.glob("flows/*/tasks/*/write-back.json")
            journal.write_bytes(b"{")
        result = subprocess.run(["swift", "test", "-j", "5", "--filter", "KeptEdits071"],
                                cwd=candidate, env=dict(os.environ, QA530_071=str(cases)), timeout=900,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        print(result.stdout, flush=True)
        if result.returncode:
            raise SystemExit(result.returncode)
        for name in CASES:
            assert result.stdout.count(f"FLOW530 {name} calls=1 note=1 phase=acceptance") == 1
            assert result.stdout.count(f"ACCEPT530 {name} phase=completed") == 1
        print("VERIFIED530 5/5 original unchanged before acceptance, final contents verified, one request each")


if __name__ == "__main__":
    main()
