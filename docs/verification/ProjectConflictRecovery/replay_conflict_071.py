"""Run from the repo root with python3 -B. Uses local Git and SwiftPM caches on macOS."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path.cwd() / "docs/verification/ProjectMergeRecovery520/second-review"))
import replay_071 as legacy

HERE = Path(__file__).resolve().parent
BASE = "db8abea01fee2376987ab27a99abf1c00a59a5d7"
CASES = [(cut, journal, choice) for cut in [1, 2, 3] for journal in ("full", "broken")
         for choice in ("useRound", "useProposal")]


def git(*args):
    return subprocess.check_output(["git", "--no-optional-locks", *args])


def check_space(path):
    if shutil.disk_usage(path).free < 15 * 1024**3:
        raise SystemExit("Less than 15 GiB free")


def stage(root):
    legacy.checkout("HEAD", root)
    print("Candidate", git("rev-parse", "HEAD").decode().strip(), sys.argv[1:] or "HEAD")
    if "--worktree" not in sys.argv:
        return
    paths = git("diff", "--name-only", "-z", "HEAD") + git("ls-files", "--others", "--exclude-standard", "-z")
    for raw in filter(None, paths.split(b"\0")):
        src = Path(os.fsdecode(raw))
        if src.parts[0] not in ("core", "cli", "macos"):
            continue
        dst = root / src
        assert not src.is_absolute() and ".." not in src.parts and not src.is_symlink() and not dst.is_symlink()
        if not src.exists():
            dst.unlink()
            continue
        assert src.is_file()
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)
        print("Overlay", src, hashlib.sha256(dst.read_bytes()).hexdigest())


def build(root, baseline=False):
    check_space(root)
    flags = ["-Xswiftc", "-DQA531_BASELINE"] if baseline else []
    subprocess.run(["swift", "test", "list", "--disable-automatic-resolution", "-j", "3", *flags],
                   cwd=root, stdout=subprocess.DEVNULL, timeout=1200, check=True)


def test(root, name, **env):
    check_space(root)
    r = subprocess.run(["swift", "test", "--skip-build", "--disable-automatic-resolution", "-j", "3", "--filter", name],
                       cwd=root, env=dict(os.environ, **env), text=True, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, timeout=900)
    print(r.stdout, flush=True)
    if name == "Legacy526Producer":
        assert r.returncode != 0 and "testInterrupt" in r.stdout and ": error: " not in r.stdout
    else:
        assert r.returncode == 0 and "testThirdVersion" in r.stdout
    return r.stdout


def prepare(producer, cases):
    legacy.checkout(legacy.PRODUCER, producer)
    legacy.instrument(producer)
    build(producer)
    cases.mkdir()
    for cut, state, choice in CASES:
        folder = cases / f"{cut}-{state}-{choice}"
        folder.mkdir()
        test(producer, "Legacy526Producer", QA526_DIR=str(folder), QA526_CUT=str(cut))
        record, = folder.glob("flows/*/tasks/*/write-back.json")
        work, = folder.glob("flows/*/rounds/*/work")
        data = json.loads(record.read_bytes())
        assert Path(data["destination"]).samefile(work)
        assert [row["path"] for row in data["edits"]] == ["a.txt", "b.txt", "c.txt", "d.bin"]
        assert (work / "a.txt").read_bytes() == b"addition"
        assert (work / "b.txt").read_bytes() == (b"after" if cut >= 2 else b"before")
        assert (work / "c.txt").exists() == (cut < 3)
        assert not (work / "d.bin").exists()
        assert (work / "prior.bin").stat().st_size == 2 * 1024**2
        assert (record.parent / "work/d.bin").stat().st_size == 255 * 1024**2
        assert len(list(folder.glob("flows/*/rounds/*/merged/*"))) == 1
        (work / "b.txt").write_bytes(b"third")
        if state == "broken":
            record.write_bytes(b"{")
        print("INTRO531", folder.name, "writes=" + str(cut), "b=third", flush=True)


def fingerprint(folder):
    """Hash names and bytes of the same plan, owner and work copies before and after the base read."""
    out = {}
    for name in ("plan.json", "armed", "owner", "flows"):
        item = folder / name
        for path in [item, *item.rglob("*")]:
            assert not path.is_symlink()
            if not path.is_file():
                continue
            h = hashlib.sha256()
            with path.open("rb") as f:
                for chunk in iter(lambda: f.read(1024**2), b""):
                    h.update(chunk)
            out[str(path.relative_to(folder))] = h.hexdigest()
    return out


def run(root, cases, mode):
    output = test(root, "ConflictLegacy071", QA531_CASES=str(cases), QA531_MODE=mode)
    for case in cases.iterdir():
        result = "third" if case.name.endswith("useRound") else "after"
        line = {"base": "BASE531 {} conflict=b.txt calls=0", "cancel": "CANCEL531 {} reused=1 calls=0",
                "resolve": f"ACCEPT531 {{}} ownerBefore=unchanged b={result} supplement=1 accepted=1"}[mode]
        assert output.count(line.format(case.name)) == 1
        if mode == "resolve" and case.name.startswith("2-"):
            assert output.count(f"WAIT531 {case.name} calls=0") == 1


def restore(folder, out):
    assert (folder / "complete").is_file()
    rows = json.loads((folder / "files.json").read_bytes())["files"]
    i, = [i for i, item in enumerate(rows) if item.get("conflict")]
    assert rows[i]["path"] == "b.txt"
    for key, slot, data in (("replacement", "after", b"before"), ("proposed", "proposed", b"after"),
                            ("saved", "before", b"third")):
        assert rows[i][key] == f"{slot}-{i}"
        target = out / key / "b.txt"
        target.parent.mkdir(parents=True)
        shutil.copyfile(folder / f"{slot}-{i}", target)
        assert target.read_bytes() == data


def main():
    if sys.platform != "darwin" or not __debug__ or sys.argv[1:] not in ([], ["--worktree"]):
        raise SystemExit("Use python3 -B on macOS and optionally --worktree for local edits.")
    assert git("rev-parse", legacy.TAG + "^{commit}").decode().strip() == legacy.PRODUCER
    for key in ("AIROOM_LIVE_CLI", "AIROOM_LIVE_VTS", "QA526_DIR", "QA526_CUT", "QA526_READ"):
        os.environ.pop(key, None)
    os.environ.update(GIT_ALLOW_PROTOCOL="file", GIT_TERMINAL_PROMPT="0")
    print("Producer", legacy.PRODUCER, "base", BASE)
    with tempfile.TemporaryDirectory(prefix="legacy531-") as tmp:
        top = Path(tmp).resolve()
        check_space(top)
        producer, cases, before, candidate = [top / n for n in ("producer", "cases", "before", "candidate")]
        legacy.checkout(BASE, before)
        def add_probe(root):
            probe = root / legacy.TESTS / "ConflictLegacy071.swift"
            assert not probe.exists()
            shutil.copyfile(HERE / probe.name, probe)
        add_probe(before)
        prepare(producer, cases)
        initial = {p: fingerprint(p) for p in cases.iterdir()}
        build(before, baseline=True)
        run(before, cases, "base")
        assert all(fingerprint(p) == data for p, data in initial.items())
        print("SAME531 12/12 exact files preserved through base", flush=True)
        stage(candidate)
        add_probe(candidate)
        build(candidate)
        run(candidate, cases, "cancel")
        assert all(fingerprint(p) == data for p, data in initial.items())
        cancelled = {}
        for p in cases.iterdir():
            backup, = (p / "round-recovery").iterdir()
            restore(backup, top / "cancelled" / p.name)
            cancelled[p] = backup
        run(candidate, cases, "resolve")
        for p in sorted(cases.iterdir()):
            backups = list((p / "round-recovery").iterdir())
            assert cancelled[p] in backups
            for folder in backups:
                restore(folder, top / "accepted" / p.name / folder.name)
            print("RESTORE531", p.name, "A=before B=after C=third", "backups=" + str(len(backups)))
        print("VERIFIED531 12/12")


if __name__ == "__main__":
    main()
