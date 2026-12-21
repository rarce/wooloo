#!/usr/bin/env bash
# Check 5 (second half): the hub tab is closed: what the app calls is terminal.kill WITHOUT rm (the terminal is kept, so a finished
# record stays). A role launched as the design says (outlive_parent) vs one launched without it: does it keep running, what is its
# stale parent?
# And what can the machine still do to the closed hub terminal: read its scrollback, get its record, send? Then the same after
# `hc rm` of the record.
. "$(dirname "$0")/lib.sh"
say "setup: the role as the design launches it (outlive_parent, m/t1), and a second role without outlive_parent (m/t2)"
prelude
R hub python3 /opt/p0/rpc.py terminal.run "$(role_params_plain | sed 's/"crew.tab":"dev-remote"/"crew.tab":"dev-remote-plain"/')"
sleep 2
R hub hc ls
say "something on the hub's screen to find later"
R hub hc send hub "typed in the hub before its tab was closed (a stand-in for a conversation)"
sleep 2
afar() { R hub python3 -c 'import json,os; d=json.load(open(os.path.expanduser("~/.local/state/herdr-core/default/terminals.json"))); print({k:(v.get("address"),v.get("state"),v.get("keep"),v.get("afar")) for k,v in d["terminals"].items()})'; }
say "afar before"; afar
say "close the hub tab: kill hub terminal t1 (no rm)"
R hub hc kill t1
sleep 5
say "the hub's view"; R hub hc ls --all
say "M's view of both roles (is the program still running, what is its parent): t1 has outlive_parent, t2 has not"
R m hc ls --all
R m hc get t1
R m hc get t2
say "the surviving role tries to reach the old hub terminal"
R m bash -c 'hc send hub/t1 "after the hub tab closed" ; echo rc=$?'
R m hc send t1 'hc send hub/t1 "from the outliving role" > /tmp/c5d.out 2>&1; echo rc=$? >> /tmp/c5d.out'
sleep 4
R m cat /tmp/c5d.out

say "R2: the hub terminal is finished but its record is kept (as when the app closes a tab). From a plain shell on M:"
afar
R hub hc ls --all
R m hc read hub/t1 --lines 50
R m hc get hub/t1
R m hc send hub/t1 "after the hub terminal finished"
R m python3 /opt/p0/rpc.py terminal.read '{"terminal":"hub/t1","lines":50}'
R m python3 /opt/p0/rpc.py terminal.get '{"terminal":"hub/t1"}'

say "R2: and after the record is removed (hc rm t1 on the hub)"
R hub hc rm t1
afar
R m hc read hub/t1 --lines 50
R m hc get hub/t1
R m hc send hub/t1 "after the hub record was removed"
