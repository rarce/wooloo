# Live checks 1–6 of #440 (crew roles on other machines), in Docker

Protocol validation for `docs/crew-remote-hosts.md` §12, with two real `herdr-core` instances on Linux: a **hub** and a
**machine M** that the hub adds with `hc machine add --via ssh`. It is a tool for whoever changes that design or bumps the
pinned core; it is not part of CI and nothing in the app reads it.

## Run

Needs Docker and network access to `releases.herdr.dev`.

```sh
scripts/crew-remote-checks/all.sh 0.1.22      # every check on a fresh pair of hosts per group, about 4 minutes
scripts/crew-remote-checks/all.sh 0.1.23
OUT=/some/dir scripts/crew-remote-checks/all.sh 0.1.23      # transcripts go to $OUT/<version>/ (default `${TMPDIR:-/tmp}/wooloo-crew-remote-checks`)

scripts/crew-remote-checks/run.sh up 0.1.23   # just the two hosts, linked; then run one script from checks/ by hand
scripts/crew-remote-checks/checks/check3.sh
scripts/crew-remote-checks/run.sh down        # removes the containers and the network (`down images` also the images)
```

The version is a published herdr-core release: the one the app pins (`wooloo/HerdrCoreInstall.swift`, whose SHA-256 for the
Docker host's architecture, `linux-x86_64` or `linux-aarch64` from `docker info`, is read from that file) or 0.1.23 (both
hashes fixed in `run.sh`, taken once from its manifest). Any other version is refused until its hashes are added. The image
build refuses an archive that does not match.

`WOOLOO_CREW_CHECKS_PREFIX` (default `wooloo-p0`) names the network, containers and images, so two runs can coexist. `all.sh`
removes its hosts when it ends, also on an error or an interrupt.

What it creates, and only this: a Docker network `wooloo-p0-net` (`--internal`), containers `wooloo-p0-hub` and
`wooloo-p0-m` (user `agent`; M runs sshd with keys only), and images `wooloo-p0:<version>`. The ssh key is generated inside the
hub on each `up` and its public half is piped into M; no host directory is mounted, no host credential or host Herdr/hc
session is used or touched, and the machines have no route out (the image downloads the core at build time only).

## What each script checks

| Script | Check of §12 |
|---|---|
| `checks/check1.sh` | 1: versions; `terminal.run on:m` with `caller` = hub and no parent → the child's `parent`, the hub's `afar` |
| `checks/check2.sh` | 2: the role's `hc send` reaches the hub (tag), a typing person's draft (a real `hc attach` client), `--if idle` |
| `checks/check3.sh` | 3 (B1): from a plain shell on M, send with no `caller` and with forged ones, read and get of the hub, and what else M can reach |
| `checks/check4.sh` | 4: labels, `foreground.argv`, `status.app`, `cwd` vs `foreground.cwd`, the lag after a launch |
| `checks/check5.sh` | 5: hub core restarts (`restart`, `kill -9`, `stop` + `start`) with a kept hub |
| `checks/check5d.sh`, `checks/check5e.sh` | 5: the hub terminal is closed (`terminal.kill` without `rm`, as the app closes a tab), with and without `outlive_parent`; what M can still read or send to the finished record, and after `hc rm` of it; `terminal.rm` of a live one |
| `checks/check6.sh` | 6: how long M keeps access to the hub (role finished, `hc rm`, `hc machine rm` and add, hub replaced) |

Each line of a transcript is `$ (hub|m) <command>` followed by its literal output. The results, by version, are in
`docs/crew-remote-hosts.md` §12.

## What it proves, and what it does not

It proves how **herdr-core** behaves on Linux for the calls the design relies on: the grant (`afar`), what a machine can and
cannot call on the hub, how the hub tags text, the draft wait, the persistence across core restarts and the parameters that
keep a remote child alive.

It does **not** prove anything about Claude Code: `tools/fake-claude` is a Python script that enables bracketed paste, reports
`OSC 7501 state=idle:app=claude-code` and logs every byte it is typed, so the real TUI (how it takes a pasted line, queued
lines while it works, its process name and `foreground.argv`, when it reports `idle`, `--resume`) and the real start-up lag are
untested. It does not exercise macOS, launchd or a real network (the line is an ssh connection inside an internal Docker
network), several unix users on M, or two hubs to one M, and it does not read `~/.config/herdr-core/config.toml` settings
(`notes`, `draft_wait`).

## The list for a Mac

`mac/checks.sh` was tried whole on 2026-12-22, in bash and in zsh, with the two hosts of `run.sh` (herdr-core 0.1.23) and stand-ins for `xcodebuild`,
`open`, `defaults` and Claude: both machines added through one `ssh`, a line that is cut and one that hangs, the exit that cuts a line, what the other
machine reads and is denied, and a cleanup that refuses while there is an access and leaves nothing behind afterwards. The name of a core's session is
twice in the path of its socket, which can't be longer than 103 bytes on macOS, so the sessions of the other machine have short names.
`scripts/tests/test_crew_remote_guide.py` checks in CI what each command reaches.

## Files

`Dockerfile` (one image for both hosts), `run.sh` (network, containers, key, cores, `hc machine add`), `all.sh`,
`checks/lib.sh` (shared helpers: the launch parameters of §8 as `role_params`), `tools/fake-claude`, `tools/rpc.py` (a one-call
JSON-RPC client for a core's socket), `mac/checks.sh` (the commands of `docs/crew-remote-mac-check.md`, the list for a person at a Mac), `tools/draft.py` (a person typing a draft into the hub terminal).
