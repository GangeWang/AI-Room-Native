"""Run from macos after building airoom-body and airoom-command."""
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile

def exercise(config, server, socket):
    binary = "airoom-body" if server == "body" else "airoom-command"
    selector = ["--member", "Codex"] if server == "body" else ["--server", server]
    executable = Path(".build", config, binary)
    assert executable.is_file()
    with subprocess.Popen([str(executable), *selector, "--socket", str(socket), "--english"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          env={"HOME": str(socket.parent), "PATH": "/usr/bin:/bin"}) as child:
        def call(index, method, **params):
            msg = dict(jsonrpc="2.0", id=index, method=method, params=params)
            child.stdin.write(json.dumps(msg).encode() + b"\n")
            child.stdin.flush()
            assert select.select([child.stdout], [], [], 8)[0], (config, server, method)
            line = child.stdout.readline()
            assert line.endswith(b"\n")
            answer = json.loads(line)
            assert answer["id"] == index and answer["jsonrpc"] == "2.0"
            return answer["result"]
        try:
            info = call(1, "initialize", protocolVersion="2024-11-05")
            assert info["protocolVersion"] == "2024-11-05"
            assert info["serverInfo"]["name"] == "airoom-" + server
            tools = sorted(row["name"] for row in call(2, "tools/list")["tools"])
            assert call(3, "ping") == {}
            if server == "body":
                assert "say" in tools and "commit" not in tools
                result = call(4, "tools/call", name="say", arguments={"text": "fixture"})
                assert "floor" in result["content"][0]["text"].lower()
            elif server == "command":
                assert "list_members" in tools and "commit" not in tools
                result = call(4, "tools/call", name="list_members", arguments={})
            else:
                assert tools == ["claim_files", "commit"]
                result = call(4, "tools/call", name="claim_files", arguments={"files": ["sample.txt"]})
            assert result["isError"] is True
            child.stdin.close()
            assert child.wait(timeout=8) == 0 and not child.stdout.read()
            print(config, server, "OK", ",".join(tools), flush=True)
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="qa285-", dir="/tmp") as folder:
        for configuration in sys.argv[1:] or ["debug", "release"]:
            for mode in ["body", "command", "worktree"]:
                exercise(configuration, mode, Path(folder, "missing.sock"))
