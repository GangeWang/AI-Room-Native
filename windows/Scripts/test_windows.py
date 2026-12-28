"""Build Windows x64 and check all offline tests, including the real Swift host."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from uuid import uuid4

from check_windows_tests import ROOT, allowed_at, body_required, check_baseline, check_client, check_run, require
from windows_offline import directory


class WindowsTests:
    def __init__(self, scratch, logs, offline):
        self.offline = offline
        if offline:
            directory(ROOT, "Working tree")
            self.scratch = directory(scratch, "Build directory")
            cache = os.environ.get("NUGET_PACKAGES")
            self.cache = directory(cache if cache is not None else Path.home() / ".nuget" / "packages", "NuGet cache")
            self.logs = directory(logs, "Test logs", create=True)
        else:
            self.scratch, self.logs = scratch.resolve(), logs.resolve()
            self.logs.mkdir(parents=True, exist_ok=True)
        self.env = dict(os.environ, AIROOM_LIVE_CLI="0", AIROOM_LIVE_VTS="0",
                        DOTNET_CLI_TELEMETRY_OPTOUT="1", DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE="true")
        for name in ("AIROOM_SAMPLES", "AIROOM_HOST_EXE", "AIROOM_VERIFY_VOLUME", "WORDING_OUT"):
            self.env.pop(name, None)
        if offline:
            self.env.update(GIT_ALLOW_PROTOCOL="file", NUGET_PACKAGES=str(self.cache))
            self.env.pop("NUGET_FALLBACK_PACKAGES", None)
        self.swift_env = self.env.copy()
        if offline:
            # Reuse only the local SwiftPM dependency checkouts. Never fetch a missing package.
            self.swift_env["GIT_CONFIG_COUNT"] = "2"
            for i, name in enumerate(("swift-crypto", "swift-asn1")):
                checkout = directory(self.scratch / "checkouts" / name, name)
                self.swift_env[f"GIT_CONFIG_KEY_{i}"] = f"url.{checkout.as_uri()}.insteadOf"
                self.swift_env[f"GIT_CONFIG_VALUE_{i}"] = f"https://github.com/apple/{name}.git"

    def run(self, label, command, *, xctest=False, env=None, separate_errors=False):
        print(f"{label}: {subprocess.list2cmdline(list(map(str, command)))}", flush=True)
        with (self.logs / f"{label}.txt").open("wb") as output:
            result = subprocess.run(command, cwd=ROOT, env=env or self.env, stdout=output,
                                    stderr=subprocess.PIPE if separate_errors else subprocess.STDOUT)
        if result.stderr:
            (self.logs / f"{label}-stderr.txt").write_bytes(result.stderr)
        text = (self.logs / f"{label}.txt").read_text(encoding="utf-8-sig", errors="replace")
        if not xctest and result.returncode:
            detail = result.stderr.decode("utf-8", errors="replace") if result.stderr else text
            raise ValueError(f"{label} exited with {result.returncode}\n{detail[-3000:]}")
        return text, result.returncode

    def package(self, name, allowed):
        package = ROOT if name == "main" else ROOT / "core" / "Packages" / name
        build = self.scratch if name == "main" else self.scratch / name
        if self.offline and name != "main":
            directory(build, f"{name} build directory", create=True)
        if name == "AIROOMCrypto":
            # The leaf has no checked-in lock. Resolve against the same pins, without
            # leaving an unrelated Package.resolved next to its manifest.
            local = Path(tempfile.mkdtemp(prefix="crypto-", dir=self.logs))
            for child in ("Sources", "Tests"):
                shutil.copytree(package / child, local / child)
            shutil.copyfile(package / "Package.swift", local / "Package.swift")
            shutil.copyfile(ROOT / "Package.resolved", local / "Package.resolved")
            package = local
        args = ["--package-path", package, "--scratch-path", build]
        self.run(f"{name}-build", ["swift", "build", *args, "--build-tests", "-j", "5"], env=self.swift_env)
        listing, _ = self.run(f"{name}-list", ["swift", "test", "list", *args, "--skip-build"], env=self.swift_env)
        raw, code = self.run(f"{name}-test", ["swift", "test", *args, "--skip-build"], xctest=True, env=self.swift_env)
        results = check_run(listing, raw, code, allowed)
        if name == "main":
            check_baseline(results.keys())
        print(f"{name}: {len(results)} tests, {dict(Counter(results.values()))}", flush=True)
        return results

    def desktop(self):
        manifest, _ = self.run("windows-manifest", ["swift", "package", "--package-path", ROOT, "dump-package"],
                               env=self.swift_env, separate_errors=True)
        needs_body = body_required(json.loads(manifest), (ROOT / "windows/AIROOMClient.Tests/RealBodyTests.cs").is_file())
        binary, _ = self.run("bin-directory", ["swift", "build", "--scratch-path", self.scratch, "--show-bin-path"],
                             env=self.swift_env)
        reported = [Path(line) for line in binary.splitlines() if Path(line).is_absolute()]
        require(len(reported) == 1, "Missing or ambiguous Swift products directory")
        host = reported[0] / "airoom-host.exe"
        require(host.is_file() and host.resolve().is_relative_to(self.scratch), f"Unexpected host at {host}")
        if needs_body:
            body = host.with_name("airoom-body.exe")
            require(body.is_file() and body.resolve().parent == host.resolve().parent, "Missing airoom-body.exe beside the host")
        args = ["-c", "Debug", "--nologo"]
        if self.offline:
            cache = directory(self.cache, "NuGet cache")
            args.extend([f"-p:RestoreSources={cache}", "-p:RestoreAdditionalProjectSources=",
                         "-p:RestoreFallbackFolders=", "-p:RestoreAdditionalProjectFallbackFolders=", "-p:NuGetAudit=false"])
        self.run("desktop", ["dotnet", "build", "windows/AIROOMDesktop/AIROOMDesktop.csproj", "-p:Platform=x64", *args])
        trx = self.logs / "client.trx"
        if trx.exists():
            trx = self.logs / f"client-{uuid4()}.trx"
        self.run("client", ["dotnet", "test", "windows/AIROOMClient.Tests/AIROOMClient.Tests.csproj",
                            *args, "--logger", f"trx;LogFileName={trx.name}", "--results-directory", self.logs],
                 env=dict(self.env, AIROOM_HOST_EXE=str(host)))
        count = check_client(trx, needs_body)
        print(f"Desktop x64 and client: {count} tests passed ({trx.name})")

    def verify(self, base):
        allowed = allowed_at(base)
        self.run("graph", [sys.executable, "-B", "core/Scripts/check-core-graph.py"], env=self.swift_env)
        all_cases, problems = {}, []
        for name in ("main", "AIROOMFiles", "AIROOMCrypto"):
            try:
                all_cases.update(self.package(name, allowed))
            except ValueError as error:
                problems.append(f"{name}: {error}")
        if not problems:
            missing = allowed.keys() - all_cases.keys()
            if missing:
                problems.append(f"Removed tests still have exceptions: {sorted(missing)}")
            lines = ["case\tresult"] + [f"{name}\t{value}" for name, value in sorted(all_cases.items())]
            (self.logs / "windows-results.tsv").write_text("\n".join(lines) + "\n", encoding="utf-8")
            for name in sorted(allowed.keys() & all_cases.keys()):
                print(f"{name}: {all_cases[name]}")
        # Finish the remaining independent checks even if a package failed.
        try:
            self.desktop()
        except ValueError as error:
            problems.append(f"Desktop: {error}")
        self.run("pins", ["git", "diff", "--exit-code", "--", "Package.resolved"])
        if problems:
            problems_log = "\n".join(problems)
            (self.logs / "unexpected.txt").write_text(problems_log + "\n", encoding="utf-8")
            raise ValueError(problems_log)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True, help="PR base or pre-push commit SHA")
    parser.add_argument("--scratch", required=True, type=Path)
    parser.add_argument("--logs", required=True, type=Path)
    parser.add_argument("--offline", action="store_true", help="Use existing local Swift checkouts and NuGet packages")
    args = parser.parse_args()
    WindowsTests(args.scratch, args.logs, args.offline).verify(args.base)
