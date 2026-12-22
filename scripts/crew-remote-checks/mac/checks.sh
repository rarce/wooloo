# For the checks by hand of crew roles on other machines: docs/crew-remote-mac-check.md says when to use each command. The app, its tests and CI
# never use this. Read it into zsh or bash, in every new Terminal window:
#
#   . ~/wooloo-crew-check-src/scripts/crew-remote-checks/mac/checks.sh
#
# Reading it runs nothing. It gives the window these commands:
#   prepare ADDRESS    builds the test app, makes the test folders on both machines and starts the test core; stops at the first failure
#   app                opens the test app           again       another day: starts the test core, and opens the app
#   trust              opens Claude in each test folder, one after another
#   machines           adds the other machine to the test core, twice: as build-box and as studio
#   folders            the folder of each of them
#   line NAME off      cuts the line to build-box or studio; line NAME hang makes it answer nothing; line NAME on puts it back
#   cut_after_exit A   cuts the line of the terminal A (build-box/t1) as soon as its Claude has exited
#   swap there         makes studio's folder lead to another one; swap back undoes it
#   reach A            what the machine of the terminal A can do with lead's terminal
#   forge A TEXT       writes TEXT to lead's terminal from a plain process of the machine of the terminal A
#   keep NAME A        saves the screen of the terminal A, and what the core knows of it, in the results, as NAME
#   H ...              hc on the test core of this Mac       B NAME ...    hc on the test core of build-box or studio
#   access             the terminals of this Mac that the other machine can still reach
#   cut_access         ends them without the app, for when Revoke fails
#   cleanup            removes what the checks made; it refuses while the other machine has access
#
# It never writes to ~/.ssh, ~/.claude, or the sessions, preferences and app you use every day.

W=$HOME/wooloo-crew-check-src        # the version to check
T=$HOME/wooloo-crew-check            # what the checks make on this Mac; the other machine has a folder of the same name
P=$T/crew-check-project
RESULTS=$HOME/wooloo-crew-check-results      # what `cleanup` leaves
ID=dev.wooloo.crew-check
SESSION=wooloo-crew-check            # the core of this Mac
CORE_STATE=${XDG_STATE_HOME:-$HOME/.local/state}/herdr-core/$SESSION
# For the shell of the other machine, which reads the variables.
THERE='"$HOME/wooloo-crew-check"'
STATES_THERE='"${XDG_STATE_HOME:-$HOME/.local/state}/herdr-core"'

# The core of build-box and that of studio. The name is short: it is twice in the path of the core's socket, which can't be long.
session_of() { case $1 in build-box) echo wooloo-crew-1;; studio) echo wooloo-crew-2;; esac; }

stop_here() { echo "STOP: $*"; return 1; }
is_machine() { case $1 in build-box | studio) ;; *) stop_here "say build-box or studio."; return 1;; esac; }
address() { cat "$T/address" 2> /dev/null || { stop_here "nothing is prepared: use 'prepare you@machine'."; return 1; }; }
# A folder of that name that `prepare` did not make is yours: nothing here deletes it.
ours() { [ ! -e "$T" ] || [ -e "$T/address" ] || { stop_here "$T exists, and it is not from these checks. Move it to another place first."; return 1; }; }
test_app_runs() { pgrep -f 'wooloo-crew-check-src/build/.*MacOS/wooloo' > /dev/null; }

# HC_SOCKET would win over HC_SESSION, and lead to whichever core it names.
H() { env -u HC_SOCKET HC_SESSION=$SESSION hc "$@"; }

