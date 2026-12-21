# Shared by the checks. Containers: $P-hub (HUB) and $P-m (M), both run as the user `agent`. $P is wooloo-p0 unless
# WOOLOO_CREW_CHECKS_PREFIX says otherwise (the same variable for run.sh, all.sh and the checks), so two runs can coexist.
P=${WOOLOO_CREW_CHECKS_PREFIX:-wooloo-p0}
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
H() { docker exec -u agent -e HOME=/home/agent "$P-hub" "$@"; }
Mx() { docker exec -u agent -e HOME=/home/agent "$P-m" "$@"; }
# R hub|m CMD...: print the command, run it, print its output literally and its exit code when it is not 0
R() { local who=$1; shift; printf '$ (%s) %s\n' "$who" "$*"; local rc
  if [ "$who" = hub ]; then H "$@" 2>&1; rc=$?; else Mx "$@" 2>&1; rc=$?; fi
  [ "$rc" -eq 0 ] || printf '[exit %s]\n' "$rc"; return 0; }
say() { printf '\n### %s\n' "$*"; }
HUBSESS=11111111-1111-4111-8111-111111111111
ROLESESS=22222222-2222-4222-8222-222222222222
# The role's terminal.run parameters (docs/crew-remote-hosts.md section 8): on m, a login shell, the labels of section 5, keep,
# no_notify, caller = the hub terminal, outlive_parent, and neither parent nor no_parent. $1: extra JSON members, e.g.
# ',"die_with_parent":false'. role_params_plain is the same WITHOUT outlive_parent, only for the checks that compare the two.
role_params_plain() {
  printf '{"on":"m","argv":["/bin/bash","-l"],"cwd":"/home/agent/work","labels":{"crew.project":"p0proj","crew.tab":"dev-remote","crew.kind":"claude","crew.session":"%s","crew.agent":"claude","crew.core":"nonce0001","crew.hub":"t1"},"keep":true,"no_notify":true,"caller":"t1"%s}' "$ROLESESS" "${1:-}"
}
role_params() { role_params_plain ',"outlive_parent":true'"${1:-}"; }
# prelude [extra]: the hub terminal (a kept fake Claude, t1) and the remote role's login shell (m/t1)
prelude() {
  # idempotent: the hub terminal and the role are made once per pair of hosts
  if ! H hc get hub >/dev/null 2>&1; then
    R hub hc run --bg --name hub --keep --no-parent --cwd /home/agent/work -- claude --session-id "$HUBSESS" -n lead
    sleep 2
  fi
  if ! H hc get m/t1 >/dev/null 2>&1; then
    local params; params="$(role_params "${1:-}")"
    R hub python3 /opt/p0/rpc.py terminal.run "$params"
    sleep 2
  fi
}
# in_role CMD: type CMD into the remote role's login shell (m/t1) from the hub, as the launcher types its lines
in_role() { R hub hc send m/t1 "$1"; }
