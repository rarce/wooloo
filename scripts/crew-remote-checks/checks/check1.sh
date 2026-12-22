#!/usr/bin/env bash
# Check 1: versions; terminal.run on:m with caller = hub terminal and no parent: the child's parent and the hub's afar.
. "$(dirname "$0")/lib.sh"
say "core versions"; R hub hc --version; R m hc --version
say "the hub terminal and the remote role"; prelude
say "the role as the hub sees it, and as M sees it"
R hub hc get m/t1; R m hc get t1
say "afar of the hub terminal, persisted in the hub core's terminals.json (machine id of M below)"
R hub python3 -c 'import json,os; d=json.load(open(os.path.expanduser("~/.local/state/herdr-core/default/terminals.json"))); print({k:v.get("afar") for k,v in d["terminals"].items()})'
R hub hc machine ls
R m python3 -c 'import json,os; print(json.load(open(os.path.expanduser("~/.local/state/herdr-core/default/core.json"))))'
