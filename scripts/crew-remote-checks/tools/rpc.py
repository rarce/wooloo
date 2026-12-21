#!/usr/bin/env python3
"""A tiny JSON-RPC 2.0 client for a herdr-core socket (one message per line). Usage:
  rpc.py [--sock PATH] METHOD [JSON-PARAMS]      prints the whole reply, literally, on one line
The socket is $HC_TERMINAL_SOCKET inside a core's terminal, else ~/.local/state/herdr-core/default/default.sock."""
import json, os, socket, sys
args = sys.argv[1:]
path = None
if args[:1] == ["--sock"]:
    path, args = args[1], args[2:]
path = path or os.environ.get("HC_TERMINAL_SOCKET") or os.path.expanduser("~/.local/state/herdr-core/default/default.sock")
method = args[0]
params = json.loads(args[1]) if len(args) > 1 else {}
s = socket.socket(socket.AF_UNIX)
s.settimeout(float(os.environ.get("RPC_TIMEOUT", "120")))
s.connect(path)
s.sendall((json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n").encode())
buf = b""
while b"\n" not in buf:
    chunk = s.recv(65536)
    if not chunk:
        break
    buf += chunk
print(buf.decode().strip())
