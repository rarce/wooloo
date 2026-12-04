#!/bin/zsh
# Measures the live herdr-core terminal and Space-switching pipeline end to end: starts an
# isolated herdr-core session, opens an optimized wooloo build on it with metrics enabled,
# runs output, input, tab-switch, Space-switch, split and resize workloads, and summarizes
# latencies and internal Core spans.
#
#   scripts/core-terminal-e2e.sh [workload...]
#
# Default workloads: ascii color unicode typing burst keys tabs spaces split resize.
set -euo pipefail
unsetopt BG_NICE

root=${0:A:h:h}
session=${WOOLOO_CORE_E2E_SESSION:-wooloo-core-perf}
derived=${WOOLOO_DERIVED_DATA:-$root/build/DerivedData}
[[ -z $session || $session == default || $session == *[^a-zA-Z0-9_-]* ]] && { echo "Refusing to use the primary herdr-core session" >&2; exit 1; }

resolve_hc() {
    if [[ -n ${WOOLOO_HC:-} && -x ${WOOLOO_HC} ]]; then
        echo "$WOOLOO_HC"
        return 0
    fi
    if command -v hc >/dev/null 2>&1; then
        command -v hc
        return 0
    fi
    for candidate in \
        "$HOME/.local/bin/hc" \
        "$HOME/.local/share/herdr-core/active/Herdr Core.app/Contents/MacOS/herdr-core" \
        "$HOME/.local/share/herdr-core/current/Contents/MacOS/herdr-core"; do
        if [[ -x "$candidate" ]]; then
            echo "$candidate"
            return 0
        fi
    done
    return 1
}

hc=$(resolve_hc) || { echo "herdr-core (hc) not found" >&2; exit 1; }
hc_version=$($hc --version 2>/dev/null || echo "unknown")