# One command on the other machine, in sh. -n: ssh would take the lines pasted after it for its input.
onbox() {
    local to; to=$(address) || { echo "$to"; return 1; }
    ssh -n -o BatchMode=yes -o ConnectTimeout=10 "$to" "sh -c $(printf %s "$1" | python3 -c 'import shlex, sys; print(shlex.quote(sys.stdin.read()))')"
}
B() {
    is_machine "$1" || return 1
    local name=$1 words; shift
    words=$(python3 -c 'import shlex, sys; print(shlex.join(sys.argv[1:]))' "$@") || return 1
    onbox "unset HC_SOCKET; HC_SESSION=$(session_of "$name"); export HC_SESSION; PATH=\"\$PATH:\$HOME/.local/bin\"; exec hc $words"
}
addresses() { python3 -c 'import json, sys
for t in json.load(sys.stdin)["terminals"]:
    if "/" not in t["address"]: print(t["address"])'; }

app() {
    open -n "$W/build/crew-check/Build/Products/Debug/wooloo.app" --env WOOLOO_DISABLE_UPDATES=1 \
        --env WOOLOO_RUNTIME_ROOT="$T/support" --env WOOLOO_SESSION_STORAGE_ROOT="$T/support"
}
again() {
    [ -e "$T/ready" ] || { stop_here "nothing is prepared: use 'prepare you@machine'."; return 1; }
    H server start > /dev/null || { stop_here "the test core does not start."; return 1; }
    app
}

prepare() {
    case ${1:-} in "" | -* | *[[:space:]]*) stop_here "say how you reach the other machine: prepare you@machine"; return 1;; esac
    ours || return 1
    [ ! -e "$T" ] || { stop_here "$T exists. If 'prepare' ended with READY, use 'again'. If not, use 'cleanup' and then 'prepare'."; return 1; }
    [ ! -e "$CORE_STATE" ] || { stop_here "a herdr-core session $SESSION exists, and it is not from these checks."; return 1; }
    local tool
    for tool in xcodebuild hc git ssh python3 claude; do
        command -v "$tool" > /dev/null || { stop_here "$tool is missing on this Mac."; return 1; }
    done
    ! test_app_runs || { stop_here "quit the test app first."; return 1; }

    mkdir "$T" "$T/support" "$T/lines" "$T/shell" && echo "$1" > "$T/address" || return 1
    onbox : || { rm -rf "$T"; stop_here "'ssh $1' does not work without typing a password."; return 1; }
    onbox "[ ! -e $THERE ] && [ ! -e $STATES_THERE/wooloo-crew-1 ] && [ ! -e $STATES_THERE/wooloo-crew-2 ]" ||
        { rm -rf "$T"; stop_here "~/wooloo-crew-check, or a test session, is on that machine already, and it is not from this preparation."; return 1; }
    # studio's folder is a link, so that wooloo has to compare the two names of one place.
    onbox "set -e; PATH=\"\$PATH:\$HOME/.local/bin\"; command -v git; mkdir $THERE; cd $THERE; mkdir build-box studio-1 studio-2; ln -s studio-1 studio
for i in build-box studio-1 studio-2; do git init -q \$i; done; mkdir build-box/sub" > /dev/null || { stop_here "the folders can't be made there. Is git on that machine?"; return 1; }

    (cd "$W" && xcodebuild -project wooloo.xcodeproj -scheme wooloo -configuration Debug -destination 'platform=macOS' \
        -derivedDataPath build/crew-check WOOLOO_APP_BUNDLE_IDENTIFIER=$ID build) || { stop_here "the build failed."; return 1; }

    cat > "$T/line" <<'EOF'
#!/bin/sh
# line NAME COMMAND: how the test core reaches the machine NAME. `line NAME off` and `line NAME hang` act on the ssh of here.
T=$(dirname "$0"); name=$1; shift
while [ -e "$T/lines/$name.hang" ]; do sleep 1; done
[ ! -e "$T/lines/$name.off" ] || { echo "the test line of $name is off" >&2; exit 255; }
echo $$ >> "$T/lines/$name.pids"
exec ssh -o BatchMode=yes -o ConnectTimeout=10 "$(cat "$T/address")" "$@"
EOF
    chmod +x "$T/line"

    mkdir -p "$P/.herdr" && git init -q -b main "$P" &&
        git -C "$P" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m Start || { stop_here "Git failed."; return 1; }
    cat > "$P/.herdr/crew.toml" <<'EOF'
version = 1

[workspace]
label = "crew-check"

[board]
tab = "crew-check-status"
writer = "lead"

[[roles]]
name = "lead"
prompt = "You are {{NAME}}, the lead of a test crew. Do only what the person asks."

[[roles]]
name = "dev"
prompt = "You are {{NAME}}, in a test crew. Answer what lead asks in one line and change no file."

[[roles]]
name = "reviewer"
prompt = "You are {{NAME}}, in a test crew. Answer what lead asks in one line and change no file."
EOF

    H server start > /dev/null || { stop_here "the test core does not start."; return 1; }
    defaults delete $ID > /dev/null 2>&1
    defaults write $ID WoolooHerdrCoreConnections -bool true && app || { stop_here "the test app does not open."; return 1; }
    touch "$T/ready"
    echo "READY. The test app is open."
}

