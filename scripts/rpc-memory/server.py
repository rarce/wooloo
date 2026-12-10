"""Fixed-size terminal.list fixture for the RPC memory benchmark."""
import json
import struct
import sys


def serve():
    source = sys.stdin.buffer
    sink = sys.stdout.buffer
    hello = json.loads(source.readline())
    methods = ("terminal.run terminal.attach terminal.list terminal.kill terminal.label "
               "terminal.rm terminal.keep terminal.read terminal.keys events.subscribe doc.get doc.set")
    result = dict(core=dict(id="test", name="test"), features=[], framed=True,
                  generation=1, methods=methods.split(), version="0.1.21")
    sink.write(json.dumps(dict(id=hello["id"], result=result)).encode() + b"\n")
    sink.flush()

    terminals = [dict(address=f"terminal-{i}", cwd=f"/tmp/project-{i}", argv=["/bin/zsh"],
                      labels={"wooloo.name": f"sample-{i}"}, cols=120, rows=40, state="live")
                 for i in range(40)]
    header = struct.Struct("<IBI")
    while raw := source.read(header.size):
        channel, kind, length = header.unpack(raw)
        request = json.loads(source.read(length))
        assert (channel, kind, request["method"]) == (0, 0, "terminal.list")
        payload = json.dumps(dict(id=request["id"], result=dict(terminals=terminals))).encode()
        sink.write(header.pack(0, 0, len(payload)) + payload)
        sink.flush()


if __name__ == "__main__":
    serve()
