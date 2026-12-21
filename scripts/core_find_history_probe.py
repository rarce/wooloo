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
  terminal, as wooloo's candidate is. In round 1 B's paint is held half way (its credit is withheld: a stuck viewer, where
  zeros on B only mean "queued"); in round 2 B has read its whole paint, and round 2 is the one that decides D7's branch.
  The program in the terminal sends XTGETTCAP, a kitty graphics query and a cursor position request in each round; the
  report says which viewer's stream each query came out on and what the program got back from the core. It also counts the
  focus events (`ESC [ I`, `ESC [ O`, mode 1004) the program got in each phase (A's FOCUS 1, B's attach, round 1, B's release,
  round 2, A's FOCUS 0), so each event has a cause, and the size it saw.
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
            capture.append({"t": time.time(), "tag": tag, "data": os.read(fd, 4096).decode("latin-1")})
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
for rnd in (1, 2, 3):
    while not os.path.exists(os.path.join(tmp, "go-%d" % rnd)):
        tag = "idle"; drain(0.1)
    sizes = []
    for name, q in (queries if rnd < 3 else []):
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
    marks = []  # (phase, time): a chunk the program read belongs to the last phase that began before it

    def phase(name):
        marks.append((name, time.time()))

    phase("start")
    a_result, error = attach(conn, terminal, 2000)
    if error:
        return {"error": {"viewer_a": error}}
    a = a_result["channel"]
    wait_until(conn, lambda: PAINT_END in bytes_of(conn, a), 30)
    phase("a_focus_in")
    conn.send_frame(a, FOCUS, bytes([1]))  # the displayed viewer is focused
    conn.pump(1.0)
    at = {"a": len(bytes_of(conn, a))}

    # Round 1: B's paint is held half way, as a candidate that is still being painted.
    # (Credit for what arrived before the reply was read is already sent; the rest of the paint stalls when the window is spent.)
    phase("b_attach")
    b_result, error = attach(conn, terminal, 50000)
    if error:
        return {"error": {"viewer_b": error}}
    b = b_result["channel"]
    conn.held.add(b)
    conn.pump(1.0)
    at["b"] = len(bytes_of(conn, b))
    report["b_paint_held_bytes"] = at["b"]
    report["b_paint_complete_while_held"] = PAINT_END in bytes_of(conn, b)
    phase("round1")
    open(os.path.join(tmp, "go-1"), "w").close()
    wait_file(conn, os.path.join(tmp, "done-1"), 30)
    round1 = {"a": bytes_of(conn, a)[at["a"]:], "b": bytes_of(conn, b)[at["b"]:]}

    # Round 2: B has read its whole paint.
    phase("b_release")
    conn.release(b)
    wait_until(conn, lambda: PAINT_END in bytes_of(conn, b), 60)
    conn.pump(0.5)
    at["a"], at["b"] = len(bytes_of(conn, a)), len(bytes_of(conn, b))
    phase("round2")
    open(os.path.join(tmp, "go-2"), "w").close()
    wait_file(conn, os.path.join(tmp, "done-2"), 30)
    round2 = {"a": bytes_of(conn, a)[at["a"]:], "b": bytes_of(conn, b)[at["b"]:]}

    phase("a_focus_out")
    conn.send_frame(a, FOCUS, bytes([0]))  # focus leaves the displayed viewer
    conn.pump(1.0)
    phase("end")
    open(os.path.join(tmp, "go-3"), "w").close()
    wait_file(conn, os.path.join(tmp, "done-3"), 30)

    final = json.load(open(os.path.join(tmp, "done-3")))
    done1, done2 = json.load(open(os.path.join(tmp, "done-1"))), json.load(open(os.path.join(tmp, "done-2")))
    replies = {}
    for item in final["capture"]:
        if item["tag"] != "idle":
            replies[item["tag"]] = replies.get(item["tag"], "") + item["data"]
    for name, rounds in (("round1_b_held", ("round1", round1)), ("round2_b_complete", ("round2", round2))):
        tag, seen = rounds
        table = []
        for query, bytes_ in QUERIES:
            got = replies.get("%s:%s" % (tag, query), "")
            table.append({"query": query, "forwarded_to_a": count(seen["a"], bytes_), "forwarded_to_b": count(seen["b"], bytes_),
                          "program_got_from_core": got.encode("unicode_escape").decode()})
        report["queries_" + name] = table
    report["focus_events_by_phase"] = focus_by_phase(final["capture"], marks)
    report["program_saw_size"] = {"asked": [COLS, ROWS], "round1": done1["sizes"], "round2": done2["sizes"]}
    return report


def focus_by_phase(capture, marks):
    """Counts of `ESC [ I` and `ESC [ O` the program read, by the phase they arrived in."""
    phases = {}
    for item in capture:
        name = None
        for mark, at in marks:
            if at <= item["t"]:
                name = mark
        if name is None:
            continue
        entry = phases.setdefault(name, {"focus_in": 0, "focus_out": 0})
        entry["focus_in"] += item["data"].count("\x1b[I")
        entry["focus_out"] += item["data"].count("\x1b[O")
    return phases


def branch(table):
    """Which of D7's branches a table of forwarded queries shows, leaving out what the core answered itself."""
    rows = [r for r in table if not (r["forwarded_to_a"] == 0 and r["forwarded_to_b"] == 0 and r["program_got_from_core"])]
    answered = [r["query"] for r in table if r not in rows]
    if not rows:
        return "the core answered every query itself: nothing to decide", answered
    if all(r["forwarded_to_a"] >= 1 for r in rows):
        return "branch (a): the displayed viewer A gets the queries (B got %s)" % [r["forwarded_to_b"] for r in rows], answered
    if all(r["forwarded_to_a"] == 0 and r["forwarded_to_b"] >= 1 for r in rows):
        return "branch (b): ONLY the candidate B gets the queries: it swallows them (see D7 for the options)", answered
    return "mixed: %s" % json.dumps(rows), answered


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
    if "error" in two:
        lines.append("two viewers: %s" % json.dumps(two["error"]))
        return lines
    if two.get("b_paint_complete_while_held"):
        lines.append("NOTE: B's paint finished although its credit was withheld, so round 1 did not have a paint half way.")
    # Round 2 (B has read its whole paint) decides D7's branch. Round 1 is a stuck viewer: zeros on B only mean "queued".
    for name, label in (("queries_round2_b_complete", "round 2 (decides)"), ("queries_round1_b_held", "round 1 (B stuck, informational)")):
        table = two.get(name)
        if table:
            text, answered = branch(table)
            lines.append("queries, %s: %s%s" % (label, text, "; answered by the core itself: %s" % answered if answered and "nothing to decide" not in text else ""))
    if "focus_events_by_phase" in two:
        phases = two["focus_events_by_phase"]
        lines.append("focus events the program read, by phase: %s" % json.dumps(phases))
        expected = {"a_focus_in": ("focus_in", 1), "a_focus_out": ("focus_out", 1)}
        stray = []
        # A phase where the program read nothing is not in `phases`: the expected ones are compared all the same.
        for phase in sorted(set(phases) | set(expected)):
            entry = phases.get(phase, {"focus_in": 0, "focus_out": 0})
            for kind in ("focus_in", "focus_out"):
                want = 1 if expected.get(phase, (None, 0))[0] == kind else 0
                if entry[kind] != want:
                    stray.append("%s %s: %d (expected %d)" % (phase, kind, entry[kind], want))
        lines.append("focus: " + ("only A's FOCUS frames reached the program" if not stray else "UNEXPECTED, attributed to the phase they arrived in: " + "; ".join(stray)))
    size = two.get("program_saw_size")
    if size:
        seen = [x for x in size["round1"] + size["round2"]]
        wrong = [x for x in seen if x != size["asked"]]
        lines.append("size: %s" % ("always %dx%d" % tuple(size["asked"]) if not wrong else "DIFFERED: %s" % wrong))
    return lines


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--hc", default="hc")
    ap.add_argument("--session", default=os.environ.get("HC_SESSION", "wooloo-find-history"))
    args = ap.parse_args()
    if args.session == "default":
        sys.exit("refusing to probe the default session")
    runtime = os.environ.get("XDG_RUNTIME_DIR", "")
    if not (runtime.startswith("/tmp/wfh.") or runtime.startswith("/private/tmp/")):
        sys.exit("refusing to run unless XDG_RUNTIME_DIR is a private temporary directory (/tmp/wfh.* or /private/tmp/*): %r" % runtime)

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
