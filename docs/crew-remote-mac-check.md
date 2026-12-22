# Crew role on another machine: three checks on a Mac

About 30 minutes, once the preparation of section 1 is done. It answers what Docker could not (#440): how a real Claude behaves at both ends, whether it keeps its conversation after the access is cut, and what a restart of the core on a Mac leaves.

The `hc` commands, `session.sh`, `place.py` and the code that starts a crew were tried in Docker on Linux, with herdr-core 0.1.23 and a program that stands in for Claude. The app's windows, a real Claude and the drafts of 2.4 were not. **Nobody has run this on a Mac yet**, so a step that doesn't work as written is a result too: write it down and go on.

> **Test things only.** Everything here uses the session `wooloo-crew-check`, a project made for this in `/private/tmp/wooloo-crew-check`, and a build of wooloo with its own identity. Never use your own project, your usual session or the installed wooloo.
>
> **What you give away while it lasts:** any program of your account on the other machine can type into the test lead's terminal as if it were you, and so run commands on this Mac. Use a machine that is yours. Section 5 ends that access.
>
> **The commands name the test session themselves.** They use `testhc`, `onbox` and `boxhc`, which section 1 loads, and never `hc` or `ssh` alone. In a Terminal window where you haven't loaded them you get `command not found` and nothing happens: load them there and paste the block again. Paste one block at a time.

## 1. Before you start

You need:
- a Mac with Xcode 26, herdr-core 0.1.23 (`hc --version`) and Claude Code signed in;
- **another machine**, macOS or Linux, that you reach with `ssh` and a key, without typing a password, with Claude Code signed in. The test uses a little of your Claude quota on both.

Build the test app. This can take a while, so do it earlier. It uses a folder of its own, `~/wooloo-crew-check-src`, so your checkout keeps its branch and your changes:

```sh
git -C ~/devel/wooloo fetch origin &&
git -C ~/devel/wooloo worktree add --detach ~/wooloo-crew-check-src origin/main &&
git -C ~/wooloo-crew-check-src log -1 --oneline &&
xcodebuild -project ~/wooloo-crew-check-src/wooloo.xcodeproj -scheme wooloo -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath ~/wooloo-crew-check-src/build/crew-check \
  WOOLOO_APP_BUNDLE_IDENTIFIER=dev.wooloo.crew-check build
```

`~/devel/wooloo` is your checkout: only a new worktree is added to it. Write down the commit that it prints.

**Load the commands**, here and in every Terminal window that you open later. Change only `you@build-box`, to how you reach the other machine with `ssh`:

```sh
. ~/wooloo-crew-check-src/scripts/crew-remote-checks/mac/session.sh you@build-box
```

It prints the session and the machine. The other machine, in that session:

```sh
testhc machine add "${BOX:?}" --name box --session wooloo-crew-check
```

If `hc` is missing there, it offers to copy it. Then:

```sh
testhc machine ls
onbox 'mkdir ~/wooloo-crew-check-project && cd ~/wooloo-crew-check-project && git init -q && pwd'
```

`box` should be connected. If the second line says that the folder exists, stop: section 5 deletes that folder. Copy the path that it printed into this one:

```sh
REMOTE=/home/you/wooloo-crew-check-project
```

The project, with a crew of two:

```sh
mkdir -p "${PROJECT:?}/.herdr" "${SUPPORT:?}"
git init -q -b main "${PROJECT:?}" && git -C "${PROJECT:?}" commit -q --allow-empty -m "Start"
cat > "${PROJECT:?}/.herdr/crew.toml" <<'EOF'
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
```

Let Claude trust both folders, or its question would stop the start. Claude keeps the answer in `~/.claude.json`, one entry for each folder, on both machines. Open it, accept, and type `/exit`:

```sh
(cd "${PROJECT:?}" && claude)
```

```sh
ssh -t "${BOX:?}" 'cd ~/wooloo-crew-check-project && claude'
```

If `claude` isn't found in the second one, note it. wooloo looks for it in the same way.

Place `helper` on the other machine. The script shows what that machine gets access to and asks you to type `box`:

```sh
~/wooloo-crew-check-src/scripts/crew-remote-checks/mac/place.py "${PROJECT:?}" box helper lead "${REMOTE:?}" "${SUPPORT:?}"
```

**Do this before the crew starts for the first time**, or `helper` starts on this Mac.

Open the test app:

```sh
defaults write dev.wooloo.crew-check WoolooHerdrCoreConnections -bool true
open -n "${APP:?}" --env WOOLOO_DISABLE_UPDATES=1 \
  --env WOOLOO_RUNTIME_ROOT="${SUPPORT:?}" --env WOOLOO_SESSION_STORAGE_ROOT="${SUPPORT:?}"
```

In its setup choose **Use herdr-core (preview)**, enter the session `wooloo-crew-check` and connect. Read the status bar at the bottom: if it shows another session, stop there. Create a Space on `/private/tmp/wooloo-crew-check/crew-check-project`.

## 2. A real Claude at both ends

1. In the **Crew** tab's "⋯" menu choose **Start Crew…**. The plan shows again what `box` gets access to, which you accepted in Terminal: the app keeps the answer with the id of the machine, which the script doesn't know. **You should see** the start button off until you tick **I allow box to have this access**. Tick it and start.
   **You should see** a new tab for `lead`. `helper` has no tab, because the app doesn't show it yet. In Terminal:
   ```sh
   testhc ls
   ```
   It lists lead's `tN` and helper's `box/tN`. Put the number of helper's here:
   ```sh
   HELPER=t1
   ```
   Both should say `claude-code`. If a start fails, copy the text: it is the most useful result.
2. In lead's tab write: *Ask helper to answer with the word PINEAPPLE and tell me what it says.*
   **You should see** lead send it with `wooloo-crew`, and after a while an answer that begins with `<hc from="box/…">`. wooloo may say that it can't confirm the delivery; that is expected today.
3. Look at the other side: `testhc read "box/${HELPER:?}"`. **You should see** the message once, starting with `[crew message`, sent and not waiting in the input box.
4. A draft holds a message back. Run `testhc attach "box/${HELPER:?}"`, type `half a draft` **without Enter**, and leave with `ctrl+\`. Right away, ask lead: *Send helper the word MANGO.*
   **You should see** lead say that it could not confirm it. Now run `testhc read "box/${HELPER:?}" | tail -15` and copy the result: either only your draft is there, or `MANGO` was added to it and sent as one message. We want to know which.
   To go on, run the `testhc attach` line again, clear the draft if it is still there, and leave with `ctrl+\`.

## 3. The conversation after the access is cut

*Revoke* ends the lead's terminal, which is what gives the other machine its access, and starts lead again in a new one.

1. See the access that the other machine has now:
   ```sh
   HUB=$(boxhc --json get "${HELPER:?}" | sed -E 's/.*"parent":"([^"]*)".*/\1/'); echo "$HUB"
   ```
   ```sh
   boxhc read "${HUB:?}" | tail -5
   ```
   **You should see** a name with `/t` and a number, and then the lead's screen.
2. In the Crew tab, open the "⋯" menu and choose **Revoke Machine Access…**. **You should see** at once which terminal ends (the one of step 1), and a little later what lead and helper do afterwards: both resume their conversations.
3. Choose **Revoke and Start Again**. **You should see** the words "Revoked" and a new tab for lead. Run the last block of step 1 again: **you should see** `denied`.
4. Ask lead: *Which two words did I ask you to send to helper?* **It should know them.**
5. Run `testhc ls` and `testhc read` with helper's new address, `box/tN`. **You should see** its earlier conversation, in a new terminal. If the app says that it left helper alone, copy the reason.
   Then ask lead to send one more word. **It should arrive and be answered**, which shows that the new access works.

## 4. The core stops and starts

1. See who runs the core, and copy what it prints:
   ```sh
   testhc server status
   launchctl list | grep -i -E 'herdr|hc'
   ```
2. Quit the test app and open it again with the `open` command of section 1. **You should see** lead's tab as it was, with Claude still running.
3. Stop and start the test core:
   ```sh
   testhc server stop && testhc server start && testhc ls
   ```
   **You should see** lead at the same address, but as a shell instead of `claude-code`, and helper still running.
4. **Start Crew…** again. **You should see** a warning that lead is at a shell, and then lead resumed in the same tab. Ask it again for the two words.

Don't restart the Mac halfway: macOS can empty `/private/tmp` then, and the test project is there. If you open a new Terminal window, load the commands of section 1 there again.

## 5. Undo everything

Do all of it, even if you stopped halfway, and paste the block whole. `machine rm box` cuts the access at once, and the rest removes what could give it back. It stops before it deletes anything if the commands of section 1 aren't loaded or a core can't be stopped.

```sh
(
  set -eu
  crewcheck
  testhc machine rm box || echo "box was not there"
  pkill -f "${APP:?}/Contents/MacOS/wooloo" || echo "the test app was closed"
  testhc server stop
  boxhc server stop
  defaults delete dev.wooloo.crew-check || echo "no settings"
  rm -rf /private/tmp/wooloo-crew-check
  rm -rf "${HOME:?}/.local/state/herdr-core/wooloo-crew-check"
  onbox 'rm -rf "${HOME:?}/wooloo-crew-check-project" "${HOME:?}/.local/state/herdr-core/wooloo-crew-check"'
  git -C "${HOME:?}/devel/wooloo" worktree remove "${HOME:?}/wooloo-crew-check-src"
  echo "All done"
)
```

It ends with `All done`. If it stops before, copy the last lines: with the other machine off, for example, `boxhc` fails, and the block can be pasted again when it is back. After `All done` the commands are still loaded, but their file is gone.

If git refuses to remove the folder because it has changes, look at them with `git -C ~/wooloo-crew-check-src status`. If they are only from the build, run the `git` line of the block with `--force` at the end.

What is left are Claude's conversations and the crew's notes, all with `crew-check-project` in their name. See them first, and delete them if you want:

```sh
ls -d ~/.claude/projects/*crew-check-project* ~/.local/share/herdr-crew/memory/crew-check-project-*
onbox 'ls -d ~/.claude/projects/*crew-check-project* ~/.local/share/herdr-crew/memory/crew-check-project-*'
```

Claude's file `~/.claude.json` also keeps an entry for the test folder, on each machine: the answer you gave in section 1. It gives nothing to anyone while the folder doesn't exist, and there is no need to edit the file.

If `testhc machine add` copied `hc` to the other machine, it stays there too.

## 6. What to send

- The commit, `sw_vers`, `hc --version` and `claude --version` of both machines.
- For each numbered step: as described, or what you saw instead.
- Where it differs: the text the app showed, `testhc ls`, and the last 30 lines of `testhc read` for the terminal in question.
- Always the result of 2.4 and what 4.1 prints.

Read the texts before you send them: they can have names and paths of your machines.
