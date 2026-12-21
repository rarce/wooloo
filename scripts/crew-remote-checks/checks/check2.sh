#!/usr/bin/env bash
# Check 2: from the role's terminal, `hc send <calls_me>/tN`: how it arrives in the hub (tag), a person's draft, --if idle.
. "$(dirname "$0")/lib.sh"
say "setup"; prelude
H bash -c 'rm -f /tmp/fake-claude.log'
log() { R hub cat /tmp/fake-claude.log; }

say "2a. the role's plain send. Typed into the role's shell; hc fills caller from HC_TERMINAL_ID"
in_role 'echo "HC_TERMINAL_ID=$HC_TERMINAL_ID"; hc send hub/t1 "x from the role" > /tmp/c2a.out 2>&1; echo "rc=$?" >> /tmp/c2a.out'
sleep 5
R m cat /tmp/c2a.out
say "what the hub program was typed, byte for byte (its log), and the hub screen"; log
R hub hc read hub

say "2c. --if idle against a working hub"
H bash -c 'rm -f /tmp/fake-claude.log'
R hub hc send hub "SLOW work for 20 s"
sleep 2
R hub hc get hub
in_role 'hc send --if idle hub/t1 "if-idle message" > /tmp/c2c.out 2>&1; echo "rc=$?" >> /tmp/c2c.out; hc send --if working hub/t1 "if-working message" > /tmp/c2c2.out 2>&1; echo "rc=$?" >> /tmp/c2c2.out'
sleep 5
R m cat /tmp/c2c.out
R m cat /tmp/c2c2.out
sleep 22
say "the hub program's log"; log

say "2b-i. the hub's person types a draft (a real attached client), the role sends 2 s later, the person presses Enter 10 s after the send"
H bash -c 'rm -f /tmp/fake-claude.log'; Mx bash -c 'rm -f /tmp/c2b.times'
TRIG="hc send m/t1 'rm -f /tmp/c2b.out; s=\$(date +%s.%N); hc send hub/t1 \"held message i\" > /tmp/c2b.out 2>&1; rc=\$?; e=\$(date +%s.%N); echo \"i: send started \$s ended \$e rc=\$rc\" >> /tmp/c2b.times'"
R hub python3 /opt/p0/draft.py t1 "my draft" "$TRIG" 10 16
sleep 2
R m cat /tmp/c2b.times
say "what the held send returned (its output)"; R m cat /tmp/c2b.out
say "the hub program's log with timestamps"; log

say "2b-ii. a draft, the role sends, the person does nothing (core's draft_wait: 60 s by default)"
H bash -c 'rm -f /tmp/fake-claude.log'
TRIG="hc send m/t1 'rm -f /tmp/c2b2.out; s=\$(date +%s.%N); hc send hub/t1 \"held message ii\" > /tmp/c2b2.out 2>&1; rc=\$?; e=\$(date +%s.%N); echo \"ii: send started \$s ended \$e rc=\$rc\" >> /tmp/c2b.times'"
R hub python3 /opt/p0/draft.py t1 "second draft" "$TRIG" none 70
sleep 3
R m cat /tmp/c2b.times
say "what the held send returned (its output)"; R m cat /tmp/c2b2.out
say "the hub program's log with timestamps"; log
R hub hc read hub
