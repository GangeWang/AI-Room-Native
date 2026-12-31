"""macOS, Python 3.10+. Run from the root of a checkout containing macos-v0.7.1."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(Path("docs/verification/ProjectMergeRecovery520/second-review").resolve()))
import replay_071 as legacy


def main():
    if not __debug__ or sys.platform != "darwin":
        raise SystemExit("Run with Python assertions on macOS")
    sha = subprocess.check_output(["git", "rev-parse", legacy.TAG + "^{commit}"], text=True).strip()
    assert sha == legacy.PRODUCER
    if sys.argv[1:] not in ([], ["--compare"]):
        raise SystemExit("Optional argument: --compare")
    for key in ["AIROOM_LIVE_CLI", "AIROOM_LIVE_VTS", "QA526_DIR", "QA526_CUT", "QA526_READ"]:
        os.environ.pop(key, None)
    with tempfile.TemporaryDirectory(prefix="moves526-") as tmp:
        base = Path(tmp)
        producer, current, fixtures = base / "producer", base / "current", base / "fixtures"
        fixtures.mkdir()
        legacy.checkout(legacy.PRODUCER, producer)
        legacy.instrument(producer)
        test = producer / legacy.TESTS / "Legacy526Producer.swift"
        contents = test.read_text()
        assert contents.count('"d.bin"), 255') == 1
        test.write_text(contents.replace('"d.bin"), 255', '"d.bin"), 1'))
        subprocess.run(["swift", "test", "list", "-j", "4"], cwd=producer, check=True,
                       stdout=subprocess.DEVNULL)
        for n in range(5):
            first = base / "old"
            legacy.interrupt(producer, first, n, False)
            first.rename(fixtures / f"move{n}")
        for n in range(4):
            for timing in ["between", "after"]:
                first = base / "old"
                second = fixtures / f"twice-{timing}-{n}"
                legacy.interrupt(producer, first, 1, False)
                if timing == "between":
                    first.rename(second)
                    legacy.interrupt(producer, second, n, True)
                else:
                    legacy.interrupt(producer, first, n, True)
                    first.rename(second)
        for name, payload in [("empty", b""), ("truncated", b'{"destination":')]:
            case = fixtures / name
            legacy.interrupt(producer, case, 0, False)
            journal, = case.glob("flows/*/tasks/*/write-back.json")
            journal.write_bytes(payload)
        if "--compare" in sys.argv:
            # The journal stores absolute paths. Keep an untouched duplicate and
            # restore the exact path before opening each sample with the new build.
            snapshot = base / "pristine"
            shutil.copytree(fixtures, snapshot)
            previous = base / "previous"
            legacy.checkout("18a88efdf26522cf761b6eef54f4dd9231909bdf", previous)
            shutil.copyfile(HERE / "Moved526Reader.swift", previous / legacy.TESTS / "Moved526Reader.swift")
            old = subprocess.run(["swift", "test", "-j", "4", "--filter", "Moved526Reader"], cwd=previous,
                                 env=dict(os.environ, QA526_READ=str(fixtures)), stdout=subprocess.PIPE, text=True)
            print(old.stdout, flush=True)
            failures = [line for line in old.stdout.splitlines() if "XCTAssertEqual failed" in line
                        and "acceptance" in line and "Moved526Reader" in line]
            assert old.returncode == 1 and len(failures) == 15
            for directory in fixtures.iterdir():
                assert any(line.endswith(" - " + directory.name) for line in failures), directory.name
            fixtures.rename(base / "after-previous")
            snapshot.rename(fixtures)
        current.mkdir()
        paths = subprocess.check_output(["git", "ls-files", "-z"]).decode().split("\0")
        for name in filter(None, paths):
            path = Path(name)
            assert not path.is_symlink() and path.is_file()
            (current / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, current / path)
        shutil.copyfile(HERE / "Moved526Reader.swift", current / legacy.TESTS / "Moved526Reader.swift")
        result = subprocess.run(["swift", "test", "-j", "4", "--filter", "Moved526Reader"], cwd=current,
                                env=dict(os.environ, QA526_READ=str(fixtures)), stdout=subprocess.PIPE, text=True)
        print(result.stdout)
        result.check_returncode()
        assert result.stdout.count("MOVED526 ") == 15


if __name__ == "__main__":
    main()
