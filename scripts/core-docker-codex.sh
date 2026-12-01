#!/usr/bin/env bash
# Run from macOS with Docker and Xcode. The Linux arm64 fixture needs no Codex account.
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /private/tmp/wooloo-codex.XXXXXX)
container=
cleanup() {
    status=$?
    if [[ -s "$fixture/ssh.log" ]]; then cat "$fixture/ssh.log" >&2; fi
    if [[ $status != 0 && -n "$container" ]]; then docker exec "$container" cat /tmp/wooloo-sshd.log >&2 || true; fi
    if [[ -n "$container" ]]; then docker rm -f "$container" >/dev/null; fi
    rm -rf "$fixture"
}
trap cleanup EXIT

curl -fsSL https://releases.herdr.dev/core/0.1.22/herdr-core-linux-aarch64.tar.gz -o "$fixture/core.tgz"
echo "98757985245d45f8d73dd85e68b139b7f167c28488bb89edd9834c3f5a5cf4cf  $fixture/core.tgz" | shasum -a 256 -c -
curl -fsSL https://registry.npmjs.org/@openai/codex/-/codex-0.172.0-linux-arm64.tgz -o "$fixture/codex.tgz"
digest=$(openssl dgst -sha512 -binary "$fixture/codex.tgz" | openssl base64 -A)
[[ "$digest" == 'qLH5VdeTkPlknWgKkU11IlGMyyxKXp9vcj65libT3Zp4P3Kt7gEbK4YDXlDBqWtA09+fGnIUpWERs6BaNo86DA==' ]]
tar -xzf "$fixture/core.tgz" -C "$fixture" herdr-core
container=$(docker run --platform linux/arm64 -p 127.0.0.1::22 -d ubuntu:24.04 sleep infinity)
docker cp "$fixture/herdr-core" "$container:/usr/local/bin/hc"
docker exec "$container" mkdir -p /opt/codex
docker exec -i "$container" tar xz --strip-components=3 -C /opt/codex package/vendor/aarch64-unknown-linux-musl < "$fixture/codex.tgz"
docker exec "$container" ln -s /opt/codex/bin/codex /usr/local/bin/codex
docker exec "$container" mkdir /tmp/wooloo-codex-project
docker exec "$container" codex --version

docker exec "$container" sh -ec 'apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends openssh-server git >/dev/null'
docker exec "$container" sh -ec 'useradd -m -s /bin/bash -p x wooloo; install -d -m 700 -o wooloo -g wooloo /home/wooloo/.ssh; install -d -m 755 -o root -g root /run/sshd; chmod 755 /usr/local/bin/hc /usr/local/bin/codex; printf "Remote Wooloo Preview\n" > /tmp/wooloo-codex-project/preview.md'
docker exec -u wooloo "$container" sh -ec '
    git init -q /tmp/wooloo-repository
    git -C /tmp/wooloo-repository -c user.name=Wooloo -c user.email=test@example.invalid commit -q --allow-empty -m initial
    git -C /tmp/wooloo-repository worktree add -q -b feature /tmp/wooloo-checkout
'
ssh-keygen -q -t ed25519 -N '' -f "$fixture/key"
docker cp "$fixture/key.pub" "$container:/home/wooloo/.ssh/authorized_keys"
docker exec "$container" chown wooloo:wooloo /home/wooloo/.ssh/authorized_keys
docker exec "$container" chmod 600 /home/wooloo/.ssh/authorized_keys
docker exec "$container" /usr/sbin/sshd -E /tmp/wooloo-sshd.log -o PasswordAuthentication=no -o PermitRootLogin=no
port=$(docker port "$container" 22/tcp)
docker exec "$container" cat /etc/ssh/ssh_host_ed25519_key.pub | awk '{print "wooloo-docker", $1, $2}' > "$fixture/known_hosts"
cat > "$fixture/ssh-config" <<CONFIG
Host wooloo-docker
    HostName 127.0.0.1
    HostKeyAlias wooloo-docker
    Port ${port##*:}
    User wooloo
    IdentityFile $fixture/key
    IdentitiesOnly yes
    UserKnownHostsFile $fixture/known_hosts
    StrictHostKeyChecking yes
CONFIG
cat > "$fixture/bridge" <<BRIDGE
#!/bin/bash
exec /usr/bin/ssh -F "$fixture/ssh-config" -o ControlMaster=no -o ControlPath=none "\$@" 2>>"$fixture/ssh.log"
BRIDGE
chmod +x "$fixture/bridge"
"$fixture/bridge" -o BatchMode=yes wooloo-docker hc --version
TEST_RUNNER_WOOLOO_DOCKER_SSH="$fixture/bridge" xcodebuild \
    -project wooloo.xcodeproj -scheme wooloo -configuration Debug -destination 'platform=macOS' \
    -only-testing:woolooTests/CoreConnectionTests/testDockerNewTabStartsInExplorerDirectory \
    -only-testing:woolooTests/CoreConnectionTests/testDockerCodexUpdatesSpaceAndExplorer \
    -only-testing:woolooTests/CoreConnectionTests/testDockerReopeningGitWorktreeKeepsItsSpaceAndTerminal \
    -only-testing:woolooTests/CoreConnectionTests/testDockerMoveTabAndOpenRemotePreview "$@" test
