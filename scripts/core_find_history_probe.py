#!/usr/bin/env python3
"""Checks #483 (Find in Terminal reaches older history) against a real herdr-core session.

Run it through `scripts/find-history-mac-checks.sh`, which starts a private core. By hand, only against an isolated session,
never `default`:

    HC_SESSION=wooloo-find-history XDG_RUNTIME_DIR=/private/tmp/hc-run python3 scripts/core_find_history_probe.py --hc /path/to/hc

It talks to the core as wooloo does (`hc connect`, framed, generation 1) and prints one JSON report:

- history: attaches the same terminal (which printed 60,000 lines of about 100 bytes, 6 MB, over the core's default
  `history_mb` of 5) with `history` 2000 and 50000: whether the core accepts them, how many lines and bytes the paint holds,
  and how long it takes to reach its end (`ESC [ ? 9001 l`).
- two_viewers: a displayed viewer A (history 2000, sends FOCUS) and a candidate B (history 50000, sends nothing) on the same
  terminal, as wooloo's candidate is. With B's paint held half way ("pending": B's credit is withheld) and then complete,
  the program in the terminal sends XTGETTCAP, a kitty graphics query and a cursor position request; the report says which
  viewer's stream each query came out on, how many focus events (`ESC [ I`, `ESC [ O`, mode 1004) the program got, and the
  size it saw.
- verdict: a line for each question the PR is waiting on. It is a reading of the numbers; the numbers are the evidence.
"""
import argparse
import json
import os
import re
import struct
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from core_protocol_probe import CLOSE, CREDIT, DATA, FOCUS, Connection  # noqa: E402

