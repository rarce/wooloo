# Crew role on another machine: three checks on a Mac

About 30 minutes, once the preparation of section 1 is done. It answers what Docker could not (#440): how a real Claude behaves at both ends, whether it keeps its conversation after the access is cut, and what a restart of the core on a Mac leaves.

The `hc` commands, `place.py` and the code that starts a crew were tried in Docker on Linux, with herdr-core 0.1.23 and a program that stands in for Claude. The app's windows, a real Claude and the drafts of 2.4 were not. **Nobody has run this on a Mac yet**, so a step that doesn't work as written is a result too: write it down and go on.

> **Test things only.** Everything here uses the session `wooloo-crew-check`, a project made for this in `/private/tmp/wooloo-crew-check`, and a build of wooloo with its own identity. Never use your own project, your usual session or the installed wooloo.
>
> **What you give away while it lasts:** any program of your account on the other machine can type into the test lead's terminal as if it were you, and so run commands on this Mac. Use a machine that is yours. Section 5 ends that access.

## 1. Before you start

You need:
- a Mac with Xcode 26, herdr-core 0.1.23 (`hc --version`) and Claude Code signed in;
- **another machine**, macOS or Linux, that you reach with `ssh` and a key, without typing a password, with Claude Code signed in. The test uses a little of your Claude quota on both.

Build the test app. This can take a while, so do it earlier. It uses a folder of its own, `~/wooloo-crew-check-src`, so your checkout keeps its branch and your changes:

```sh
setopt interactivecomments nonomatch    # so that zsh takes these lines as they are
cd ~/devel/wooloo            # your checkout; only a new worktree is added to it
git fetch origin && git worktree add --detach ~/wooloo-crew-check-src origin/main
cd ~/wooloo-crew-check-src
git log -1 --oneline         # write it down
xcodebuild -project wooloo.xcodeproj -scheme wooloo -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/crew-check \
  WOOLOO_APP_BUNDLE_IDENTIFIER=dev.wooloo.crew-check build
```

**Use one Terminal window for everything on this Mac**, and set this first. Change only `BOX`:

```sh
setopt interactivecomments nonomatch
cd ~/wooloo-crew-check-src
BOX=you@build-box            # how you reach the other machine with ssh
export HC_SESSION=wooloo-crew-check
CHECK=/private/tmp/wooloo-crew-check
PROJECT=$CHECK/crew-check-project
```

The other machine, its folder and its session:

```sh
hc machine add "$BOX" --name box --session wooloo-crew-check
hc machine ls                                   # box, connected
ssh "$BOX" 'mkdir -p ~/crew-check-project && cd ~/crew-check-project && git init -q && pwd'
REMOTE=/home/you/crew-check-project             # what the line above printed
```

If `hc` is missing there, `hc machine add` offers to copy it.

The project, with a crew of two:

```sh
mkdir -p "$PROJECT/.herdr" "$CHECK/support" && cd "$PROJECT"
git init -q -b main && git commit -q --allow-empty -m "Start"
cat > .herdr/crew.toml <<'EOF'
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
name = "helper"
prompt = "You are {{NAME}}, a helper in a test crew. Answer what lead asks in one line and change no file."
EOF
cd -
```

Let Claude trust both folders, or its question would stop the start. Open it, accept, and type `/exit`:

```sh
(cd "$PROJECT" && claude)
ssh -t "$BOX" 'cd ~/crew-check-project && claude'
```

If `claude` isn't found in the second one, note it. wooloo looks for it in the same way.

Place `helper` on the other machine. The script shows what that machine gets access to and asks you to type `box`:

```sh
scripts/crew-remote-checks/mac/place.py "$PROJECT" box helper lead "$REMOTE" "$CHECK/support"
```

**Do this before the crew starts for the first time**, or `helper` starts on this Mac.

Open the test app:

```sh
defaults write dev.wooloo.crew-check WoolooHerdrCoreConnections -bool true
open -n build/crew-check/Build/Products/Debug/wooloo.app \
  --env WOOLOO_DISABLE_UPDATES=1 --env WOOLOO_RUNTIME_ROOT="$CHECK/support" \
  --env WOOLOO_SESSION_STORAGE_ROOT="$CHECK/support"
```

In its setup choose **Use herdr-core (preview)**, enter the session `wooloo-crew-check` and connect. Read the status bar at the bottom: if it shows another session, stop there. Create a Space on `/private/tmp/wooloo-crew-check/crew-check-project`.

## 2. A real Claude at both ends

1. In the **Crew** tab's "⋯" menu choose **Start Crew…** and start it.
   **You should see** a new tab for `lead`. `helper` has no tab, because the app doesn't show it yet. In Terminal:
   ```sh
   hc ls          # lead's tN, and box/tN
   HELPER=box/t1  # helper's address in that list
   ```
   Both should say `claude-code`. If a start fails, copy the text: it is the most useful result.
2. In lead's tab write: *Ask helper to answer with the word PINEAPPLE and tell me what it says.*
   **You should see** lead send it with `wooloo-crew`, and after a while an answer that begins with `<hc from="box/…">`. wooloo may say that it can't confirm the delivery; that is expected today.
3. Look at the other side: `hc read $HELPER`. **You should see** the message once, starting with `[crew message`, sent and not waiting in the input box.
4. A draft holds a message back. Run `hc attach $HELPER`, type `half a draft` **without Enter**, and leave with `ctrl+\`. Right away, ask lead: *Send helper the word MANGO.*
   **You should see** lead say that it could not confirm it. Now run `hc read $HELPER | tail -15` and copy the result: either only your draft is there, or `MANGO` was added to it and sent as one message. We want to know which.
   To go on, run `hc attach $HELPER`, clear the draft if it is still there, and leave with `ctrl+\`.

## 3. The conversation after the access is cut

There is no Revoke button yet. Closing the lead's tab cuts the access in the same way, and Bring Up does the rest.

1. See the access that the other machine has now:
   ```sh
   HUB=$(ssh "$BOX" "HC_SESSION=wooloo-crew-check hc --json get ${HELPER#box/}" | sed -E 's/.*"parent":"([^"]*)".*/\1/'); echo "$HUB"
   ssh "$BOX" "HC_SESSION=wooloo-crew-check hc read $HUB" | tail -5
   ```
   **You should see** a name with `/t` and a number, and then the lead's screen. If `ssh` doesn't find `hc`, write `~/.local/bin/hc` in its place.
2. Close lead's tab in the app and run the second line again. **You should see** `denied`.
3. Choose **Start Crew…** again. **You should see** the plan say `resume` for both, and a new tab for lead.
4. Ask lead: *Which two words did I ask you to send to helper?* **It should know them.**
5. Run `hc ls` and `hc read` with helper's new address. **You should see** its earlier conversation, in a new terminal. If the app says that it left helper alone, copy the reason.
   Then ask lead to send one more word. **It should arrive and be answered**, which shows that the new access works.

## 4. The core stops and starts

1. See who runs the core, and copy what it prints:
   ```sh
   hc server status
   launchctl list | grep -i -E 'herdr|hc'
   ```
2. Quit the test app and open it again with the `open` command of section 1. **You should see** lead's tab as it was, with Claude still running.
3. Stop and start the test core. `HC_SESSION` keeps this away from your other sessions:
   ```sh
   echo "$HC_SESSION"       # wooloo-crew-check, or don't go on
   hc server stop; hc server start; hc ls
   ```
   **You should see** lead at the same address, but as a shell instead of `claude-code`, and helper still running.
4. **Start Crew…** again. **You should see** a warning that lead is at a shell, and then lead resumed in the same tab. Ask it again for the two words.

Don't restart the Mac halfway: macOS can empty `/private/tmp` then, and the test project is there. If you open a new Terminal window, set the variables of section 1 again.

## 5. Undo everything

Do all of it, even if you stopped halfway. `hc machine rm box` cuts its access at once, and the rest removes what could give it back.

```sh
echo "$HC_SESSION"          # must print wooloo-crew-check
hc machine rm box
pkill -f 'crew-check.*MacOS/wooloo'
hc server stop
ssh "$BOX" 'HC_SESSION=wooloo-crew-check hc server stop'
defaults delete dev.wooloo.crew-check
rm -rf /private/tmp/wooloo-crew-check
rm -rf ~/.local/state/herdr-core/wooloo-crew-check
ssh "$BOX" 'rm -rf ~/crew-check-project ~/.local/state/herdr-core/wooloo-crew-check'
unset HC_SESSION
cd ~/devel/wooloo && git worktree remove ~/wooloo-crew-check-src
```

If git refuses the last line because the folder has changes, look at them with `git -C ~/wooloo-crew-check-src status`. If they are only from the build, add `--force`.

What is left are Claude's conversations and the crew's notes, all with `crew-check-project` in their name. See them first, and delete them if you want:

```sh
ls -d ~/.claude/projects/*crew-check-project* ~/.local/share/herdr-crew/memory/crew-check-project-*
ssh "$BOX" 'ls -d ~/.claude/projects/*crew-check-project* ~/.local/share/herdr-crew/memory/crew-check-project-*'
```

If `hc machine add` copied `hc` to the other machine, it stays there too.

## 6. What to send

- The commit, `sw_vers`, `hc --version` and `claude --version` of both machines.
- For each numbered step: as described, or what you saw instead.
- Where it differs: the text the app showed, `hc ls`, and the last 30 lines of `hc read` for the terminal in question.
- Always the result of 2.4 and what 4.1 prints.

Read the texts before you send them: they can have names and paths of your machines.
