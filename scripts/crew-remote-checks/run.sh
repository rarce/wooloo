#!/usr/bin/env bash
# Live checks 1-6 of #440 (docs/crew-remote-hosts.md section 12): two herdr-core hosts, HUB and M, in containers on an internal Docker
# network. No host mounts; only `docker exec`/`docker cp` into containers named wooloo-p0-*.
#   run.sh up <version>     build the image if needed, create the network and the two containers, link M to the HUB
#   run.sh down             remove both containers, the network (and, with `images`, the images)
# <version>: the one the app pins (SHA-256 read from wooloo/HerdrCoreInstall.swift) or another published one (SHA-256 from its manifest).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
P=wooloo-p0; NET=$P-net; HUB=$P-hub; M=$P-m
# The SHA-256 of herdr-core's linux-x86_64 archive for $1. The version the app pins (wooloo/HerdrCoreInstall.swift) is read from
# that file, so the harness checks exactly what the app would install; any other version is read from that release's manifest
# (https://releases.herdr.dev/core/<version>/manifest.json), which is how 0.1.23's hash was obtained
# (c2779a183d8dae5183e08a3492b7fcb24e95d5da26386428365a884a9c02066d at the time of writing).
sha_for() {
  local pin="$HERE/../../wooloo/HerdrCoreInstall.swift"
  if [ -f "$pin" ] && grep -q "static let version = \"$1\"" "$pin"; then
    awk '/"linux-x86_64": Build/ {getline; gsub(/.*sha256: "|".*/, ""); print; exit}' "$pin"
  else
    curl -fsSL "https://releases.herdr.dev/core/$1/manifest.json" \
      | python3 -c 'import json,sys; print(json.load(sys.stdin)["targets"]["linux-x86_64"]["sha256"])'
  fi
}
down() {
  docker rm -f "$HUB" "$M" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
  if [ "${1:-}" = images ]; then docker rmi -f "$P:0.1.22" "$P:0.1.23" >/dev/null 2>&1 || true; fi
}
as() { local c=$1; shift; docker exec -u agent -e HOME=/home/agent "$c" "$@"; }   # run as the unprivileged user
up() {
  local v=$1
  docker image inspect "$P:$v" >/dev/null 2>&1 || docker build -q --build-arg VERSION="$v" --build-arg SHA256="$(sha_for "$v")" -t "$P:$v" "$HERE" >/dev/null
  down
  docker network create --internal "$NET" >/dev/null
  docker run -d --name "$HUB" --hostname hub --network "$NET" "$P:$v" sleep infinity >/dev/null
  docker run -d --name "$M" --hostname m --network "$NET" "$P:$v" >/dev/null
  # a key made for this run only, inside the HUB; its public half goes to M
  as "$HUB" ssh-keygen -q -t ed25519 -N '' -f /home/agent/.ssh/id_p0
  as "$HUB" cat /home/agent/.ssh/id_p0.pub | docker exec -i -u agent "$M" sh -c 'cat > /home/agent/.ssh/authorized_keys && chmod 600 /home/agent/.ssh/authorized_keys'
  for c in "$HUB" "$M"; do
    docker exec -i "$c" sh -c 'mkdir -p /opt/p0 && cat > /opt/p0/rpc.py && chmod 755 /opt/p0/rpc.py' < "$HERE/tools/rpc.py"
    docker exec -i "$c" sh -c 'cat > /usr/local/bin/claude && chmod 755 /usr/local/bin/claude' < "$HERE/tools/fake-claude"
    docker exec -i "$c" sh -c 'cat > /opt/p0/draft.py && chmod 755 /opt/p0/draft.py' < "$HERE/tools/draft.py"
  done
  for c in "$HUB" "$M"; do
    docker exec -u agent "$c" bash -c 'mkdir -p ~/work && printf "fake: no real Claude\n" > ~/work/README'
  done
  # cores, one per host; `hc server start` from `docker exec` has no systemd here, so the core is detached on its own
  for c in "$HUB" "$M"; do docker exec -d -u agent -e HOME=/home/agent "$c" setsid hc server start; done
  for i in $(seq 1 30); do as "$M" hc server status >/dev/null 2>&1 && as "$HUB" hc server status >/dev/null 2>&1 && break; sleep 0.5; done
  # the HUB dials M with a command, ssh with that key; the machine is called m
  as "$HUB" hc machine add --name m --via 'ssh -i /home/agent/.ssh/id_p0 -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/home/agent/.ssh/known_hosts agent@m'
  for i in $(seq 1 30); do as "$HUB" hc machine ls 2>/dev/null | grep -q connected && break; sleep 1; done
  as "$HUB" hc machine ls
}
case "${1:-}" in
  up) up "${2:?version}" ;;
  down) down "${2:-}" ;;
  *) echo "usage: $0 up <version> | down [images]" >&2; exit 2 ;;
esac
