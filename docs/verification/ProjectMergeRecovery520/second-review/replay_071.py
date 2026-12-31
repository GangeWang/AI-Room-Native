"""macOS, Python 3.10+. Run from the checkout with the 0.7.1 tag available.
Only the throwaway producer gets an exit hook. Both programs use synthetic fixtures.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
TESTS = Path("core/Tests/AIROOMCoreTests")
TAG = "macos-v0.7.1"
PRODUCER = "6a5ad47243ba95817278f0e569d4e65d4d581308"
CUT = """            func cut() {
                let env = ProcessInfo.processInfo.environment
                if let dir = env["QA526_DIR"], env["QA526_CUT"] == String(applied.count),
                   let task = try? String(contentsOfFile: dir + "/armed", encoding: .utf8),
                   journal.deletingLastPathComponent().lastPathComponent == task {
                    Darwin._exit(87)
                }
            }
            cut()
"""


def checkout(ref, folder):
    folder.mkdir()
    archive = subprocess.check_output(["git", "archive", ref])
    subprocess.run(["tar", "-xf", "-", "-C", folder], input=archive, check=True)


def instrument(source):
    file = source / "core/Sources/AIROOMCore/WorkspaceDirectory.swift"
    text = file.read_text()
    first = "            for edit in edits {\n                try replace(edit.path, expected: edit.before"
    each = "                applied.append(edit)"
    assert text.count(first) == text.count(each) == 1
    text = text.replace(first, CUT + first).replace(each, each + "\n                cut()")
    file.write_text("import Darwin\n" + text)
    shutil.copyfile(HERE / "Legacy526Producer.swift", source / TESTS / "Legacy526Producer.swift")


def interrupt(source, case, position, second):
    case.mkdir(exist_ok=second)
    cmd = ["swift", "test", "--skip-build", "--filter", "Legacy526Producer"]
    run = subprocess.run(cmd, cwd=source, timeout=120, capture_output=True,
                         env=dict(os.environ, QA526_DIR=str(case), QA526_CUT=str(position)))
    assert run.returncode and b"Legacy526Producer" in run.stdout + run.stderr
    journal, = case.glob("flows/*/tasks/*/write-back.json")
    round_dir, = case.glob("flows/*/rounds/*/work")
    assert journal.with_name("interrupted.json").is_file() == second
    record = json.loads(journal.read_bytes())
    assert Path(record["destination"]).samefile(round_dir)
    names = ["a.txt", "b.txt", "c.txt", "d.bin"]
    assert [edit["path"] for edit in record["edits"]] == names[int(second):]
    applied = position + int(second)
    assert (round_dir / "a.txt").exists() == (applied >= 1)
    assert (round_dir / "b.txt").read_text() == ("after" if applied >= 2 else "before")
    assert (round_dir / "c.txt").exists() == (applied < 3)
    assert (round_dir / "d.bin").exists() == (applied >= 4)
    print(case.name, "writes on disk", applied, flush=True)


def main():
    if not __debug__ or sys.platform != "darwin":
        raise SystemExit("Use macOS and Python with assertions enabled.")
    tag = subprocess.check_output(["git", "rev-parse", TAG + "^{commit}"], text=True).strip()
    if tag != PRODUCER:
        raise SystemExit("Unexpected 0.7.1 revision")
    for name in ["AIROOM_LIVE_CLI", "AIROOM_LIVE_VTS", "QA526_DIR", "QA526_READ", "QA526_CUT"]:
        os.environ.pop(name, None)
    with tempfile.TemporaryDirectory(prefix="airoom526-") as tmp:
        root = Path(tmp)
        source, current, cases = root / "producer", root / "reader", root / "cases"
        checkout(PRODUCER, source)
        # Use only files tracked by Git. This also permits a local review before committing.
        current.mkdir()
        files = subprocess.check_output(["git", "ls-files", "-z"]).decode().split("\0")
        for name in filter(None, files):
            path = Path(name)
            if path.is_symlink() or not path.is_file():
                raise ValueError(name)
            (current / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, current / path)
        instrument(source)
        cases.mkdir()
        subprocess.run(["swift", "test", "list", "-j", "4"], cwd=source, check=True,
                       stdout=subprocess.DEVNULL)
        for variant in ["direct", "wait"]:
            for position in range(5):
                interrupt(source, cases / f"single{position}{variant}", position, False)
            for position in range(4):
                case = cases / f"double{position}{variant}"
                interrupt(source, case, 1, False)
                interrupt(source, case, position, True)
        shutil.copyfile(HERE / "Legacy526Reader.swift", current / TESTS / "Legacy526Reader.swift")
        result = subprocess.run(["swift", "test", "-j", "5", "--filter", "Legacy526Reader"],
                                cwd=current, env=dict(os.environ, QA526_READ=str(cases)),
                                check=True, stdout=subprocess.PIPE, text=True)
        print(result.stdout)
        assert result.stdout.count("COMPAT526 ") == 18


if __name__ == "__main__":
    main()
