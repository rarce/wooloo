#!/usr/bin/env python3
"""For checks by hand on a Mac only: the app, its tests and CI never use this.

A stand-in for herdr-core's `hc` whose line can be slow, silent or down, to see what wooloo does
with typing then, without touching the Mac's network. Copied as `hc` into a folder of its own that
only one test app has first in its PATH, it passes everything to the real hc, whose path is in the
file `real` beside it. manual-mac-checks.sh sets it up, and docs/releases/v0.6.0-mac-checks.md has
the steps.

The file `line` beside it says how `hc connect` behaves, and can change at any time:
  normal     nothing changes
  slow 2     what terminals print arrives 2 seconds late; the core's answers do not
  hang       nothing passes in either direction, and the connections stay open
  down       the connections end, and new ones fail
Any other command goes straight to the real hc."""
import collections, os, struct, subprocess, sys, threading, time

here = os.path.dirname(os.path.abspath(__file__))
real = open(os.path.join(here, "real")).read().strip()


def line():
    try:
        words = open(os.path.join(here, "line")).read().split()
    except OSError:
        words = []
    return (words + ["normal"])[0], float(words[1]) if len(words) > 1 else 0


if sys.argv[1:2] != ["connect"]:
    os.execv(real, [real] + sys.argv[1:])
if line()[0] == "down":
    time.sleep(0.2)
    sys.exit("the test line is down")
child = subprocess.Popen([real] + sys.argv[1:], stdin=subprocess.PIPE, stdout=subprocess.PIPE)


def end():
    child.kill()
    os._exit(0)


def write(sink, data):
    while line()[0] == "hang":
        time.sleep(0.02)
    try:
        while data:
            data = data[os.write(sink, data):]
    except OSError:
        end()


def to_core():
    while data := os.read(0, 65536):
        write(child.stdin.fileno(), data)
    end()


answers, printed = collections.deque(), collections.deque()


def from_core():
    """Sorts what the core says: channel 0 has its answers, the others what terminals print and events."""
    source = child.stdout
    answers.append(source.readline())
    while len(head := source.read(9)) == 9:
        channel, _, size = struct.unpack("<IBI", head)
        frame = head + source.read(size)
        if channel == 0:
            answers.append(frame)
        else:
            printed.append((time.monotonic(), frame))
    answers.append(None)


threading.Thread(target=to_core, daemon=True).start()
threading.Thread(target=from_core, daemon=True).start()
while True:
    mode, seconds = line()
    if mode == "down":
        end()
    if mode != "hang":
        while answers:
            frame = answers.popleft()
            if frame is None:
                end()
            write(1, frame)
        while printed and time.monotonic() >= printed[0][0] + (seconds if mode == "slow" else 0):
            write(1, printed.popleft()[1])
    time.sleep(0.003)
