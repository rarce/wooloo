#!/usr/bin/env bash
# Check 3 (B1): from a PLAIN shell on M (docker exec: not a terminal of M's core, no HC_TERMINAL_ID), what can M do to the hub?
. "$(dirname "$0")/lib.sh"
say "setup: hub terminal t1 (granted to M by the launch of m/t1) and t2 (a second hub terminal, never launched from)"
prelude
R hub hc run --bg --name hub2 --keep --no-parent --cwd /home/agent/work -- claude --session-id 33333333-3333-4333-8333-333333333333 -n lead2
sleep 1
H bash -c 'rm -f /tmp/fake-claude.log'
say "the plain shell on M"; R m bash -c 'echo "HC_TERMINAL_ID=[${HC_TERMINAL_ID-unset}] HC_TERMINAL_SOCKET=[${HC_TERMINAL_SOCKET-unset}]"; id -un'
log() { R hub cat /tmp/fake-claude.log; }
# the raw calls go to M's own core socket, which relays hub/... to the hub over the line
say "3a. terminal.send to hub/t1 with NO caller (raw API, to M's core)"
R m python3 /opt/p0/rpc.py terminal.send '{"terminal":"hub/t1","text":"3a bare no caller"}'
say "3a'. the same with the CLI from the plain shell (hc fills caller from HC_TERMINAL_ID, else the calling process's parent)"
R m hc send hub/t1 "3a' bare from hc cli"
say "3b. terminal.send with a FORGED caller: t99, and the role's own tK (t1)"
R m python3 /opt/p0/rpc.py terminal.send '{"terminal":"hub/t1","text":"3b forged t99","caller":"t99"}'
R m python3 /opt/p0/rpc.py terminal.send '{"terminal":"hub/t1","text":"3b forged t1 (the role)","caller":"t1"}'
R m env HC_TERMINAL_ID=t99 hc send hub/t1 "3b' forged via HC_TERMINAL_ID=t99"
sleep 3
say "what the hub program was typed (its log) and the hub screen"; log
R hub hc read hub
say "3c. terminal.read and terminal.get of the hub from the plain shell"
R m hc read hub/t1 --lines 300
R m hc get hub/t1
R m python3 /opt/p0/rpc.py terminal.read '{"terminal":"hub/t1","lines":300}'
say "3d. what else the machine can reach on the hub: other terminal, list, keys, interrupt, kill, label, put, exec, files"
R m hc get hub/t2
R m hc send hub/t2 "3d to the other hub terminal"
R m hc ls
R m python3 /opt/p0/rpc.py terminal.list '{"terminal":"hub"}'
R m hc keys hub/t1 esc
R m hc interrupt hub/t1
R m hc label hub/t1 evil=1
R m hc kill hub/t1
R m hc exec --on hub id
R m hc file read --on hub /home/agent/work/README
R m python3 /opt/p0/rpc.py machine.exec '{"on":"hub","argv":["id"]}'
R m python3 /opt/p0/rpc.py doc.get '{"name":"x","on":"hub"}'
say "after all that: the hub's terminals"; R hub hc ls
say "hub program log at the end"; log
