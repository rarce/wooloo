# For checks by hand on a Mac only: the app, its tests and CI never use this. It goes with
# docs/releases/v0.6.0-mac-checks.md, which says when to use each command. Read it into zsh or bash,
# in every new Terminal window:
#
#   . ~/wooloo-0.6.0/scripts/manual-mac-checks.sh
#
# Reading it runs nothing. It gives the window these commands:
#   prepare        builds the test apps and makes the test folders, once; stops at the first failure
#   again          another day, or after a restart: starts what the test app needs, and the app
#   app            opens the test app             oldapp      opens 0.5.0 as the same test app
#   slowapp        opens it with a line that `line` sets: normal, slow 3, hang or down
#   slowshell on   new zsh terminals of the test session take 7 s to start; slowshell off ends that
#   agent F        adds a line at the top of the file F, as an agent would
#   H ...          hc on the test session
#   save_keys      keeps a copy of ~/.ssh/authorized_keys to compare with
#   cleanup        stops and removes what the checks made; `cleanup keep-key` accepts a new key
#
# It never writes to ~/.zprofile, ~/.ssh or the sessions, preferences and app you use every day.

W=$HOME/wooloo-0.6.0            # the version to check
O=$HOME/wooloo-0.6.0-old        # 0.5.0, to update from
B=$HOME/wooloo-0.6.0-before     # the version to compare the performance with
T=$HOME/wooloo-0.6.0-test       # what the checks make
R=$T/repo
RESULTS=$HOME/wooloo-0.6.0-results   # what `cleanup` leaves
ID=dev.wooloo.core-review       # the identity of both test apps
SESSION=wooloo-060-check        # for hc and for herdr; nothing else uses this name
CORE_STATE=${XDG_STATE_HOME:-$HOME/.local/state}/herdr-core/$SESSION

# HC_SOCKET, when it is exported, wins over HC_SESSION: these commands would then act on that other core.
H() { env -u HC_SOCKET ZDOTDIR="$T/shell" HC_SESSION=$SESSION hc "$@"; }
line() { echo "$*" > "$T/line/line"; }
agent() { perl -pi -e 'print "// agent '"$(date +%T)"'\n" if $. == 1' "$1"; }

slowshell() {
    case $1 in
        on) touch "$T/shell/slow";;
        off) rm -f "$T/shell/slow";;
        *) echo "slowshell on, or slowshell off"; return 1;;
    esac
}

open_app() {
    local folder=$1; shift
    env -u HC_SOCKET open -n "$folder/build/core-review/Build/Products/Debug/wooloo.app" --env WOOLOO_DISABLE_UPDATES=1 --env WOOLOO_SESSION_STORAGE_ROOT="$T/state" "$@"
}
app() { open_app "$W"; }
oldapp() { open_app "$O"; }
slowapp() { line normal; open_app "$W" --env PATH="$T/line:$PATH"; }

stop_here() { echo "STOP: $*"; return 1; }
test_git() { git -C "$1" -c user.name=test -c user.email=test@example.invalid "${@:2}"; }
test_app_runs() { pgrep -f 'core-review.*MacOS/wooloo' > /dev/null; }
herdr_session_exists() { herdr session list 2> /dev/null | grep -q "$SESSION"; }
# With the release's pinned packages: left to resolve them, Xcode may build with others than the ones shipped.
build() {
    (cd "$1" && xcodebuild -project wooloo.xcodeproj -scheme wooloo -configuration Debug -destination 'platform=macOS' \
        -derivedDataPath build/core-review WOOLOO_APP_BUNDLE_IDENTIFIER=$ID \
        -disableAutomaticPackageResolution -skipPackageUpdates build)
}

# Core gives its terminals the ZDOTDIR of the shell that ran `hc server start`. Started by the app or
# by any other command, it doesn't.
start_sessions() {
    H server start > /dev/null || { stop_here "the herdr-core test session does not start."; return 1; }
    herdr --session "$SESSION" api snapshot > /dev/null 2>&1 && return 0
    nohup herdr --session "$SESSION" server > /dev/null 2>&1 &
    local i
    for i in $(seq 20); do
        sleep 0.5; herdr --session "$SESSION" api snapshot > /dev/null 2>&1 && return 0
    done
    stop_here "the Herdr test session does not start."
}

