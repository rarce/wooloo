#!/usr/bin/env bash
# Check 5 (second half): the hub tab is closed (the hub terminal ends). A role launched like the design says (no die_with_parent)
# vs one launched with outlive_parent: does it keep running, and what is its stale parent?
. "$(dirname "$0")/lib.sh"
say "setup: the role as the design launches it (no outlive_parent), and a second role with outlive_parent"
prelude
R hub python3 /opt/p0/rpc.py terminal.run "$(role_params ',"outlive_parent":true' | sed 's/"crew.tab":"dev-remote"/"crew.tab":"dev-remote-outlive"/')"
sleep 2
R hub hc ls
say "close the hub tab: kill hub terminal t1"
R hub hc kill t1
sleep 5
say "the hub's view"; R hub hc ls --all
say "M's view of both roles (is the program still running, what is its parent)"
R m hc ls --all
R m hc get t1
R m hc get t2
say "the surviving role tries to reach the old hub terminal"
R m bash -c 'hc send hub/t1 "after the hub tab closed" ; echo rc=$?'
R m hc send t2 'hc send hub/t1 "from the outliving role" > /tmp/c5d.out 2>&1; echo rc=$? >> /tmp/c5d.out'
sleep 4
R m cat /tmp/c5d.out
