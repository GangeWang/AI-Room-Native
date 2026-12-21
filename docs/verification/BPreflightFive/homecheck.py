"""Run in an extracted macos/ tree on macOS. The XCTest never spawns itself."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def seed(home):
    rule = {"providerId": "account:zai-start-plan", "config": {"builtinModelIds": [home.name]}}
    provider = {"config": {"providerConfigRules": {"providerRules": [rule]}}}
    for name, body in {
        ".codex/AGENTS.md": home.name,
        ".codex/memories/memory_summary.md": "# User Preferences\n- " + home.name,
        f".claude/projects/{home.name}/memory/f.md": home.name,
        ".zcode/v2/runtime/provider/a/zcode-builtin.json": json.dumps(provider),
        ".zcode/v2/credentials.json": ('{"zcodejwttoken":"enc:v2:os:fixture"}'
                                       if home.name == "account" else "malformed"),
    }.items():
        path = home / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(body, encoding="utf-8")


def run(expect_red):
    subprocess.run(["swift", "build", "--build-tests", "-j", "4"], check=True)
    bundle = Path(".build/out/Products/Debug/AIROOMCoreTests.xctest").resolve(strict=True)
    case = "AIROOMCoreTests.HomeDefaults/testTwoHomes"
    with tempfile.TemporaryDirectory(prefix="profile411-", dir="/private/tmp") as root:
        account = Path(root) / "account"
        selected = Path(root) / "selected"
        seed(account)
        selected.mkdir()
        for empty in ("yes", "no"):
            if empty == "no":
                seed(selected)
            env = dict(os.environ, HOME=str(selected), CFFIXED_USER_HOME=str(account),
                       AIROOM_TEST_ROOT=root, AIROOM_EMPTY=empty)
            result = subprocess.run(["xcrun", "xctest", "-XCTest", case, str(bundle)],
                                    env=env, capture_output=True, text=True, timeout=35)
            log = result.stdout + result.stderr
            marker = "Test Case '-[AIROOMCoreTests.HomeDefaults testTwoHomes]' "
            errors = log.count("error: -[AIROOMCoreTests.HomeDefaults testTwoHomes]")
            print("empty", empty, "exit", result.returncode, "assertions failed", errors)
            valid = (result.returncode > 0 and errors == 8 and marker + "failed (" in log
                     if expect_red else
                     result.returncode == 0 and errors == 0 and marker + "passed (" in log)
            if not valid or "Synthetic fixtures not set up" in log:
                raise RuntimeError(log)


if __name__ == "__main__":
    if (sys.platform != "darwin" or sys.argv[1:] not in (["before"], ["after"])
            or Path("../.git").exists() or not Path("Package.swift").is_file()):
        sys.exit("Extract macos/ outside the checkout, then pass before or after.")
    test = Path("Tests/AIROOMCoreTests/HomeDefaults.swift")
    content = Path(__file__).with_name(test.name).read_bytes()
    with test.open("xb") as output:
        output.write(content)
    try:
        run(sys.argv[1] == "before")
    finally:
        if test.read_bytes() == content:
            test.unlink()