trust() {
    local to; to=$(address) || { echo "$to"; return 1; }
    echo "Three times: accept the folder, and type /exit."
    (cd "$P" && claude)
    ssh -t "$to" 'PATH="$PATH:$HOME/.local/bin"; cd ~/wooloo-crew-check/build-box && claude'
    ssh -t "$to" 'PATH="$PATH:$HOME/.local/bin"; cd ~/wooloo-crew-check/studio && claude'
}

machines() {
    [ -e "$T/ready" ] || { stop_here "nothing is prepared: use 'prepare you@machine'."; return 1; }
    local name
    for name in build-box studio; do
        H machine add --name "$name" --session "$(session_of "$name")" --via "'$T/line' $name" || { stop_here "$name could not be added."; return 1; }
    done
    # To wooloo a machine is the id of its core. With one id for both, a move from one to the other would only be a new name.
    H machine ls --json | python3 -c 'import json, sys
ids = [m.get("id") for m in json.load(sys.stdin)["machines"] if m["name"] in ("build-box", "studio")]
sys.exit(0 if len(ids) == 2 and all(ids) and ids[0] != ids[1] else 1)' || { stop_here "build-box and studio have to be two cores with two ids, and they are not."; return 1; }
    H machine ls
}
folders() { onbox "cd $THERE && for i in build-box studio; do echo \"\$i:  \$PWD/\$i\"; done"; }

# The ssh of one line, those that still run and are still ours.
line_pids() {
    local pid
    for pid in $(cat "$T/lines/$1.pids" 2> /dev/null); do
        case $(ps -p "$pid" -o command= 2> /dev/null) in ssh\ *BatchMode=yes*) echo "$pid";; esac
    done
}
line() {
    is_machine "$1" && [ -d "$T/lines" ] || return 1
    local pid
    case $2 in
        off) rm -f "$T/lines/$1.hang"; touch "$T/lines/$1.off"; for pid in $(line_pids "$1"); do kill "$pid"; kill -CONT "$pid" 2> /dev/null; done;;
        hang) touch "$T/lines/$1.hang"; for pid in $(line_pids "$1"); do kill -STOP "$pid"; done;;
        on) rm -f "$T/lines/$1.off" "$T/lines/$1.hang"; for pid in $(line_pids "$1"); do kill -CONT "$pid"; done;;
        *) stop_here "line $1 off, line $1 hang or line $1 on."; return 1;;
    esac
    echo "$1: $2"
}
cut_after_exit() {
    case ${1:-} in build-box/t* | studio/t*) ;; *) stop_here "say its terminal, for example build-box/t1."; return 1;; esac
    local i seen=
    echo "Waiting for Claude to exit in $1. Restart it in the app now."
    for i in $(seq 600); do
        # Only what the machine says counts: with no answer it goes on waiting, and also while Claude was not yet seen there.
        case $(H --json get "$1" 2> /dev/null | python3 -c 'import json, sys
print(" ".join(json.load(sys.stdin)["foreground"]["argv"]))' 2> /dev/null) in "") ;; *claude*) seen=1;; *) [ -z "$seen" ] || { line "${1%%/*}" off; return; };; esac
        sleep 0.2
    done
    stop_here "Claude was not seen to exit there in two minutes. The line was not cut."
}
swap() {
    case ${1:-} in there) onbox "ln -sfn studio-2 $THERE/studio";; back) onbox "ln -sfn studio-1 $THERE/studio";; *) stop_here "swap there, or swap back."; return 1;; esac && echo "done"
}

