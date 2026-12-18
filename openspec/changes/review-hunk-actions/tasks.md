## 1. Preparation (after #389 and #390 are in the epic)

- [ ] 1.1 Merge `epic/diff-review`; read #389's API and #390's session. List which internals the core offers for the restore primitives (lock, script pieces, atomic write); ask the lead before changing anything in #389's file. Check the `git-hunk-staging` spec for requirement-name collisions with the ADDED ones.
- [ ] 1.1b `WorkspaceFiles+GitRestore.swift` (new file, added to the project, ids with the `C9` prefix): restore index entry under `index.lock` as in design 3b, and write bytes under the hash guard.
- [ ] 1.2 Name the seam `ReviewStaging` (protocol over the core's functions) so the model tests use a fake.

## 2. Model (Foundation, tested on Linux)

- [ ] 2.1 `ReviewActions.availability`: the scope table, the file refusals with the core's reasons, dirty tab, busy.
- [ ] 2.2 Selection to core calls: hunk id and line ids to raw hunks, split per file; version token from the listing.
- [ ] 2.3 `ReviewUndo`: entry kinds (index, worktree, trash), guarded undo and redo, 50 levels, 1 MB and 4 MB caps, refusal messages.
- [ ] 2.4 Confirmation decision as a pure function (`ReviewDiscardPlan`: what is asked, with which wording, undoable or not).
- [ ] 2.5 Stage all viewed: selection of files, one action, one entry.
- [ ] 2.6 `ReviewViewedFile.load()` starts with `dispatchPrecondition(condition: .notOnQueue(<the writes queue>))` (m11 of #390, kept out of that PR to save a CI round).

## 3. Interface

- [ ] 3.1 Hunk header buttons and context menu items from `availability`; dimmed with a tooltip when there is a reason.
- [ ] 3.2 Line selection actions (stage/unstage/discard selected lines) and their keyboard equivalents handed to #391.
- [ ] 3.3 `undoManager` on the review's first responder; Edit menu Undo/Redo titles ("Undo Stage Hunk"); transient message for a refused undo.
- [ ] 3.4 Discard confirmation sheet; Trash for a whole untracked or new file; clean tab reload.
- [ ] 3.5 "Stage all viewed" in the toolbar and the palette (`ContentCommands`, `WoolooCommandAvailability`, `WoolooApp` menu).
- [ ] 3.6 Accessibility labels and VoiceOver actions for the buttons ("Stage hunk 2 of 5").

## 4. Tests (CI, macOS)

- [ ] 4.1 Availability matrix: every scope × action × target kind, including refusals and busy.
- [ ] 4.2 Undo/redo of stage, unstage, discard and trash against a fake core; refusal when the file changed; entry dropped after a refusal; caps; entries survive a refresh.
- [ ] 4.3 Dirty tab refuses a discard; clean tab reloads.
- [ ] 4.4 Confirmation: hunk and line selection do not ask; file and several files do; over the cap asks and registers no entry.
- [ ] 4.5 With a `WorkspaceGitSandbox` repository: stage a hunk and `git diff --cached` equals the selection; discard a hunk and the file equals the expected bytes; undo returns it.
- [ ] 4.6 Stage all viewed stages only viewed files and is one undo.

## 5. Mac checks (stay unticked, collected in #397)

- [ ] 5.1 Stage, unstage and discard by hunk and by line, with undo and redo, in a real repository, local and over SSH.
- [ ] 5.2 ⌘Z in the review undoes the review's action only; in the editor and the explorer it does not.
- [ ] 5.3 A refused undo after the agent edits the file shows the message and leaves the file as the agent wrote it.
- [ ] 5.4 A 2 MB file discard asks and cannot be undone; a whole untracked file goes to the Trash and comes back.

## 6. Close

- [ ] 6.1 Archive the change and merge the delta into `openspec/specs/git-hunk-staging/spec.md`.
