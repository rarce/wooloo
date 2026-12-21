#!/usr/bin/env bash
# Check 6: the lifetime of the grant. M is "a plain shell on M" in every probe (docker exec, no HC_TERMINAL_ID).
. "$(dirname "$0")/lib.sh"
probe() {  # can M still send to and read the hub terminal $1?
  H bash -c 'rm -f /tmp/fake-claude.log'
  R m hc send "$1" "probe: $2"
  R m hc read "$1" --lines 3
  R m hc get "$1"
}
say "setup"; prelude
afar() { R hub python3 -c 'import json,os; d=json.load(open(os.path.expanduser("~/.local/state/herdr-core/default/terminals.json"))); print({k:(v.get("address"),v.get("afar")) for k,v in d["terminals"].items()})'; }
mid() { R m python3 -c 'import json,os; print(json.load(open(os.path.expanduser("~/.local/state/herdr-core/default/core.json"))))'; R hub bash -c 'hc machine ls | python3 -c "import json,sys; print([(m[\"name\"],m[\"id\"]) for m in json.load(sys.stdin)[\"machines\"]])"'; }
say "6.0 baseline"; probe hub/t1 "baseline"; afar; mid
say "6a. the remote role finishes (its shell exits)"
in_role 'exit'
sleep 3
R hub hc ls --all
probe hub/t1 "after the role finished"
say "6b. the local state drops the role: hc rm m/t1"
R hub hc rm m/t1
R hub hc ls --all
probe hub/t1 "after hc rm of the role"
say "6c. hc machine rm m on the hub, then M tries; then the same machine is added again and nothing is launched"
R hub hc machine rm m
sleep 2
R hub hc machine ls
probe hub/t1 "after machine rm (no line)"
R hub hc machine add --name m --via 'ssh -i /home/agent/.ssh/id_p0 -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/home/agent/.ssh/known_hosts agent@m'
sleep 4
R hub hc machine ls
probe hub/t1 "after the machine was added again, no terminal.run since"
say "6d. afar on the hub terminal now (it still names M), and M's core id against the machine id the hub knows it by"
afar; mid
say "6e. the hub terminal is replaced: a new terminal t2 (not launched with caller), and the old one removed"
R hub hc run --bg --name hub-new --keep --no-parent --cwd /home/agent/work -- claude --session-id 44444444-4444-4444-8444-444444444444 -n lead
sleep 1
probe hub/t2 "to the replacement hub terminal"
R hub hc kill t1
sleep 2
R hub hc rm t1
probe hub/t1 "to the old, removed hub terminal"
R hub hc ls --all
R hub python3 -c 'import json,os; d=json.load(open(os.path.expanduser("~/.local/state/herdr-core/default/terminals.json"))); print({k:(v.get("address"),v.get("afar")) for k,v in d["terminals"].items()})'
