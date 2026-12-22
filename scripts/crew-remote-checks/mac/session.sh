# The commands of docs/crew-remote-mac-check.md, for zsh and bash:  . session.sh you@build-box
#
# Load it, don't run it. The guide uses only these names, and never `hc` or `ssh` alone: in a window where this was not
# loaded they don't exist, so a pasted block stops there instead of reaching your own core.

[ -z "${ZSH_VERSION:-}" ] || setopt interactivecomments nonomatch

case "${1:-}" in
"" | -* | *[[:space:]]* | you@build-box)
    echo "Say how you reach the other machine: . session.sh you@build-box" >&2
    unset -f crewcheck testhc onbox boxhc 2>/dev/null
    unset BOX PROJECT SUPPORT APP
    return 1
    ;;
esac

BOX=$1
PROJECT=/private/tmp/wooloo-crew-check/crew-check-project
SUPPORT=/private/tmp/wooloo-crew-check/support
APP="${HOME:?}/wooloo-crew-check-src/build/crew-check/Build/Products/Debug/wooloo.app"

# What this window acts on. A block that deletes begins with it.
crewcheck() { echo "test session wooloo-crew-check, on this Mac and on ${BOX:?}"; }

# `hc` in the test session. HC_SOCKET would win over HC_SESSION, and lead to whichever core it names.
testhc() { env -u HC_SOCKET HC_SESSION=wooloo-crew-check hc "$@"; }

# One command on the other machine. -n: ssh would take the lines pasted after it for its input.
onbox() { ssh -n "${BOX:?}" "$1"; }

# `hc` in the test session over there, with words that need no quotes.
boxhc() { onbox "sh -c 'unset HC_SOCKET; HC_SESSION=wooloo-crew-check; export HC_SESSION; PATH=\"\$PATH:\$HOME/.local/bin\"; exec hc $*'"; }

crewcheck
