# Throwaway: checks.sh on a disposable Mac. "The other machine" is a second account of the same Mac, over a real ssh, with a key made here.
set -u
sudo sysadminctl -addUser far -password "$(uuidgen)" -home /Users/far -shell /bin/zsh 2>&1 | tail -2
sudo createhomedir -c -u far > /dev/null 2>&1; sudo mkdir -p /Users/far/.ssh /Users/far/.local/bin
mkdir -p ~/.ssh; ssh-keygen -q -t ed25519 -N '' -f ~/.ssh/trial
sudo cp ~/.ssh/trial.pub /Users/far/.ssh/authorized_keys
# A stand-in for Claude, which is not on this Mac: it stays in front until it is ended.
printf '#!/bin/sh\nwhile read l; do :; done\n' > ~/.local/bin/claude; chmod +x ~/.local/bin/claude
sudo cp -R ~/.local/bin/. /Users/far/.local/bin/
sudo chown -R far:staff /Users/far; sudo chmod 700 /Users/far/.ssh; sudo chmod 600 /Users/far/.ssh/authorized_keys
printf 'Host box\n  HostName localhost\n  User far\n  IdentityFile ~/.ssh/trial\n  StrictHostKeyChecking accept-new\n' >> ~/.ssh/config; chmod 600 ~/.ssh/config
sudo launchctl enable system/com.openssh.sshd; sudo launchctl bootstrap system /System/Library/LaunchDaemons/ssh.plist 2>&1; sudo launchctl load -w /System/Library/LaunchDaemons/ssh.plist 2>&1 | head -2
sudo dseditgroup -o edit -a far -t user com.apple.access_ssh 2>&1 | head -1; sleep 2
echo "ssh: $(ssh -o BatchMode=yes box 'echo as $(whoami), home $HOME; $HOME/.local/bin/hc --version' 2>&1)"
git worktree add -q --detach ~/wooloo-crew-check-src HEAD
cp scripts/crew-remote-checks/mac/checks.sh ~/checks-copy.sh
sed "1,/^=== the steps/d" "$0" > ~/steps.sh
zsh -f ~/steps.sh 2>&1; exit
=== the steps, in zsh
. ~/checks-copy.sh
say() { echo; echo "=== $*"; }
quit() { pkill -f 'wooloo-crew-check-src/build/.*MacOS/wooloo'; sleep 3; }
look() { sleep 12; pgrep -fl 'wooloo-crew-check-src/build/.*MacOS/wooloo'; for p in $(pgrep -f 'wooloo-crew-check-src/build/.*MacOS/wooloo'); do ps eww -p $p | tr ' ' '\n' | grep '^WOOLOO_'; done; defaults read $ID | cut -c1-160 | head -20; screencapture -x ~/shot-$1.png; }
states() { H machine ls --json | python3 -c 'import json,sys;print([(m["name"],m["state"]) for m in json.load(sys.stdin)["machines"]])'; }
say refused; prepare; prepare nobody@localhost; again; machines
say prepare; s=$(date +%s); prepare box > ~/prepare.log 2>&1; echo "exit $? after $(($(date +%s)-s)) s"; grep -E "BUILD|STOP|READY|error:" ~/prepare.log; tail -4 ~/prepare.log | cut -c1-300
look prepared; prepare box; ls -a $T $P/.herdr; cat $P/.herdr/crew.toml | head -8
say machines; machines | cut -c1-140; folders; states
say "a terminal there"; H run --on build-box --bg --keep -- /bin/zsh -f; sleep 2; H ls; keep screen build-box/t1; ls $RESULTS
say "line off, hang, on"; line build-box off; sleep 2; states; line build-box on; sleep 8; states; line build-box hang; (sleep 25; echo hung: $(states)) ; line build-box on; sleep 8; states
say swap; onbox "readlink $THERE/studio"; swap there; onbox "readlink $THERE/studio"; swap back
say "cut_after_exit"; ( sleep 5; H send build-box/t1 "/Users/far/.local/bin/claude" > /dev/null; sleep 6; H --json get build-box/t1 | grep -o '"foreground":{[^}]*}'; echo "$(date +%T) ended"; onbox "pkill -f bin/claude" ) & cut_after_exit build-box/t1; date +%T; states; line build-box on; wait
say "access, and cleanup that refuses"; H run --bg --keep --label crew.remote=1 --name lead -- /bin/zsh -f; access; quit; cleanup; ls -d $T; cut_access
say "app running, cleanup refuses"; again; look again; cleanup; quit
say "what the build left in the checkout"; git -C $W status --short | head; echo "- [x] seen" >> $W/docs/crew-remote-mac-check.md
say "a folder of mine"; mv $T ~/aside; mkdir $T; touch $T/mine; prepare box; cleanup; ls $T; mv $T ~/mine-aside; mv ~/aside $T
say cleanup; cleanup; echo "exit $?"; pwd
say left; tail -1 $RESULTS/crew-remote-mac-check.md; setopt nonomatch; ls -d ~/wooloo* ~/.local/state/herdr-core/* 2>&1; defaults read $ID 2>&1 | head -2; git -C "$GITHUB_WORKSPACE" worktree list; ssh box 'ls -d ~/wooloo* ~/.local/state/herdr-core/* 2>&1; ps -x -o pid,command | grep -v grep | grep herdr-core'; pgrep -fl herdr-core
