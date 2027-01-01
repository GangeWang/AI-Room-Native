"""From the repository root on macOS, run this file with python3 -B.
The 0.7.1 tag and a working SwiftPM environment must be available.
Only synthetic projects and two private, temporary source copies are used.
"""
import json
import os
from pathlib import Path as P
import shutil
import subprocess
import sys
import tempfile

HERE = P(__file__).resolve().parent
w = P.cwd()
sys.path.insert(0, str(w / "docs/verification/ProjectMergeRecovery520/second-review"))
import replay_071 as legacy

def exercise(cases, candidate):
    checkpoints = ("archiving", "prompt", "withdrawing", "settled")
    src = candidate / "core/Sources/AIROOMCore"
    changes = {
        "WorkspaceDirectory.swift": ("                before = saved\n",
            '                if ProcessInfo.processInfo.environment["QA2B_STOP"] == "archiving" && folder.deletingLastPathComponent().lastPathComponent == "round-recovery" { Darwin._exit(89) }\n'),
        "RoundFileArchive.swift": ("            try target.recover([edit])\n",
            '            if ProcessInfo.processInfo.environment["QA2B_STOP"] == "withdrawing" { Darwin._exit(89) }\n')
    }
    restore = {}
    probe = candidate / legacy.TESTS / "Crash2B.swift"
    assert not probe.exists()
    shutil.copyfile(HERE / probe.name, probe)
    try:
        for name, (before, after) in changes.items():
            path = src / name
            s = path.read_text()
            assert s.count(before) == 1
            restore[path] = s
            path.write_text("import Darwin\n" + s.replace(before, before + after))
        subprocess.run(["swift", "test", "list", "-j", "4"], cwd=candidate, check=True, stdout=subprocess.DEVNULL)
        for point in checkpoints:
            dest = cases / point
            shutil.copytree(cases/"broken", dest)
            plan = json.loads((dest/"plan.json").read_bytes())
            plan["folder"] = str(dest/"owner")
            (dest/"plan.json").write_text(json.dumps(plan))
            run = subprocess.run(["swift", "test", "--skip-build", "--filter", "Crash2B"], cwd=candidate, timeout=180,
                                 env=dict(os.environ, QA2B_STOP=point, QA2B_CASE=str(dest)), capture_output=True)
            assert run.returncode and b"Crash2B" in run.stdout+run.stderr and b": error: " not in run.stdout, (point,run.stdout[-300:])
            archive, = (dest/"round-recovery").iterdir()
            data = json.loads((archive/"files.json").read_bytes())
            assert [x["path"] for x in data["files"]] == ["a.txt","b.txt","c.txt"]
            assert (archive/"before-0").read_text() == "addition"
            assert (archive/"complete").is_file() == (point != "archiving")
            work, = dest.glob("flows/*/rounds/*/work")
            assert (work/"a.txt").exists() == (point in ["archiving","prompt"])
            assert (work/"b.txt").read_text() == ("before" if point=="settled" else "after")
            assert (work/"c.txt").exists() == (point=="settled")
            assert (dest/"owner/b.txt").read_text()=="before" and (dest/"owner/c.txt").read_text()=="remove"
            print("STOP2B",point,"indexed=1","ownerUnchanged=1",flush=True)
    finally:
        for path, body in restore.items():
            path.write_text(body)
        probe.unlink()
    assert all(p.read_text()==s for p,s in restore.items())
    reader = candidate / legacy.TESTS / "Legacy2BReader.swift"
    assert not reader.exists()
    kept = candidate / legacy.TESTS / "Kept2B.swift"
    assert not kept.exists()
    shutil.copyfile(HERE / reader.name, reader)
    shutil.copyfile(HERE / kept.name, kept)
    try:
        run = subprocess.run(["swift","test","-j","5","--filter","Legacy2BReader"], cwd=candidate, timeout=720,
                             env=dict(os.environ, QA526_READ=str(cases)), stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        print(run.stdout.decode(errors="replace"),flush=True)
        assert run.returncode == 0 and run.stdout.count(b"REAL2B ")==21
        for name in checkpoints:
            assert any(f.read_text()=="addition" for f in (cases/name).glob("round-recovery/*/before-0") if f.stat().st_size < 1000)
        print("RESTORED2B 21/21; all four initial backups still present")
    finally:
        reader.unlink()
        kept.unlink()
    env = dict(os.environ, QA526_READ=str(cases.parent / "owner-keep"))
    run = subprocess.run(["swift", "test", "--skip-build", "--filter", "Kept2B"],
                         cwd=candidate, timeout=180, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    print(run.stdout.decode(errors="replace"), flush=True)
    assert run.returncode == 0 and run.stdout.count(b"REAL2B keep supplement=1") == 1


def prepare_producer(producer):
    legacy.checkout(legacy.PRODUCER, producer)
    legacy.instrument(producer)
    test = producer / legacy.TESTS / "Legacy526Producer.swift"
    text = test.read_text()
    stop = 'XCTFail("Expected the first interruption.")'
    assert text.count(stop) == 1
    test.write_text(text.replace(stop, "XCTAssertEqual(try ws.merged(task.id, round: round.id), 0)"))

    # Optional exit between a successful commit and journal cleanup.
    path = producer / "core/Sources/AIROOMCore/WorkspaceDirectory.swift"
    text = path.read_text()
    hook = '''            try commit()
            if let dir = ProcessInfo.processInfo.environment["QA526_DIR"],
               ProcessInfo.processInfo.environment["QA526_CUT"] == "receipt",
               let task = try? String(contentsOfFile: dir + "/armed", encoding: .utf8),
               journal.deletingLastPathComponent().lastPathComponent == task { Darwin._exit(87) }
        } catch {
            var restored = true'''
    target = "            try commit()\n        } catch {\n            var restored = true"
    assert text.count(target) == 1
    path.write_text(text.replace(target, hook))
    subprocess.run(["swift", "test", "list", "-j", "5"], cwd=producer, check=True, stdout=subprocess.DEVNULL)


def fixtures(producer, base):
    cases = base / "cases"
    cases.mkdir()
    first = base / "old"
    for i in range(1, 5):
        legacy.interrupt(producer, first, i, False)
        first.rename(cases / f"single{i}")
    for i in range(4):
        for timing in ["between", "after"]:
            last = cases / f"double{timing}{i}"
            legacy.interrupt(producer, first, 1, False)
            if timing == "between":
                first.rename(last)
                legacy.interrupt(producer, last, i, True)
            else:
                legacy.interrupt(producer, first, i, True)
                first.rename(last)
    for name, payload in [("empty", b""), ("broken", b'{"destination":'), ("invalid", b"{}")]:
        dest = cases / name
        legacy.interrupt(producer, dest, 3, False)
        journal, = dest.glob("flows/*/tasks/*/write-back.json")
        journal.write_bytes(payload)
    for name in ["receipt", "completed"]:
        case = cases / name
        case.mkdir()
        run = subprocess.run(["swift", "test", "--skip-build", "--filter", "Legacy526Producer"],
                             cwd=producer, capture_output=True, timeout=180,
                             env=dict(os.environ, QA526_DIR=str(case), QA526_CUT=name))
        assert b"Legacy526Producer" in run.stdout + run.stderr
        assert (run.returncode == 0) == (name == "completed")
        assert len(list(case.glob("flows/*/tasks/*/write-back.json"))) == int(name == "receipt")
        assert len(list(case.glob("flows/*/rounds/*/merged/*"))) == 2
    for case in cases.iterdir():
        # The owner chose the moved folder. Leave the original journal paths intact.
        plan = json.loads((case / "plan.json").read_text())
        plan["folder"] = str(case / "owner")
        (case / "plan.json").write_text(json.dumps(plan))
    assert len(list(cases.iterdir())) == 17
    separate = base / "owner-keep"
    separate.mkdir()
    held = separate / "keep"
    legacy.interrupt(producer, held, 4, False)
    journal, = held.glob("flows/*/tasks/*/write-back.json")
    journal.write_bytes(b"{")
    return cases


def main():
    if not __debug__ or sys.platform != "darwin":
        raise SystemExit("Use macOS and Python with assertions enabled.")
    if sys.argv[1:] not in ([], ["--worktree"]):
        raise SystemExit("Use --worktree for local source changes, or no arguments for HEAD.")
    ref = subprocess.check_output(["git", "rev-parse", legacy.TAG + "^{commit}"], text=True).strip()
    assert ref == legacy.PRODUCER
    for key in ["AIROOM_LIVE_CLI", "AIROOM_LIVE_VTS", "QA526_DIR", "QA526_READ", "QA526_CUT", "QA2B_STOP", "QA2B_CASE"]:
        os.environ.pop(key, None)
    with tempfile.TemporaryDirectory(prefix="airoom-2b-") as temporary:
        base = P(temporary).resolve()
        candidate = base / "candidate"
        legacy.checkout("HEAD", candidate)
        if "--worktree" in sys.argv:
            changes = subprocess.check_output(["git", "diff", "--name-only", "-z", "HEAD"])
            changes += subprocess.check_output(["git", "ls-files", "-o", "--exclude-standard", "-z"])
            for raw in changes.split(b"\0"):
                if not raw:
                    continue
                item = P(os.fsdecode(raw))
                if item.parts[0] not in ("macos", "core", "cli"):
                    continue
                assert not item.is_absolute() and ".." not in item.parts and not item.is_symlink()
                assert item.is_file() and not (candidate / item).is_symlink()
                (candidate / item).parent.mkdir(exist_ok=True, parents=True)
                shutil.copyfile(item, candidate / item)
        producer = base / "producer"
        prepare_producer(producer)
        exercise(fixtures(producer, base), candidate)


if __name__ == "__main__":
    main()
