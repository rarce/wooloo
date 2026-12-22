#!/usr/bin/env python3
"""Plays a person typing at the hub terminal: attaches to it with `hc attach` in a pty (a real client, like the app's), types a
draft without pressing Enter, and acts on a timeline. Prints a timestamp for each thing it does.
  draft.py TERMINAL DRAFT TRIGGER_CMD ENTER_AFTER_SECONDS|none TOTAL_SECONDS
TRIGGER_CMD is run (through sh, in the background) 2 s after the draft was typed."""
import fcntl, os, pty, struct, subprocess, sys, termios, time, select
term, draft, trigger, enter_after, total = sys.argv[1:6]
def now(): return f"{time.time():.3f}"
pid, fd = pty.fork()
if pid == 0:
    os.environ["TERM"] = "xterm-256color"
    os.execvp("hc", ["hc", "attach", term])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
start = time.time()
def pump(seconds):
    end = time.time() + seconds
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.1)
        if r:
            try:
                os.read(fd, 65536)
            except OSError:
                return
pump(2)
print(f"{now()} person types the draft {draft!r} (no Enter)", flush=True)
os.write(fd, draft.encode())
pump(2)
print(f"{now()} trigger: {trigger}", flush=True)
subprocess.Popen(["sh", "-c", trigger], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
if enter_after != "none":
    pump(float(enter_after))
    print(f"{now()} person presses Enter", flush=True)
    os.write(fd, b"\r")
pump(max(0.0, float(total) - (time.time() - start)))
print(f"{now()} person detaches", flush=True)
os.write(fd, b"\x1c")
pump(1)
