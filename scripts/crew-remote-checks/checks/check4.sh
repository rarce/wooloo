#!/usr/bin/env bash
# Check 4: terminal.get M/tK over the link: labels, foreground.argv (--session-id/--resume/-n), status.app, cwd, lag after launch.
. "$(dirname "$0")/lib.sh"
say "setup"; prelude
R m bash -c 'ln -s /home/agent/work /home/agent/link; ls -ld /home/agent/link; printf "# prompt\n" > /home/agent/work/prompt.md'
say "the launcher's line (CrewLauncherRun.launchLine), typed into the role's shell from the hub"
LINE2="claude --session-id 55555555-5555-4555-8555-555555555555 -n dev-timed --append-system-prompt-file /home/agent/work/prompt.md"
LINE="claude --session-id $ROLESESS -n dev-remote --append-system-prompt-file /home/agent/work/prompt.md"
echo "line: $LINE"
Mx bash -c 'rm -f /tmp/fake-claude.log'
T0=$(python3 -c 'import time; print(time.time())')
R hub hc send m/t1 "$LINE"
say "poll terminal.get m/t1 from the hub and from M every 100 ms for 40 s after a second launch; first sight of foreground.argv with the flags, of status.app, per side"
# a second role terminal, so the launch is timed from the send; the launch line is the same, with its own session id
R hub python3 /opt/p0/rpc.py terminal.run "$(role_params | sed 's/"crew.tab":"dev-remote"/"crew.tab":"dev-timed"/')"
sleep 1
POLL=$(mktemp)
cat > "$POLL" <<'PY'
import json, subprocess, sys, time
who, term, t0 = sys.argv[1], sys.argv[2], float(sys.argv[3]); seen = {}
for i in range(400):
    out = subprocess.run(["hc", "get", term], capture_output=True, text=True).stdout
    try: d = json.loads(out)
    except Exception: continue
    argv = (d.get("foreground") or {}).get("argv") or []
    st = d.get("status") or {}
    t = round(time.time() - t0, 2)
    if "argv" not in seen and "--session-id" in argv: seen["argv"] = (t, argv)
    if "status" not in seen and st.get("app"): seen["status"] = (t, st)
    if len(seen) == 2: break
    time.sleep(0.1)
print(who, "first sight (seconds after the send):", json.dumps(seen))
PY
# piped in: `docker cp` would keep the mktemp file's owner and 0600 mode, unreadable by the container's user
for c in hub m; do docker exec -i -u agent $P-$c sh -c 'cat > /tmp/p0poll.py' < "$POLL"; done; rm -f "$POLL"
T0=$(python3 -c 'import time; print(time.time())')
H hc send m/t2 "$LINE2" >/dev/null
H python3 /tmp/p0poll.py "hub, terminal m/t2" m/t2 $T0 &
Mx python3 /tmp/p0poll.py "M itself, terminal t2" t2 $T0 &
wait
say "terminal.get m/t1 in full, from the hub (some seconds later)"; R hub hc get m/t1
say "and the same terminal from M's own core"; R m hc get t1
say "the program's own view"; R m cat /tmp/fake-claude.log
say "cwd as the core reports it for a role started through a symlinked cwd (/home/agent/link -> /home/agent/work)"
R hub python3 /opt/p0/rpc.py terminal.run '{"on":"m","argv":["/bin/bash","-l"],"cwd":"/home/agent/link","labels":{"crew.tab":"symlink-probe"},"keep":true,"no_notify":true,"caller":"t1"}'
sleep 2
R hub hc send m/t3 'cd /home/agent/link; pwd; pwd -P'
sleep 2
R hub hc get m/t3
