"""Check SwiftPM's resolved first-party target graph, including test-only edges."""

import json
from pathlib import Path
import subprocess
import sys


def describe(path):
    data = subprocess.check_output(["swift", "package", "--package-path", str(path), "describe", "--type", "json"])
    return json.loads(data)


def dump(path):
    data = subprocess.check_output(["swift", "package", "--package-path", str(path), "dump-package"])
    return json.loads(data)


def check(root, replay=False):
    package = describe(root)
    packages = root / "Packages" if replay else root / "core" / "Packages"
    targets = {target["name"]: target for target in package["targets"]}
    products = {product["name"]: product["targets"] for product in package["products"]}
    apple = sys.platform == "darwin" and not replay

    def verify(name, roots, expected):
        found = set()
        pending = list(roots)
        while pending:
            item = pending.pop()
            if item in found:
                continue
            found.add(item)
            if item in targets:
                pending.extend(targets[item].get("target_dependencies", []))
                pending.extend(targets[item].get("product_dependencies", []))
        if found != expected:
            raise SystemExit(f"{name}: unexpected {sorted(found - expected)}, missing {sorted(expected - found)}")
        print(name, *sorted(found))

    # Crypto and Files are the only package products reachable from Core.
    # No local target may masquerade as one of those external products.
    libraries = {"AIROOMCrypto", "AIROOMFiles"}
    # C sources that compile to nothing outside the one system they are linked on.
    shims = {"CFileBirth": "linux", "CWindowsTrash": "windows"}
    for name in libraries:
        if name in targets:
            raise SystemExit(f"Expected package product {name}")
        leaf = describe(packages / name)
        product = next(p for p in leaf["products"] if p["name"] == name)
        backing = next(t for t in leaf["targets"] if t["name"] == name)
        # Every host declares both shims; their platform conditions are not in the description.
        local = shims if name == "AIROOMFiles" else {}
        external = {"Crypto"} if name == "AIROOMCrypto" and sys.platform != "darwin" else set()
        if product["targets"] != [name] or set(backing.get("target_dependencies", [])) != set(local):
            raise SystemExit(f"Unexpected target under {name}")
        if set(backing.get("product_dependencies", [])) != external:
            raise SystemExit(f"Unexpected product under {name}")
        if local:
            # The target platform, not the host running SwiftPM, decides when a shim links.
            manifest = next(t for t in dump(packages / name)["targets"] if t["name"] == name)
            for child, platform in local.items():
                if {"target": [child, {"platformNames": [platform]}]} not in manifest["dependencies"]:
                    raise SystemExit(f"{name} must link {child} only on {platform}")
            if len(manifest["dependencies"]) != len(local):
                raise SystemExit(f"Unexpected dependency under {name}")
        for child in local:
            shim = next(t for t in leaf["targets"] if t["name"] == child)
            if shim.get("target_dependencies") or shim.get("product_dependencies"):
                raise SystemExit(f"Unexpected dependency under {child}")

    transport = {"AIROOMTransport"}
    stage = transport | {"AIROOMIdentity", "AIROOMStage"}
    wire = transport | {"AIROOMCommandWire"}
    execution = wire | {"AIROOMProcesses", "AIROOMGit"}
    core = stage | execution | libraries | {"AIROOMCore"}
    if replay:
        verify("HeadlessReplayTests", ["HeadlessReplayTests"], core | {"HeadlessReplayTests"})
        return
    if sys.platform == "win32":
        verify("AIROOMWindowsTransport", ["AIROOMWindowsTransport"], transport | {"AIROOMWindowsTransport", "CWindowsWebSocket"})
        verify("AIROOMWindowsSpeech", ["AIROOMWindowsSpeech"], stage | {"AIROOMWindowsSpeech", "CWindowsSpeech"})
        verify("airoom-body", products["airoom-body"],
               stage | {"AIROOMBody", "AIROOMWindowsSpeech", "CWindowsSpeech", "AIROOMWindowsTransport", "CWindowsWebSocket"})
        studio = core | {"AIROOMWindowsStage", "CWindowsStudio", "AIROOMWindowsSpeech", "CWindowsSpeech",
                         "AIROOMWindowsTransport", "CWindowsWebSocket"}
        verify("AIROOMWindowsStage", ["AIROOMWindowsStage"], studio)
    verify("AIROOMCore", products["AIROOMCore"], core)
    verify("AIROOMExecutionTests", ["AIROOMExecutionTests"], execution | {"AIROOMExecutionTests"})
    presentation = core | {"AIROOMPresentation"}
    verify("AIROOMPresentation", products["AIROOMPresentation"], presentation)
    # Shared by the hosts of this package only: it uses Core's package-level notes.
    wording = presentation | {"AIROOMWording"}
    verify("AIROOMWording", ["AIROOMWording"], wording)
    if any("AIROOMWording" in names for names in products.values()):
        raise SystemExit("AIROOMWording must not be a product")
    adapters = {"AIROOMAppleStage", "AIROOMSpeech", "AIROOMApplePDF", "AIROOMAppleStorage"}
    windows = {"AIROOMWindowsStorage", "TestProgramLauncher", "AIROOMWindowsPDF", "CWindowsPDF"} if sys.platform == "win32" else set()
    if windows:
        verify("AIROOMWindowsPDF", ["AIROOMWindowsPDF"], core | {"AIROOMWindowsPDF", "CWindowsPDF"})
        verify("airoom-host", products["airoom-host"],
               wording | studio | {"airoom-host", "AIROOMHostKit", "AIROOMWindowsStorage", "AIROOMWindowsPDF", "CWindowsPDF"})
        verify("airoom-command", products["airoom-command"], wire | {"airoom-command"})
    verify("AIROOMCoreTests", ["AIROOMCoreTests"],
           presentation | {"AIROOMCoreTests"} | (adapters if apple else windows))
    # The host's protocol belongs to no platform; only the program around it does.
    verify("AIROOMHostTests", ["AIROOMHostTests"], wording | {"AIROOMHostKit", "AIROOMHostTests"})
    if apple:
        for name in ("AIROOMAppleStage", "AIROOMAppleStorage", "AIROOMApplePDF"):
            verify(name, products[name], core | {name} | ({"AIROOMSpeech"} if name == "AIROOMAppleStage" else set()))
        verify("airoom-body", products["airoom-body"], stage | {"AIROOMBody", "AIROOMSpeech"})
        verify("airoom-command", products["airoom-command"], wire | {"AIROOMCommand"})
        app = wording | adapters | {"AIROOMNative"}
        verify("AIROOMNative", products["AIROOMNative"], app)
        verify("AIROOMNativeTests", ["AIROOMNativeTests"], app | {"AIROOMNativeTests"})
    elif adapters.intersection(targets) or "AIROOMNative" in targets:
        raise SystemExit("Apple targets present on non-Apple host")


if __name__ == "__main__":
    if len(sys.argv) == 1:
        check(Path(__file__).resolve().parents[2])
    elif len(sys.argv) == 3 and sys.argv[1] == "--replay":
        check(Path(sys.argv[2]), replay=True)
    else:
        raise SystemExit("Usage: check-core-graph.py [--replay package-path]")
