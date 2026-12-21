#!/usr/bin/env bash
# Check 5 (first half): the hub's core restarts with a kept hub terminal. Same address and afar? Does the line come back and the
# role's `hc send` work again? Three kinds of restart: planned (`hc server restart`), stop + start, and the core killed (SIGKILL).
. "$(dirname "$0")/lib.sh"
state() {  # what the hub knows now, and whether the role can still reach it
  R hub hc ls
  R hub python3 -c 'import json,os; d=json.load(open(os.path.expanduser("~/.local/state/herdr-core/default/terminals.json"))); print({k:(v.get("address"),v.get("state"),v.get("afar"),v.get("keep")) for k,v in d["terminals"].items()})'
  R hub hc machine ls
  H bash -c 'rm -f /tmp/fake-claude.log'; Mx rm -f /tmp/c5.out
  for _ in $(seq 1 40); do H hc machine ls 2>/dev/null | grep -q '"state":"connected"' && break; sleep 1; done   # the line first
  in_role "hc send hub/t1 \"$1\" > /tmp/c5.out 2>&1; echo \"rc=\$?\" >> /tmp/c5.out"
  sleep 6
  R m cat /tmp/c5.out
  say "what the hub's terminal t1 was typed (the hub program's log), and its screen"
  R hub bash -c 'cat /tmp/fake-claude.log 2>/dev/null || echo "(no log: the old program is gone or was not typed)"'
  R hub hc read t1
}
start_hub_core() { docker exec -d -u agent -e HOME=/home/agent "$P-hub" setsid hc server start; sleep 3; }
say "setup"; prelude
say "baseline"; state "before restart"
say "5a. planned restart: hc server restart (screens saved, programs keep running)"
R hub hc server restart; sleep 6
state "after planned restart"
say "5b. the core killed with SIGKILL while the hub program runs, then started again"
R hub bash -c 'kill -9 $(hc server status 2>/dev/null | python3 -c "import json,sys; print(json.load(sys.stdin)[\"pid\"])")'
sleep 2
R hub hc server status
start_hub_core
sleep 4
state "after kill -9 and start"

say "5c. stop and start: hc server stop (parks kept terminals), then hc server start"
R hub hc server stop; sleep 2
R hub hc server status
start_hub_core
state "after stop and start"
