#!/usr/bin/env bash
# Check 5 (third part): which parameters keep a remote role alive when the hub terminal is closed with terminal.kill (what the app
# calls to close a tab, CoreSessionBackend.swift:695) or terminal.rm of a LIVE hub terminal.
. "$(dirname "$0")/lib.sh"
say "setup: hub terminal + three roles: (A) no outlive_parent, (B) no outlive_parent and die_with_parent:false, (C) outlive_parent:true (the design)"
R hub hc run --bg --name hub --keep --no-parent --cwd /home/agent/work -- claude --session-id "$HUBSESS" -n lead
sleep 1
for v in 'A|plain|' 'B|plain|,"die_with_parent":false' 'C|full|'; do
  IFS='|' read -r n kind extra <<< "$v"
  if [ "$kind" = plain ]; then params=$(role_params_plain "$extra"); else params=$(role_params "$extra"); fi
  R hub python3 /opt/p0/rpc.py terminal.run "$(echo "$params" | sed "s/\"crew.tab\":\"dev-remote\"/\"crew.tab\":\"role-$n\"/")"
done
sleep 1
say "terminal.kill of the hub terminal (the app's tab close)"
R hub python3 /opt/p0/rpc.py terminal.kill '{"terminal":"t1"}'
sleep 4
R m hc ls --all
say "again, with terminal.rm of a LIVE hub terminal (new hub + three roles)"
R hub hc run --bg --name hub2 --keep --no-parent --cwd /home/agent/work -- claude --session-id "$HUBSESS" -n lead
sleep 1
for v in 'A|plain|' 'B|plain|,"die_with_parent":false' 'C|full|'; do
  IFS='|' read -r n kind extra <<< "$v"
  if [ "$kind" = plain ]; then params=$(role_params_plain "$extra"); else params=$(role_params "$extra"); fi
  R hub python3 /opt/p0/rpc.py terminal.run "$(echo "$params" | sed "s/\"crew.tab\":\"dev-remote\"/\"crew.tab\":\"rm-role-$n\"/; s/\"crew.hub\":\"t1\"/\"crew.hub\":\"t2\"/; s/\"caller\":\"t1\"/\"caller\":\"t2\"/")"
done
sleep 1
R hub python3 /opt/p0/rpc.py terminal.rm '{"terminal":"t2"}'
sleep 4
R hub hc ls --all
R m hc ls --all