LINES = 60000
COLS, ROWS = 100, 30
PAINT_END = b"\x1b[?9001l"
QUERIES = [
    ("XTGETTCAP TN", b"\x1bP+q544e\x1b\\"),
    ("kitty graphics query", b"\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\"),
    ("DSR cursor position", b"\x1b[6n"),
]

CHILD = r'''
import json, os, select, sys, termios, time, tty
tmp = sys.argv[1]; n = int(sys.argv[2]); queries = json.loads(sys.argv[3])
fd = sys.stdin.fileno(); termios.tcgetattr(fd); tty.setraw(fd)
def w(b):
    while b:
        b = b[os.write(1, b):]
for start in range(0, n, 500):
    w(b"".join(b"line %06d " % i + b"x" * 89 + b"\r\n" for i in range(start, min(n, start + 500))))
w(b"\x1b[?1004h")
capture, tag = [], "idle"
def drain(seconds):
    end = time.time() + seconds
    while time.time() < end:
        if select.select([fd], [], [], 0.05)[0]:
            capture.append({"tag": tag, "data": os.read(fd, 4096).decode("latin-1")})
def size():
    try:
        s = os.get_terminal_size(1); return [s.columns, s.lines]
    except OSError:
        return None
def snapshot(name, extra):
    tmpfile = os.path.join(tmp, name + ".tmp")
    with open(tmpfile, "w") as f:
        json.dump({"capture": capture, "size": size(), **extra}, f)
    os.rename(tmpfile, os.path.join(tmp, name))
open(os.path.join(tmp, "ready"), "w").close()
for rnd in (1, 2):
    while not os.path.exists(os.path.join(tmp, "go-%d" % rnd)):
        tag = "idle"; drain(0.1)
    sizes = []
    for name, q in queries:
        tag = "round%d:%s" % (rnd, name)
        os.write(1, q.encode("latin-1")); drain(1.0)
        sizes.append(size())
    tag = "idle"; drain(0.5)
    snapshot("done-%d" % rnd, {"sizes": sizes})
drain(60)
'''


class Viewer(Connection):
    """A connection that can withhold the credit of chosen channels, to keep a paint half way."""

    def __init__(self, *a):
        super().__init__(*a)
        self.held = set()
        self.owed = {}

    def send_frame(self, channel, kind, payload=b""):
        if kind == CREDIT and channel in self.held:
            self.owed[channel] = self.owed.get(channel, 0) + struct.unpack("<I", payload)[0]
            return
        super().send_frame(channel, kind, payload)

    def release(self, channel):
        self.held.discard(channel)
        owed = self.owed.pop(channel, 0)
        if owed:
            super().send_frame(channel, CREDIT, struct.pack("<I", owed))


def bytes_of(conn, channel):
    return bytes(conn.channels.get(channel, b""))


def attach(conn, terminal, history, observe=False):
    params = {"terminal": terminal, "cols": COLS, "rows": ROWS, "history": history, "observe": observe}
    reply = conn.call("terminal.attach", params)
    if "error" in reply:
        return None, reply["error"]
    return reply["result"], None


def wait_until(conn, test, timeout):
    end = time.time() + timeout
    while time.time() < end:
        if test():
            return True
        conn.pump(0.1)
    return test()


def wait_file(conn, path, timeout):
    return wait_until(conn, lambda: os.path.exists(path), timeout)


def history_check(conn, terminal):
    out = {}
    for history in (2000, 50000):
        started = time.time()
        result, error = attach(conn, terminal, history)
        entry = {"asked": history}
        if error:
            entry["error"] = error
            out[str(history)] = entry
            continue
        channel = result["channel"]
        done = wait_until(conn, lambda: PAINT_END in bytes_of(conn, channel), 60)
        data = bytes_of(conn, channel)
        numbers = [int(m) for m in re.findall(rb"line (\d{6}) ", data)]
        entry.update({
            "paint_complete": done,
            "seconds_to_paint_end": round(time.time() - started, 3),
            "paint_bytes": len(data),
            "lines_in_paint": len(numbers),
            "first_line": numbers[0] if numbers else None,
            "last_line": numbers[-1] if numbers else None,
            "attach_result": {k: v for k, v in result.items() if k != "channel"},
        })
        out[str(history)] = entry
        conn.send_frame(channel, CLOSE)
        conn.pump(0.3)
    return out


def count(data, needle):
    return data.count(needle)


def two_viewers(conn, terminal, tmp):
    report = {}
    a_result, error = attach(conn, terminal, 2000)
    if error:
        return {"error": {"viewer_a": error}}
    a = a_result["channel"]
    wait_until(conn, lambda: PAINT_END in bytes_of(conn, a), 30)
    conn.send_frame(a, FOCUS, bytes([1]))  # the displayed viewer is focused
    conn.pump(0.5)
    marks = {"a": len(bytes_of(conn, a))}

    # Round 1: B's paint is held half way, as a candidate that is still being painted.
    # (Credit for what arrived before the reply was read is already sent; the rest of the paint stalls when the window is spent.)
    b_result, error = attach(conn, terminal, 50000)
    if error:
        return {"error": {"viewer_b": error}}
    b = b_result["channel"]
    conn.held.add(b)
    conn.pump(1.0)
    marks["b"] = len(bytes_of(conn, b))
    report["b_paint_held_bytes"] = marks["b"]
    report["b_paint_complete_while_held"] = PAINT_END in bytes_of(conn, b)
    open(os.path.join(tmp, "go-1"), "w").close()
    wait_file(conn, os.path.join(tmp, "done-1"), 30)
    round1 = {"a": bytes_of(conn, a)[marks["a"]:], "b": bytes_of(conn, b)[marks["b"]:]}
    marks["a"], marks["b"] = len(bytes_of(conn, a)), len(bytes_of(conn, b))

    # Round 2: B's paint is released and complete.
    conn.release(b)
    wait_until(conn, lambda: PAINT_END in bytes_of(conn, b), 60)
    conn.pump(0.5)
    marks["a"], marks["b"] = len(bytes_of(conn, a)), len(bytes_of(conn, b))
    open(os.path.join(tmp, "go-2"), "w").close()
    wait_file(conn, os.path.join(tmp, "done-2"), 30)
    round2 = {"a": bytes_of(conn, a)[marks["a"]:], "b": bytes_of(conn, b)[marks["b"]:]}

    conn.send_frame(a, FOCUS, bytes([0]))  # focus leaves the displayed viewer
    conn.pump(1.0)
    for name, rounds in (("pending", round1), ("complete", round2)):
        table = []
        for query, bytes_ in QUERIES:
            table.append({"query": query, "forwarded_to_a": count(rounds["a"], bytes_), "forwarded_to_b": count(rounds["b"], bytes_)})
        report["queries_with_b_" + name] = table
    snapshot = json.load(open(os.path.join(tmp, "done-2")))
    capture = "".join(item["data"] for item in snapshot["capture"])
    report["program_saw"] = {
        "focus_in_ESC[I": capture.count("\x1b[I"), "focus_out_ESC[O": capture.count("\x1b[O"),
        "expected_if_only_a_reports": {"focus_in": 1, "focus_out": 1},
        "size_at_each_query_round1": json.load(open(os.path.join(tmp, "done-1")))["sizes"],
        "size_at_each_query_round2": snapshot["sizes"],
        "asked_size": [COLS, ROWS],
    }
    replies = {}
    for item in snapshot["capture"]:
        if item["tag"] != "idle":
            replies.setdefault(item["tag"], "")
            replies[item["tag"]] += item["data"]
    report["program_reply_bytes_by_query"] = {tag: text.encode("unicode_escape").decode() for tag, text in replies.items()}
    return report


def verdict(report):
    lines = []
    h = report.get("history", {})
    deep, shallow = h.get("50000", {}), h.get("2000", {})
    if "error" in deep:
        lines.append("history 50000: the core REFUSES it (%s): the candidate never switches; wooloo keeps its attachment." % deep["error"])
    elif deep:
        lines.append("history 50000: accepted; the paint holds %s lines (%s bytes) against %s lines for 2000, complete in %s s."
                     % (deep.get("lines_in_paint"), deep.get("paint_bytes"), shallow.get("lines_in_paint"), deep.get("seconds_to_paint_end")))
        if deep.get("lines_in_paint") is not None and deep["lines_in_paint"] < LINES:
            lines.append("  the core keeps %s of the %s lines printed: its history_mb limit applies." % (deep["lines_in_paint"], LINES))
    two = report.get("two_viewers", {})
    if two.get("b_paint_complete_while_held"):
        lines.append("NOTE: B's paint finished although its credit was withheld, so the 'pending' round did not have a paint half way.")
    for name in ("pending", "complete"):
        table = two.get("queries_with_b_" + name)
        if not table:
            continue
        a_all = all(row["forwarded_to_a"] >= 1 for row in table)
        b_all = all(row["forwarded_to_b"] >= 1 for row in table)
        a_none = all(row["forwarded_to_a"] == 0 for row in table)
        if a_all:
            lines.append("queries with B %s: the displayed viewer A got every query (B got %s): branch (a) holds for it." %
                         (name, [row["forwarded_to_b"] for row in table]))
        elif a_none and b_all:
            lines.append("queries with B %s: ONLY B got them: branch (b): the candidate swallows queries; see D7 for the options." % name)
        else:
            lines.append("queries with B %s: mixed: %s" % (name, json.dumps(table)))
    seen = two.get("program_saw")
    if seen:
        lines.append("focus events the program saw: in %d, out %d (a only reporting focus: 1 and 1)." %
                     (seen["focus_in_ESC[I"], seen["focus_out_ESC[O"]))
        wrong = [s for s in seen["size_at_each_query_round1"] + seen["size_at_each_query_round2"] if s != seen["asked_size"]]
        lines.append("size: %s" % ("always %dx%d" % tuple(seen["asked_size"]) if not wrong else "DIFFERED: %s" % wrong))
    return lines


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--hc", default="hc")
    ap.add_argument("--session", default=os.environ.get("HC_SESSION", "wooloo-find-history"))
    args = ap.parse_args()
    if args.session == "default":
        sys.exit("refusing to probe the default session")

    conn = Viewer(args.hc, args.session)
    conn.send_plain({"jsonrpc": "2.0", "id": 0, "method": "hello", "params": {"framed": True, "generation": 1}})
    hello = conn.read_plain()
    conn.framed = True
    report = {"core": {k: v for k, v in hello.get("result", {}).items() if k in ("version", "features", "name")}}
    with tempfile.TemporaryDirectory(prefix="wooloo-find-history-") as tmp:
        child = os.path.join(tmp, "child.py")
        with open(child, "w") as f:
            f.write(CHILD)
        run = conn.call("terminal.run", {
            "argv": [sys.executable, child, tmp, str(LINES), json.dumps([[n, q.decode("latin-1")] for n, q in QUERIES])],
            "cwd": tmp, "labels": {"wooloo.probe": "find-history"}, "no_parent": True,
        })
        if "error" in run:
            sys.exit("terminal.run failed: %s" % run["error"])
        terminal = run["result"]["address"]
        try:
            if not wait_file(conn, os.path.join(tmp, "ready"), 120):
                sys.exit("the program never finished printing")
            report["history"] = history_check(conn, terminal)
            report["two_viewers"] = two_viewers(conn, terminal, tmp)
        finally:
            conn.call("terminal.kill", {"terminal": terminal})
            conn.call("terminal.rm", {"terminal": terminal})
    report["verdict"] = verdict(report)
    conn.close()
    json.dump(report, sys.stdout, indent=2)
    print()
    print("\n".join(report["verdict"]), file=sys.stderr)


if __name__ == "__main__":
    main()