# The hub's terminal as the machine of `$1` names it, from the terminal of the role there.
hub_of() {
    B "${1%%/*}" --json get "${1#*/}" 2> /dev/null | python3 -c 'import json, sys; print(json.load(sys.stdin).get("parent") or "")' 2> /dev/null
}
reach() {
    local hub name=${1%%/*}
    [ -z "${2:-}" ] || hub=$2; [ -n "${hub:-}" ] || hub=$(hub_of "$1")
    [ -n "$hub" ] || { stop_here "that terminal names no terminal of lead."; return 1; }
    echo "$name reads $hub:"; B "$name" read "$hub" | tail -5
}
forge() {
    local hub; hub=$(hub_of "$1"); [ -n "$hub" ] || { stop_here "that terminal names no terminal of lead."; return 1; }
    B "${1%%/*}" send "$hub" "$2"
}
keep() {
    [ -n "${2:-}" ] || { stop_here "keep NAME ADDRESS"; return 1; }
    local screen; screen=$(H read "$2") || { echo "$screen"; stop_here "nothing was saved."; return 1; }
    mkdir -p "$RESULTS" && printf '%s\n' "$screen" > "$RESULTS/$1.txt" && H --json get "$2" > "$RESULTS/$1.json" && echo "saved in $RESULTS/$1.txt"
}

# What gives a machine access to a terminal is on that terminal's record, also once it has ended. wooloo marks each terminal before it gives any.
access() {
    [ -d "$CORE_STATE" ] || return 0
    H server start > /dev/null && H ls --all --json --label crew.remote=1 | addresses
}
cut_access() {
    local i
    for i in $(access); do H kill "$i" > /dev/null 2>&1; H rm "$i" > /dev/null; done
    i=$(access) && [ -z "$i" ] && echo "No terminal of this Mac can be reached now."
}

# Ends and removes every terminal of a test core on the other machine, and the core.
remove_there() {
    local i has state; state=$STATES_THERE/$(session_of "$1")
    has=$(onbox "if [ -d $state ]; then echo yes; else echo no; fi") || return 1
    [ "$has" != no ] || return 0
    for i in $(B "$1" ls --all --json | addresses); do B "$1" kill "$i" > /dev/null 2>&1; B "$1" rm "$i" > /dev/null 2>&1; done
    B "$1" server stop > /dev/null && onbox "rm -rf $state"
}

cleanup() {
    local open i checkout
    ours || return 1
    if [ -d "$CORE_STATE" ]; then
        [ -e "$T/address" ] || { stop_here "a herdr-core session $SESSION exists, and it is not from these checks."; return 1; }
        open=$(access) || { stop_here "the test core can't say which terminals can be reached. Nothing was removed."; return 1; }
        [ -z "$open" ] || { stop_here "the other machine can still reach" $open "of the test core. In the test app use Revoke Machine Access… without starting again, or 'cut_access' if that fails."; return 1; }
    fi
    ! test_app_runs || { stop_here "quit the test app first."; return 1; }
    if [ -e "$T/address" ]; then
        onbox : || { stop_here "the other machine does not answer. Nothing was removed. Use 'cleanup' again when it does."; return 1; }
        # First, or their lines would start the cores there again.
        [ ! -d "$CORE_STATE" ] || for i in $(H machine ls --json | python3 -c 'import json, sys
for m in json.load(sys.stdin)["machines"]: print(m["name"])'); do H machine rm "$i" > /dev/null || { stop_here "$i can't be taken off the test core."; return 1; }; done
        for i in build-box studio; do remove_there $i || { stop_here "the test core of $i, on the other machine, could not be removed. Nothing was removed here. Use 'cleanup' again when it answers."; return 1; }; done
        onbox "rm -rf $THERE" || { stop_here "~/wooloo-crew-check is still on the other machine. Nothing was removed here."; return 1; }
    fi
    if [ -d "$CORE_STATE" ]; then
        for i in $(H ls --all --json | addresses); do H kill "$i" > /dev/null 2>&1; H rm "$i" > /dev/null 2>&1; done
        H server stop > /dev/null && rm -rf "$CORE_STATE" || { stop_here "the test core of this Mac is still there."; return 1; }
    fi
    defaults delete $ID > /dev/null 2>&1
    rm -rf "$T" || return 1
    if [ -d "$W" ]; then
        checkout=$(git -C "$W" worktree list --porcelain | sed -n '1s/^worktree //p')
        cd "${checkout:-$HOME}" || return 1
        # Your notes, when you wrote them on the list of that checkout. The build leaves files there too, hence --force.
        if ! git -C "$W" diff --quiet HEAD -- docs/crew-remote-mac-check.md; then
            mkdir -p "$RESULTS" && cp "$W/docs/crew-remote-mac-check.md" "$RESULTS/" || { echo "NOT DONE: your notes on $W/docs/crew-remote-mac-check.md can't be saved, so $W is still there."; return 1; }
        fi
        git worktree remove --force "$W" || { echo "NOT DONE: $W is still there, and only that."; return 1; }
    fi
    echo "DONE."
    [ ! -d "$RESULTS" ] || echo "The results are in $RESULTS."
}