stream_seconds=${WOOLOO_E2E_SECONDS:-5}
[[ $stream_seconds == <-> && $stream_seconds -gt 0 ]] || { echo "WOOLOO_E2E_SECONDS must be a positive integer" >&2; exit 2; }
workloads=(ascii color unicode typing burst keys keys-under-load tabs spaces split resize)
(( $# )) && workloads=($@)

mode=${WOOLOO_CORE_E2E_MODE:-all}
if [[ $mode == all ]]; then
    for variant in active observer promotion; do
        env -u HC_SOCKET WOOLOO_CORE_E2E_MODE="$variant" "$0" "$@"
    done
    exit 0
fi
[[ $mode == active || $mode == observer || $mode == promotion ]] || { echo "Invalid mode" >&2; exit 2; }
load=${WOOLOO_E2E_LOAD:-0}
[[ $load == <-> ]] || { echo "Invalid WOOLOO_E2E_LOAD" >&2; exit 2; }

run=$root/build/perf/core-e2e-$(date +%Y%m%d-%H%M%S)
mkdir -p "$run"
metrics=$run/metrics.jsonl
phases=$run/phases.jsonl
: > "$phases"

python3 "$root/scripts/perf_support.py" "$root" scripts/terminal-perf.py scripts/core-terminal-e2e.sh scripts/perf-resources.py scripts/perf_support.py > "$run/metadata.json"
python3 - "$run/metadata.json" "${WOOLOO_E2E_WINDOW:-1600x1000}" "${WOOLOO_E2E_LOAD:-0}" "${(j:,:)workloads}" "$stream_seconds" "$hc_version" <<'PYMETA'
import json, sys
from pathlib import Path
path = Path(sys.argv[1])
record = json.loads(path.read_text())
record.update(keys_under_load_workers=max(1, int(sys.argv[3])) if int(sys.argv[3]) else 16, schema_version=2, mode=__import__("os").environ.get("WOOLOO_CORE_E2E_MODE", "active"), window=sys.argv[2], load_processes=int(sys.argv[3]), workloads=sys.argv[4],
              stream_seconds=int(sys.argv[5]), hc_version=sys.argv[6])
path.write_text(json.dumps(record) + "\n")
PYMETA
now_ms() { python3 -c 'import time; print(int(time.time() * 1000))'; }

echo "Building wooloo (Release, WOOLOO_PROBES) — run directory: $run"
if ! xcodebuild build-for-testing -disableAutomaticPackageResolution -skipPackageUpdates -project "$root/wooloo.xcodeproj" -scheme wooloo -configuration Release \
        -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" ONLY_ACTIVE_ARCH=YES \
        CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= ENABLE_TESTABILITY=YES \
        SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) WOOLOO_PROBES' \
        > "$run/build.log" 2>&1; then
    grep -E "error:" "$run/build.log" | head -20
    echo "Build failed; see $run/build.log" >&2
    exit 1
fi
app="$derived/Build/Products/Release/wooloo.app/Contents/MacOS/wooloo"

python3 "$root/scripts/terminal-perf.py" workloads "$run"
python3 - "$run" <<'PYSLICE'
from pathlib import Path
import sys
run = Path(sys.argv[1])
for name in ("color", "unicode"):
    raw = (run / f"{name}.txt").read_bytes()[:20000]
    cut = raw.rfind(b"\n")
    (run / f"{name}-20k.txt").write_bytes(raw[: cut + 1] if cut >= 0 else raw)
PYSLICE

# Two disposable git repositories so Space switches also exercise WorkspaceFiles / git bar.
for name in repo-a repo-b; do
    repo="$run/$name"
    mkdir -p "$repo/src"
    printf "# %s\n" "$name" > "$repo/README.md"
    printf "let name = \"%s\"\n" "$name" > "$repo/src/main.swift"
    git -C "$repo" init -q
    git -C "$repo" -c user.name="wooloo-bench" -c user.email="bench@example.com" add .
    git -C "$repo" -c user.name="wooloo-bench" -c user.email="bench@example.com" commit -q -m "init $name"
    printf "// dirty change in %s\n" "$name" >> "$repo/src/main.swift"
done

cat > "$run/core_ctl.py" <<'PYCTL'
import argparse, json, os, select, struct, subprocess, sys, time
from pathlib import Path

DATA, CREDIT, CLOSE, RESIZE, FOCUS, FACTS, AUTOMATIC_INPUT = range(7)

class CoreClient:
    def __init__(self, hc, session):
        if session == "default" or not os.environ.get("XDG_RUNTIME_DIR", "").startswith("/tmp/wce."):
            raise RuntimeError("private core environment required")
        env = {k: v for k, v in os.environ.items() if k != "HC_SOCKET"}
        self.proc = subprocess.Popen(
            [hc, "connect", "--session", session],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env,
        )
        self.buf = b""
        self.next_id = 1
        self.pending = {}
        self.channels = {}
        self.send_plain({"jsonrpc": "2.0", "id": 0, "method": "hello", "params": {"framed": True, "generation": 1}})
        hello = self.read_plain(15)
        if "error" in hello:
            raise RuntimeError(f"hello failed: {hello}")

    def send_plain(self, obj):
        self.proc.stdin.write((json.dumps(obj) + "\n").encode())
        self.proc.stdin.flush()

    def read_plain(self, timeout=15):
        end = time.time() + timeout
        while b"\n" not in self.buf:
            rem = end - time.time()
            if rem <= 0 or not select.select([self.proc.stdout], [], [], rem)[0]:
                raise TimeoutError("plain handshake timed out")
            chunk = os.read(self.proc.stdout.fileno(), 65536)
            if not chunk:
                raise RuntimeError("hc connect closed: " + self.proc.stderr.read().decode())
            self.buf += chunk
        line, self.buf = self.buf.split(b"\n", 1)
        return json.loads(line)

    def send_frame(self, channel, kind, payload=b""):
        self.proc.stdin.write(struct.pack("<IBI", channel, kind, len(payload)) + payload)
        self.proc.stdin.flush()

    def pump(self, timeout=0.1):
        end = time.time() + timeout
        while True:
            while len(self.buf) >= 9:
                ch, kind, length = struct.unpack("<IBI", self.buf[:9])
                if len(self.buf) < 9 + length:
                    break
                payload, self.buf = self.buf[9:9 + length], self.buf[9 + length:]
                if ch == 0 and kind == DATA:
                    msg = json.loads(payload)
                    if "id" in msg:
                        self.pending[msg["id"]] = msg
                elif kind == DATA:
                    self.channels.setdefault(ch, bytearray()).extend(payload)
                    self.send_frame(ch, CREDIT, struct.pack("<I", len(payload)))
            rem = end - time.time()
            if rem <= 0 or not select.select([self.proc.stdout], [], [], rem)[0]:
                return
            chunk = os.read(self.proc.stdout.fileno(), 65536)
            if not chunk:
                return
            self.buf += chunk

    def call(self, method, params=None, timeout=15):
        ident = self.next_id
        self.next_id += 1
        msg = {"jsonrpc": "2.0", "id": ident, "method": method, "params": params or {}}
        self.send_frame(0, DATA, json.dumps(msg).encode())
        end = time.time() + timeout
        while ident not in self.pending:
            if time.time() > end:
                raise TimeoutError(f"timed out waiting for {method}")
            self.pump(0.1)
        res = self.pending.pop(ident)
        if "error" in res:
            raise RuntimeError(f"{method} error: {res['error']}")
        return res["result"]

    def close(self):
        try:
            self.proc.stdin.close()
        except OSError:
            pass
        self.proc.wait(timeout=10)

def make_doc(t_a1, t_a2, t_b1, repo_a, repo_b, t_split=None):
    if t_split:
        root_a1 = {
            "id": "tb-a1", "type": "row",
            "children": [
                {"id": "p-a1", "type": "block", "size": {"weight": 0.5}, "content": {"terminal": t_a1}},
                {"id": "p-split", "type": "block", "size": {"weight": 0.5}, "content": {"terminal": t_split}},
            ],
        }
    else:
        root_a1 = {
            "id": "tb-a1", "type": "row",
            "children": [{"id": "p-a1", "type": "block", "content": {"terminal": t_a1}}],
        }
    return {
        "spaces": [
            {
                "id": "sp-a", "name": "repo-a", "folder": repo_a,
                "tabs": [
                    {"id": "tb-a1", "name": "main", "root": root_a1},
                    {"id": "tb-a2", "name": "unicode", "root": {
                        "id": "tb-a2", "type": "row",
                        "children": [{"id": "p-a2", "type": "block", "content": {"terminal": t_a2}}],
                    }},
                ],
            },
            {
                "id": "sp-b", "name": "repo-b", "folder": repo_b,
                "tabs": [
                    {"id": "tb-b1", "name": "other", "root": {
                        "id": "tb-b1", "type": "row",
                        "children": [{"id": "p-b1", "type": "block", "content": {"terminal": t_b1}}],
                    }},
                ],
            },
        ]
    }

def set_herdr_app(client, value):
    cur = client.call("doc.get", {"name": "herdr-app"})
    client.call("doc.set", {"name": "herdr-app", "value": value, "version": cur.get("version", 0)})

def run_in_terminal(client, terminal, cmd):
    client.call("terminal.send", {"terminal": terminal, "text": cmd, "force": True})

def wait_marker(client, terminal, marker, timeout):
    end = time.time() + timeout
    while time.time() < end:
        text = client.call("terminal.read", {"terminal": terminal, "lines": 200}).get("text", "")
        if any(line.strip() == marker for line in text.splitlines()):
            time.sleep(0.2)
            stable = client.call("terminal.read", {"terminal": terminal, "lines": 200}).get("text", "")
            if stable == text:
                return
        time.sleep(0.1)
    raise TimeoutError(f"marker {marker} did not appear in {terminal}")

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--hc", required=True)
    p.add_argument("--session", required=True)
    p.add_argument("--state", required=True)
    sub = p.add_subparsers(dest="cmd", required=True)
    s_setup = sub.add_parser("setup")
    s_setup.add_argument("--repo-a", required=True)
    s_setup.add_argument("--repo-b", required=True)
    s_run = sub.add_parser("run")
    s_run.add_argument("terminal")
    s_run.add_argument("command")
    s_run.add_argument("--marker")
    s_run.add_argument("--timeout", type=float, default=180)
    s_wait = sub.add_parser("wait")
    s_wait.add_argument("terminal")
    s_wait.add_argument("--marker", required=True)
    s_wait.add_argument("--timeout", type=float, default=180)
    s_keys = sub.add_parser("keys")
    s_keys.add_argument("terminal")
    s_keys.add_argument("key", nargs="+")
    sub.add_parser("split-on")
    sub.add_parser("split-off")
    sub.add_parser("teardown")
    args = p.parse_args()

    c = CoreClient(args.hc, args.session)
    state_path = Path(args.state)
    try:
        if args.cmd == "setup":
            prev_doc = c.call("doc.get", {"name": "herdr-app"})
            t_a1 = c.call("terminal.run", {"size": {"cols": 129, "rows": 50}, "no_parent": True, "keep": False, "cwd": args.repo_a, "labels": {"herdr.space": "sp-a"}})["address"]
            t_a2 = c.call("terminal.run", {"size": {"cols": 129, "rows": 50}, "no_parent": True, "keep": False, "cwd": args.repo_a, "labels": {"herdr.space": "sp-a"}})["address"]
            t_b1 = c.call("terminal.run", {"size": {"cols": 129, "rows": 50}, "no_parent": True, "keep": False, "cwd": args.repo_b, "labels": {"herdr.space": "sp-b"}})["address"]
            doc = make_doc(t_a1, t_a2, t_b1, args.repo_a, args.repo_b)
            set_herdr_app(c, doc)
            state = {"t_a1": t_a1, "t_a2": t_a2, "t_b1": t_b1, "repo_a": args.repo_a, "repo_b": args.repo_b,
                     "prev_doc": prev_doc.get("value")}
            state_path.write_text(json.dumps(state))
            print(f"{t_a1} {t_a2} {t_b1}")
        elif args.cmd == "run":
            run_in_terminal(c, args.terminal, args.command)
            if args.marker:
                wait_marker(c, args.terminal, args.marker, args.timeout)
        elif args.cmd == "wait":
            wait_marker(c, args.terminal, args.marker, args.timeout)
        elif args.cmd == "keys":
            c.call("terminal.keys", {"terminal": args.terminal, "keys": args.key})
        elif args.cmd == "split-on":
            state = json.loads(state_path.read_text())
            t_split = c.call("terminal.run", {"size": {"cols": 129, "rows": 50}, "no_parent": True, "keep": False, "cwd": state["repo_a"], "labels": {"herdr.space": "sp-a"}})["address"]
            state["t_split"] = t_split
            state_path.write_text(json.dumps(state))
            set_herdr_app(c, make_doc(state["t_a1"], state["t_a2"], state["t_b1"], state["repo_a"], state["repo_b"], t_split=t_split))
            print(t_split)
        elif args.cmd == "split-off":
            state = json.loads(state_path.read_text())
            t_split = state.pop("t_split", None)
            set_herdr_app(c, make_doc(state["t_a1"], state["t_a2"], state["t_b1"], state["repo_a"], state["repo_b"]))
            if t_split:
                for method in ("terminal.kill", "terminal.rm"):
                    try:
                        c.call(method, {"terminal": t_split})
                    except Exception:
                        pass
            state_path.write_text(json.dumps(state))
        elif args.cmd == "teardown":
            if state_path.exists():
                state = json.loads(state_path.read_text())
                if state.get("prev_doc") is not None:
                    try:
                        set_herdr_app(c, state["prev_doc"])
                    except Exception:
                        pass
                for k in ("t_a1", "t_a2", "t_b1", "t_split"):
                    addr = state.get(k)
                    if addr:
                        for method in ("terminal.kill", "terminal.rm"):
                            try:
                                c.call(method, {"terminal": addr})
                            except Exception:
                                pass
    finally:
        c.close()

if __name__ == "__main__":
    main()
PYCTL

started_server=0
app_pid=
private_root=$(mktemp -d /tmp/wce.XXXXXX)
trap 'rm -rf -- "$private_root"' EXIT
chmod 700 "$private_root"
export XDG_CONFIG_HOME="$private_root/c" XDG_STATE_HOME="$private_root/s" XDG_RUNTIME_DIR="$private_root/r"
mkdir -m 700 "$XDG_CONFIG_HOME" "$XDG_STATE_HOME" "$XDG_RUNTIME_DIR"
mkdir -m 700 "$XDG_CONFIG_HOME/herdr-core"
printf 'notes = false\ndraft_wait = 0\n' > "$XDG_CONFIG_HOME/herdr-core/config.toml"
unset HC_SOCKET
sock_path="$XDG_RUNTIME_DIR/herdr-core/$session.sock"
# hc 0.1.23 uses an eight-hex-digit holder ID. Check bytes, not shell characters.
python3 - "$sock_path" <<'PYPATH'
import os, sys
p = sys.argv[1].removesuffix('.sock') + '.holder.00000000.sock'
if len(os.fsencode(p)) > 103:
    raise SystemExit(f"holder socket exceeds 103 bytes: {p}")
PYPATH
load_pids=()
resource_pid=
verify_socket() {
    python3 - "$private_root" "$sock_path" <<'PYOWNER'
import os, stat, sys
root, sock = sys.argv[1:]
for path in (root, os.path.dirname(sock), sock):
    info = os.lstat(path)
    if info.st_uid != os.getuid() or stat.S_ISLNK(info.st_mode):
        raise SystemExit(f"Not a private owned path: {path}")
    if path != sock and info.st_mode & 0o077:
        raise SystemExit(f"Directory is not private: {path}")
if not stat.S_ISSOCK(os.lstat(sock).st_mode):
    raise SystemExit("Not a socket")
PYOWNER
}

cleanup() {
    local cleanup_status=$?
    trap - EXIT INT TERM
    for pid in $load_pids; do kill "$pid" 2>/dev/null || true; done
    for pid in $load_pids; do wait "$pid" 2>/dev/null || true; done
    [[ -n $resource_pid ]] && kill "$resource_pid" 2>/dev/null || true
    [[ -n $app_pid ]] && kill "$app_pid" 2>/dev/null || true
    [[ -n $app_pid ]] && wait "$app_pid" 2>/dev/null || true
    if [[ -f "$run/state.json" ]]; then
        verify_socket && env -u HC_SOCKET python3 "$run/core_ctl.py" --hc "$hc" --session "$session" --state "$run/state.json" teardown > /dev/null 2>&1 || true
    fi
    if [[ $started_server == 1 ]]; then
        if ! (verify_socket && env -u HC_SOCKET HC_SESSION="$session" "$hc" server stop) > /dev/null 2>&1; then
            echo "Failed to stop test herdr-core server $session" >&2
            cleanup_status=1
        fi
    fi
    (( cleanup_status == 0 )) && rm -rf -- "$private_root"
    exit $cleanup_status
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ ! -S "$sock_path" ]]; then
    env -u HC_SOCKET HC_SESSION="$session" "$hc" server start > "$run/server.log" 2>&1 || true
    started_server=1
    for _ in {1..100}; do
        [[ -S "$sock_path" ]] && break
        python3 -c 'import time; time.sleep(0.1)'
    done
fi
[[ -S "$sock_path" ]] || { echo "herdr-core socket missing at $sock_path" >&2; exit 1; }

verify_socket
python3 - "$run/metadata.json" "$private_root" "$sock_path" <<'PYISOLATION'
import json, os, sys
from pathlib import Path
path = Path(sys.argv[1])
record = json.loads(path.read_text())
record['isolation'] = dict(root=sys.argv[2], socket=sys.argv[3],
    holder_socket_bytes=len(os.fsencode(sys.argv[3].removesuffix('.sock') + '.holder.00000000.sock')),
    hc_socket_unset='HC_SOCKET' not in os.environ)
path.write_text(json.dumps(record) + '\n')
PYISOLATION
terminals=$(env -u HC_SOCKET python3 "$run/core_ctl.py" --hc "$hc" --session "$session" --state "$run/state.json" setup --repo-a "$run/repo-a" --repo-b "$run/repo-b")
t_a1=${terminals%% *}
rest=${terminals#* }
t_a2=${rest%% *}
t_b1=${rest#* }
echo "Core session $session ($hc_version): t_a1=$t_a1 t_a2=$t_a2 t_b1=$t_b1"

ctl() {
    verify_socket
    env -u HC_SOCKET python3 "$run/core_ctl.py" --hc "$hc" --session "$session" --state "$run/state.json" "$@"
}

# Wait briefly for shells to initialize before populating history / launching wooloo.
python3 -c 'import time; time.sleep(0.8)'
ctl run "$t_a2" "clear; cat $run/unicode-20k.txt; printf '\\033[0m\\nWOOLOO_%s_%s\\n' SENTINEL a2" --marker WOOLOO_SENTINEL_a2
ctl run "$t_b1" "clear; cat $run/color-20k.txt; printf '\\033[0m\\nWOOLOO_%s_%s\\n' SENTINEL b1" --marker WOOLOO_SENTINEL_b1
ctl run "$t_a1" "clear; cat $run/color-20k.txt; printf '\\033[0m\\nWOOLOO_%s_%s\\n' SENTINEL a1" --marker WOOLOO_SENTINEL_a1

env -u HC_SOCKET WOOLOO_PROBE_SINGLE_STEP=1 WOOLOO_CORE_E2E_MODE="$mode" WOOLOO_CORE_SESSION="$session" WOOLOO_METRICS_FILE="$metrics" WOOLOO_TYPING_PROBE=1 WOOLOO_DISABLE_UPDATES=1 \
    WOOLOO_WINDOW_SIZE=${WOOLOO_E2E_WINDOW:-1600x1000} \
    "$app" -ApplePersistenceIgnoreState YES > "$run/app.log" 2>&1 &
app_pid=$!
python3 "$root/scripts/perf-resources.py" --pid "$app_pid" --interval 0.5 \
    --out "$run/resources.jsonl" > "$run/resources-summary.json" &
resource_pid=$!

for _ in {1..300}; do
    grep -q '"e":"draw"' "$metrics" 2>/dev/null && break
    python3 -c 'import time; time.sleep(0.1)'
done
grep -q '"e":"draw"' "$metrics" 2>/dev/null || { echo "wooloo never drew a live core surface" >&2; exit 1; }
osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $app_pid) to true" 2>/dev/null || true
python3 -c 'import time; time.sleep(1.5)'

play="python3 $root/scripts/terminal-perf.py play"

start_workers() {
    local count=$1
    for ((i=0; i<count; i++)); do
        yes > /dev/null &
        load_pids+=($!)
    done
    for pid in $load_pids; do
        kill -0 "$pid"
        [[ $(ps -o comm= -p "$pid") == *yes* ]] || { echo "Load worker failed" >&2; exit 1; }
    done
}
stop_workers() {
    for pid in $load_pids; do kill "$pid" 2>/dev/null || true; done
    for pid in $load_pids; do wait "$pid" 2>/dev/null || true; done
    load_pids=()
}

for workload in $workloads; do
    stop_workers
    workers=$load
    [[ $workload == keys ]] && workers=0
    if [[ $workload == keys-under-load && $workers == 0 ]]; then workers=16; fi
    start_workers "$workers"
    if [[ $workload == keys || $workload == keys-under-load ]]; then
        echo "Running keys"
        ctl run "$t_a1" "clear; printf 'READY_KEYS\\n'; cat" --marker READY_KEYS
        if [[ $mode != active ]]; then
            notifyutil -p dev.wooloo.ui-probe.reset-input
        fi
        python3 -c 'import time; time.sleep(0.7)'
        start=$(now_ms)
        notifyutil -p dev.wooloo.typing-probe
        python3 -c 'import time; time.sleep(11.5)'
        echo "{\"name\":\"$workload\",\"start_ms\":$start,\"end_ms\":$(now_ms)}" >> "$phases"
        for pid in $load_pids; do kill "$pid"; done
        for pid in $load_pids; do wait "$pid" 2>/dev/null || true; done
        load_pids=()
        ctl keys "$t_a1" ctrl+c
        python3 -c 'import time; time.sleep(0.5)'
        continue
    fi
    if [[ $workload == tabs || $workload == spaces ]]; then
        echo "Running $workload ($mode)"
        start=$(now_ms)
        for ((index=0; index<20; index++)); do
            target=$t_a1
            if (( index % 2 == 0 )); then
                [[ $workload == tabs ]] && target=$t_a2 || target=$t_b1
            fi
            fixture=color
            if [[ $workload == tabs ]] && (( index % 2 == 0 )); then fixture=unicode; fi
            marker="WOOLOO_SENTINEL_${workload}_$index"
            # The destination is hidden. Its unique token must be stable before the gesture.
            ctl run "$target" "clear; cat $run/$fixture-20k.txt; printf '\\033[0m\\nWOOLOO_%s_%s_%s\\n' SENTINEL $workload $index" --marker "$marker"
            notifyutil -p "dev.wooloo.ui-probe.$workload"
            python3 -c 'import time; time.sleep(0.6)'
        done
        echo "{\"name\":\"$workload\",\"start_ms\":$start,\"end_ms\":$(now_ms)}" >> "$phases"
        continue
    fi
    if [[ $workload == split ]]; then
        echo "Running split"
        t_split=$(ctl split-on)
        python3 -c 'import time; time.sleep(1.2)'
        start=$(now_ms)
        ctl run "$t_split" "clear; $play $run/color.txt --lines-per-second 250 --seconds $stream_seconds; printf 'WOOLOO_%s_%s\\n' DONE right"
        ctl run "$t_a1" "clear; $play $run/ascii.txt --lines-per-second 250 --seconds $stream_seconds; printf 'WOOLOO_%s_%s\\n' DONE left"
        ctl wait "$t_a1" --marker WOOLOO_DONE_left --timeout 180
        ctl wait "$t_split" --marker WOOLOO_DONE_right --timeout 180
        python3 -c 'import time; time.sleep(1.5)'
        echo "{\"name\":\"split\",\"start_ms\":$start,\"end_ms\":$(now_ms)}" >> "$phases"
        ctl split-off
        python3 -c 'import time; time.sleep(1.0)'
        continue
    fi
    if [[ $workload == resize ]]; then
        echo "Running resize"
        ctl run "$t_a1" "clear; printf 'WOOLOO_%s_%s\\n' START resize; sleep 1; $play $run/ascii.txt --lines-per-second 250 --seconds 7; printf 'WOOLOO_%s_%s\\n' DONE resize" --marker WOOLOO_START_resize
        python3 -c 'import time; time.sleep(1.3)'
        start=$(now_ms)
        notifyutil -p dev.wooloo.ui-probe.resize
        python3 -c 'import time; time.sleep(5.5)'
        echo "{\"name\":\"resize\",\"start_ms\":$start,\"end_ms\":$(now_ms)}" >> "$phases"
        ctl wait "$t_a1" --marker WOOLOO_DONE_resize --timeout 180
        python3 -c 'import time; time.sleep(1.0)'
        continue
    fi
    case $workload in
        ascii|color|unicode) command="$play $run/$workload.txt --lines-per-second 250 --seconds $stream_seconds" ;;
        typing) command="$play $run/ascii.txt --chars-per-second 40 --seconds $stream_seconds" ;;
        burst) command="cat $run/ascii.txt" ;;
        *) echo "Unknown workload $workload" >&2; exit 1 ;;
    esac
    echo "Running $workload"
    start=$(now_ms)
    ctl run "$t_a1" "clear; $command; printf 'WOOLOO_%s_%s\\n' DONE $workload" --marker "WOOLOO_DONE_$workload" --timeout $((stream_seconds + 180))
    python3 -c 'import time; time.sleep(1.5)'
    echo "{\"name\":\"$workload\",\"start_ms\":$start,\"end_ms\":$(now_ms)}" >> "$phases"
done
stop_workers

python3 -c 'import time; time.sleep(1)'
kill "$app_pid" 2>/dev/null || true
wait "$app_pid" 2>/dev/null || true
app_pid=
wait "$resource_pid" 2>/dev/null || true
resource_pid=

python3 - "$run/metadata.json" "$metrics" <<'PYCONFIG'
import json, os, sys
from pathlib import Path
path = Path(sys.argv[1])
record = json.loads(path.read_text())
configs = {json.dumps({k: v for k, v in json.loads(line).items() if k not in {"e", "t"}}, sort_keys=True)
           for line in Path(sys.argv[2]).read_text().splitlines() if json.loads(line).get("e") == "render-config"}
if len(configs) == 1:
    record["render_config"] = json.loads(configs.pop())
record["load_after"] = os.getloadavg()[0]
path.write_text(json.dumps(record) + "\n")
PYCONFIG

echo
python3 "$root/scripts/terminal-perf.py" e2e "$metrics" "$phases" --json "$run/summary.json"
python3 "$root/scripts/terminal-perf.py" validate-core "$metrics" "$phases"
echo "Run: $run"
