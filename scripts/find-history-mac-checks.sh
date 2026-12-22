#!/bin/zsh
# The Mac checks of #483 (tasks 7.4 and 7.5 of openspec/changes/archive/2026-12-22-terminal-find-v2) in one command:
#
#   scripts/find-history-mac-checks.sh            # both parts
#   scripts/find-history-mac-checks.sh bench      # only the replay and lock-hold numbers
#   scripts/find-history-mac-checks.sh core       # only the checks against a real herdr-core
#
# bench: scripts/core-terminal-bench.sh (Release) and, from its results, the replay of the history a core keeps at its
#   default 5 MB (`find-history-80x24`, `find-history-200x60`) beside the 2,000-line tab switch. Its `emulate` stage writes
#   the whole paint in one call, so its max is the longest time the presentation lock can be held while a candidate's paint
#   is fed in one drain pass (task 7.4b): more than one frame (16 ms) means the candidate must be fed in slices.
# core: starts a private herdr-core (own XDG dirs, never your sessions), runs scripts/core_find_history_probe.py against it
#   and stops it: what the core does with `history: 50000` and with output beyond `history_mb`, and, with a displayed viewer
#   and a candidate on one terminal, whether XTGETTCAP, a kitty graphics query and a cursor position request reach the
#   displayed viewer (branch (a) of D7) or only the candidate (branch (b)), how many focus events (1004) the program gets and
#   the size it sees.
#
# Not covered here (by hand, task 7.5): a real 5 MB history in a pane and a new ⌘F that finds older lines and shows the grown
# note; vim and a mouse-mode TUI in front while the try runs; switching tabs and back.
set -euo pipefail
unsetopt BG_NICE

root=${0:A:h:h}
part=${1:-all}
[[ $part == all || $part == bench || $part == core ]] || { echo "Usage: $0 [bench|core]" >&2; exit 2; }
out=$root/build/perf/find-history-$(date +%Y%m%d-%H%M%S)
mkdir -p $out

if [[ $part == all || $part == bench ]]; then
    echo "== bench: replay of a deeper attach and the longest lock hold =="
    WOOLOO_BENCH_COLS=200 WOOLOO_BENCH_ROWS=60 $root/scripts/core-terminal-bench.sh --no-baseline 2>&1 | tee $out/bench.txt \
        | grep -E "scenario|find-history|tab-switch|Results|fail" || true
    results=$(sed -n 's/^Results: //p' $out/bench.txt | tail -1)
    if [[ -n $results && -f $results ]]; then
        python3 - $results <<'PY' | tee $out/lock-hold.txt
import json, sys
rows = {}
for line in open(sys.argv[1]):
    try:
        record = json.loads(line)
    except ValueError:
        continue
    if record.get("stage") == "emulate" and (record.get("scenario", "").startswith("find-history") or record.get("scenario", "").startswith("tab-switch")):
        rows[record["scenario"]] = record
print("longest presentation-lock hold if a paint is fed in one pass (emulate stage, one write of the whole paint):")
for name, r in sorted(rows.items()):
    over = " <- more than a frame: feed a candidate in slices" if name.startswith("find-history") and r["max_us"] > 16000 else ""
    print("  %-22s p50 %9.1f us   max %9.1f us   %7d bytes%s" % (name, r["p50_us"], r["max_us"], r.get("bytes_per_frame", 0), over))
PY
    fi
fi

if [[ $part == all || $part == core ]]; then
    echo "== core: history, queries, focus and size with two viewers on one terminal =="
    resolve_hc() {
        if [[ -n ${WOOLOO_HC:-} && -x ${WOOLOO_HC} ]]; then echo "$WOOLOO_HC"; return 0; fi
        command -v hc && return 0
        for candidate in "$HOME/.local/bin/hc" \
            "$HOME/.local/share/herdr-core/active/Herdr Core.app/Contents/MacOS/herdr-core" \
            "$HOME/.local/share/herdr-core/current/Contents/MacOS/herdr-core"; do
            [[ -x $candidate ]] && { echo "$candidate"; return 0; }
        done
        return 1
    }
    hc=$(resolve_hc) || { echo "herdr-core (hc) not found" >&2; exit 1; }
    echo "hc: $hc ($($hc --version 2>/dev/null || echo unknown))"
    session=wooloo-find-history
    private_root=$(mktemp -d /tmp/wfh.XXXXXX)
    chmod 700 $private_root
    export XDG_CONFIG_HOME=$private_root/c XDG_STATE_HOME=$private_root/s XDG_RUNTIME_DIR=$private_root/r
    mkdir -m 700 $XDG_CONFIG_HOME $XDG_STATE_HOME $XDG_RUNTIME_DIR
    unset HC_SOCKET
    sock=$XDG_RUNTIME_DIR/herdr-core/$session.sock
    started=0
    # The core is stopped only if its socket is the private one made here and is ours (as core-terminal-e2e.sh does).
    verify_socket() {
        python3 - $private_root $sock <<'PYOWNER'
import os, stat, sys
root, sock = sys.argv[1:]
for path in (root, os.path.dirname(sock), sock):
    info = os.lstat(path)
    if info.st_uid != os.getuid() or stat.S_ISLNK(info.st_mode):
        raise SystemExit("Not a private owned path: " + path)
    if path != sock and info.st_mode & 0o077:
        raise SystemExit("Directory is not private: " + path)
if not stat.S_ISSOCK(os.lstat(sock).st_mode):
    raise SystemExit("Not a socket")
PYOWNER
    }
    # (`status` is read-only in zsh: the exit code goes in `rc`.)
    cleanup() {
        local rc=$?
        trap - EXIT INT TERM
        if [[ $started == 1 ]]; then
            if verify_socket && env -u HC_SOCKET HC_SESSION=$session $hc server stop > /dev/null 2>&1; then
                rm -rf -- $private_root
            else
                echo "Could not stop the private core; left in $private_root" >&2
                (( rc == 0 )) && rc=1
            fi
        else
            rm -rf -- $private_root
        fi
        exit $rc
    }
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    if env -u HC_SOCKET HC_SESSION=$session $hc server start > $out/server.log 2>&1; then
        started=1
    else
        echo "The private core did not start; see $out/server.log" >&2
        exit 1
    fi
    for _ in {1..100}; do [[ -S $sock ]] && break; python3 -c 'import time; time.sleep(0.1)'; done
    [[ -S $sock ]] || { echo "The private core did not start; see $out/server.log" >&2; exit 1; }
    env -u HC_SOCKET HC_SESSION=$session python3 $root/scripts/core_find_history_probe.py --hc $hc --session $session \
        > $out/probe.json 2> $out/verdict.txt || { cat $out/verdict.txt >&2; echo "The probe failed" >&2; exit 1; }
    echo "--- verdict (full report: $out/probe.json) ---"
    cat $out/verdict.txt
fi
echo
echo "Everything is in $out. Paste bench.txt/lock-hold.txt and verdict.txt (or probe.json) into the PR."
