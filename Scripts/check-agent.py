"""Exercise Taskbar as a local agent would, without launching the GUI."""
import json
from pathlib import Path
import select
import subprocess
import sys

binary = sys.argv[1]
guide = subprocess.check_output([binary, "--extension-guide"], text=True, timeout=10)
assert "~/.config/taskbar/extensions/" in guide
for resource in ("starter.js", "taskbar.d.ts"):
    assert Path("Resources/Extensions", resource).read_text() in guide

server = subprocess.Popen([binary, "--mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)


def send(line):
    server.stdin.write(line + "\n")
    server.stdin.flush()


def receive():
    assert select.select([server.stdout], [], [], 5)[0], "No MCP response while stdin is open"
    reply = json.loads(server.stdout.readline())
    assert reply["jsonrpc"] == "2.0"
    return reply


def request(method, params=None, error=None):
    send(json.dumps({"jsonrpc": "2.0", "id": method, "method": method, "params": params or {}}))
    reply = receive()
    assert reply["id"] == method
    if error is not None:
        assert reply["error"]["code"] == error
    else:
        return reply["result"]


try:
    init = request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                                  "clientInfo": {"name": "check", "version": "1"}})
    assert init["protocolVersion"] == "2025-11-25" and init["capabilities"] == {"tools": {}}
    send('{"jsonrpc":"2.0","method":"notifications/initialized"}')
    assert request("ping") == {}
    tool, = request("tools/list")["tools"]
    assert tool["name"] == "taskbar_extension_guide" and tool["annotations"]["readOnlyHint"]
    call = {"name": tool["name"], "arguments": {}}
    assert request("tools/call", call)["content"][0]["text"] + "\n" == guide
    request("tools/call", {"name": "install"}, -32602)
    request("tools/call", dict(call, arguments={"path": "local.js"}), -32602)
    request("unknown", error=-32601)
    send("{")
    assert receive()["error"]["code"] == -32700
    meta = {"_meta": {"io.modelcontextprotocol/protocolVersion": "2026-07-28"}}
    assert "2026-07-28" in request("server/discover", meta)["supportedVersions"]
    assert request("tools/list", meta)["tools"] == [tool]
    assert request("tools/call", {**call, **meta})["resultType"] == "complete"
    request("server/discover", {"_meta": {"io.modelcontextprotocol/protocolVersion": "unknown"}}, -32022)
    server.stdin.close()
    assert server.wait(timeout=5) == 0
finally:
    if server.poll() is None:
        server.kill()
        server.wait()

print("Taskbar extension guide and MCP checks passed.")