# Ends and removes every terminal and Space of the test sessions, and the sessions.
remove_sessions() {
    local left=0 i
    if [ -d "$CORE_STATE" ]; then
        for i in $(H ls --all --json | python3 -c 'import json, sys
for t in json.load(sys.stdin)["terminals"]: print(t["address"])'); do
            H kill "$i" > /dev/null 2>&1; H rm "$i" > /dev/null 2>&1
        done
        H server stop > /dev/null && rm -rf "$CORE_STATE" || { echo "The herdr-core session $SESSION is still there."; left=1; }
    fi
    if herdr_session_exists; then
        herdr session stop "$SESSION" > /dev/null 2>&1
        herdr session delete "$SESSION" > /dev/null || { echo "The Herdr session $SESSION is still there."; left=1; }
    fi
    return $left
}

prepare() {
    [ "$PWD" = "$W" ] || { stop_here "go to $W first."; return 1; }
    [ ! -e "$T/ready" ] || { stop_here "this was done already. Use 'again', or 'cleanup' to end."; return 1; }
    local tool i
    for tool in xcodebuild hc herdr python3 zsh; do
        command -v "$tool" > /dev/null || { stop_here "$tool is missing."; return 1; }
    done
    ! test_app_runs || { stop_here "quit the test app first."; return 1; }
    if [ -e "$T" ]; then
        echo "An earlier 'prepare' did not finish: beginning again."
        remove_sessions && rm -rf "$T" || return 1
    elif [ -e "$CORE_STATE" ] || herdr_session_exists; then
        stop_here "a session $SESSION exists, and it is not from these checks."; return 1
    fi

    build "$W" || { stop_here "the build failed."; return 1; }
    if [ ! -e "$O" ]; then git worktree add --detach "$O" v0.5.0 || { stop_here "Git failed."; return 1; }; fi
    build "$O" || { stop_here "0.5.0 could not be built."; return 1; }

    mkdir -p "$T/line" "$T/state" "$T/shell" "$T/crew" "$R/app" "$R/lib" || return 1

    # The stand-in for hc that can be slow or down. Only `slowapp` uses it.
    command -v hc > "$T/line/real"
    cp scripts/manual-slow-hc.py "$T/line/hc" && chmod +x "$T/line/hc" || return 1
    line normal
    "$T/line/hc" --version || { stop_here "the stand-in for hc does not run."; return 1; }

    # The startup files of zsh in the test session: they read your own, and .zprofile can be slow.
    cat > "$T/shell/.zshenv" <<EOF
ZDOTDIR='${ZDOTDIR:-$HOME}'
[ -r "\$ZDOTDIR/.zshenv" ] && . "\$ZDOTDIR/.zshenv"
WOOLOO_CHECK_ZDOTDIR=\$ZDOTDIR
export ZDOTDIR='$T/shell'
EOF
    for i in .zprofile .zshrc .zlogin; do
        cat > "$T/shell/$i" <<EOF
ZDOTDIR=\$WOOLOO_CHECK_ZDOTDIR
[ -r "\$ZDOTDIR/$i" ] && . "\$ZDOTDIR/$i"
ZDOTDIR='$T/shell'
EOF
    done
    echo "[ ! -e '$T/shell/slow' ] || sleep 7" >> "$T/shell/.zprofile"

    # A repository with changes to review, and one for a crew.
    for i in $(seq 60); do echo "let value$i = $i"; done > "$R/app/values.swift"
    printf 'func other() {\n    print("one")\n}\n' > "$R/lib/other.swift"
    printf '# Notes\n\nFirst line.\n' > "$R/notes.md"
    printf 'a:\n  b: 1\n  c: 2\n' > "$R/config.yaml"
    printf '<ul>\n  <li>one</li>\n\n  <li>two</li>\n</ul>\n' > "$R/page.html"
    ln -s app/values.swift "$R/link.swift"
    test_git "$R" init -q -b main && test_git "$R" add -A && test_git "$R" commit -qm start || { stop_here "Git failed."; return 1; }
    perl -pi -e 's/= 5$/= 500/' "$R/app/values.swift"; test_git "$R" add app/values.swift      # a staged change
    perl -pi -e 's/= 20$/= 2000/; s/= 40$/= 4000/' "$R/app/values.swift"                       # two that are not
    echo 'Second line.' >> "$R/notes.md"; perl -pi -e 's/one/two/' "$R/lib/other.swift"
    echo '# Crew test' > "$T/crew/README.md"
    test_git "$T/crew" init -q -b main && test_git "$T/crew" add -A && test_git "$T/crew" commit -qm start || { stop_here "Git failed."; return 1; }

    defaults delete $ID > /dev/null 2>&1      # what another test left
    defaults write $ID WoolooHerdrCoreConnections -bool true
    start_sessions || return 1
    herdr --session "$SESSION" workspace create --cwd "$R" --label herdr-test > /dev/null || { stop_here "the Herdr test session does not answer."; return 1; }
    oldapp || { stop_here "0.5.0 does not open."; return 1; }
    touch "$T/ready"
    echo "READY. The test app is open, as 0.5.0."
}

again() {
    [ -e "$T/ready" ] || { stop_here "nothing is prepared. Use 'prepare'."; return 1; }
    start_sessions && app
}

save_keys() {
    mkdir -p "$RESULTS"
    [ ! -e "$RESULTS/authorized_keys-before" ] || { echo "The copy was made already."; return 0; }
    if [ -e ~/.ssh/authorized_keys ]; then cat ~/.ssh/authorized_keys; fi > "$RESULTS/authorized_keys-before" &&
        echo "Copied to $RESULTS/authorized_keys-before."
}

cleanup() {
    [ -d "$W" ] || { stop_here "$W is not there."; return 1; }
    ! test_app_runs || { stop_here "quit the test app first."; return 1; }
    if [ -n "$(git -C "$W" status --short -- woolooTests/Snapshots)" ]; then
        stop_here "there are new pictures in $W/woolooTests/Snapshots. Save the ones to keep, and undo them there."; return 1
    fi
    local keys=$RESULTS/authorized_keys-before checkout failed=0 i
    if [ -e "$keys" ] && [ "$1" != keep-key ]; then
        if ! { cat ~/.ssh/authorized_keys 2> /dev/null; true; } | cmp -s - "$keys"; then
            echo "STOP: ~/.ssh/authorized_keys is not as it was before section 4 (< before, > now):"
            { cat ~/.ssh/authorized_keys 2> /dev/null; true; } | diff "$keys" -
            echo "Remove the phone's line yourself, or use 'cleanup keep-key' to leave the file as it is now."
            return 1
        fi
    fi

    mkdir -p "$RESULTS"
    [ ! -d "$W/build/perf" ] || cp -R "$W/build/perf/." "$RESULTS/perf-0.6.0/" || { stop_here "the results of section 5 can't be copied."; return 1; }
    [ ! -d "$B/build/perf" ] || cp -R "$B/build/perf/." "$RESULTS/perf-before/" || { stop_here "the results of section 5 can't be copied."; return 1; }
    remove_sessions || { echo "NOT DONE: nothing else was removed. Stop that session and use 'cleanup' again."; return 1; }
    defaults delete $ID > /dev/null 2>&1
    rm -rf "$T" || failed=1
    checkout=$(git -C "$W" worktree list --porcelain | sed -n '1s/^worktree //p')
    cd "${checkout:-$HOME}" || return 1
    for i in "$B" "$O" "$W"; do
        [ ! -d "$i" ] || git worktree remove --force "$i" || { echo "$i is still there."; failed=1; }
    done
    if [ $failed = 0 ]; then echo "DONE. What you may want to keep is in $RESULTS."; else echo "NOT DONE: see the lines above."; return 1; fi
}
