## Context

The table draws hunks and selects lines (#388) and asks a `DiffActions` what is available (#386). The review surface (#390) knows the scope, the viewed marks and the patches on screen. The staging core (#389) acts on **lines and hunks of a text file**: `stagingBase(for:)` reads the index entry, its content, the clean work-tree hash and the facts that refuse line actions in one round trip; `stage`, `unstage` and `discard` take a `LineSelection` (the file's parsed patch, the chosen line ids, `patchWasCut`) and that base, and throw `.changed` when the patch's `index` line or the work tree no longer matches. This change connects them and adds what is missing: whole-file operations, restore for undo, and the behaviour that is not Git's (undo, confirmation, tabs). Epic decisions: D4, D6, D8.

## Decisions

### 1. Availability is a pure function of scope, target and file

`ReviewActions.availability(of:for:)` answers from data the session already has, with no I/O:

| Scope | stage | unstage | discard |
|---|---|---|---|
| Unstaged | file, hunk, lines | not offered, "Already unstaged" | file, hunk, lines |
| Staged | not offered | file, hunk, lines | not offered, "Discard works on unstaged changes; switch to Unstaged" |
| All, Branch | not offered, "This view only reads; switch to Unstaged" | same, "Staged" | same, "Unstaged" |

Then the file decides. A hunk or line target on a file the core refuses at that granularity (binary, symlink, gitlink, unmerged, skip-worktree or sparse, not UTF-8, patch cut at the size limit, **untracked or new**) is unavailable with the core's own reason (`GitStagingRefusal`; for an untracked file the core's "Stage the whole file first"); the file-level action stays available when design 4 allows it. An unmerged file offers no action at all ("Resolve the conflict first"), and a gitlink none ("Use git in a terminal for submodules"). A discard of a file with an editor tab that has unsaved changes is unavailable ("Save or close the editor tab first"); stage and unstage are not affected by tabs (design 6). While an action runs in a worktree every action there is unavailable ("Working…"); actions on one worktree run one at a time, in the order asked, and an undo or redo step counts as one: while it runs, actions are unavailable too. While Ignore Whitespace is on (#391), the patch on screen is not the bytes on disk, so hunk and line targets are unavailable with `DiffOptions.hunkActionsOffReason`; file-level actions stay available. The core's `checkedBase` refusal is still the guarantee; the table must not offer an action that would only fail. A whole-file discard of an intent-to-add file goes to the Trash like an untracked file's, so over SSH it is unavailable with the same reason.

### 2. The race token is the core's, read at action time

The listing's viewed-key hashes are **not** a token: they are raw `--no-filters` hashes of the work tree against the HEAD blob and say nothing about the index blob the core checks. At action time the session:

1. reads `WorkspaceFiles.stagingBase(for:at:)` for the path in one round trip (design 3 extends that read for file-level actions);
2. builds a `LineSelection` from the patch **on screen** (the `DiffFile` of the table's row model and the chosen line ids; a hunk is all of its change lines), with `patchWasCut` from the review's patch read;
3. calls the core, which refuses `.changed` by itself when the patch's `index` line, the index entry or the work tree no longer match.

The review's patches carry `--full-index` (`ReviewPatchRead` through `pinnedDiff`), so the `index` line has full ids that the core can compare with the base's blob; a test asserts that a review patch's `index` line has 40-character ids (64 in a SHA-256 repository). `.changed` refreshes that file and says "The file changed; review it again". Nothing is applied against a diff the person did not see.

The guarantee is the core's: its index-line check (the patch's new side against the base's `workTreeHash`) and the index entry. On top of it the session makes an **early refusal** for a file the live updates have marked stale since its patch was loaded (the raw hash from the plan read differs from the one the session holds for that file). That check only saves the person a round trip with a clearer message; the action would be refused by the core without it, and the check is never relied on for safety and is not a token.

A selection that crosses hunks is one core call per file with all chosen lines, so a file is staged atomically or not at all. Files are separate calls (design 8).

### 3. The plan read, and the size decided before writing

Before any write, the session runs one **plan read** per file: `stagingBase`'s script text (extracted to an `internal` helper in #389's file, access level or extraction only) plus, in the same shell and the same round trip, the extras actions need: the raw (`--no-filters`) hash of the work-tree file, its size, its mode (executable bit), the raw bytes **if they are within the cap**, the symlink target when it is a symlink, and the HEAD entry of the path (and of the old path of a rename). The result is the token for file-level actions (the index entry and the predicted staged entry) and the "before" state for undo.

`ReviewDiscardPlan` is a pure function of the plan read and the target. It decides, before anything is written: whether to ask, with which wording, and whether the action is undoable. The rule uses the size the read returned: content to keep ≤ 1 MB per file and ≤ 4 MB per entry (design 5); larger means "ask, cannot be undone" and no bytes are kept. Undo never depends on the core's `previousContent` (which is the clean form and is absent above 1 MB).

### 4. File-level operations (new, in `WorkspaceFiles+GitRestore.swift`)

All index writes go through the shared lock function (design 7); all of them check under the lock and either do everything or nothing. Verdicts use the core's vocabulary (`index-changed`, `worktree-changed`, `busy`, a refusal reason) and error type (`GitStagingError`).

- **Stage a file, with `git add` semantics.** Under the lock: the index entry equals the plan read's (or is absent), and the work tree is what the plan read saw. Then, on the locked copy (`GIT_INDEX_FILE`), `git add --` of the path: the clean filter runs, the executable bit follows `core.fileMode` (an existing entry keeps its mode when the setting is off), a symlink becomes a 120000 entry, and a path that is gone from the work tree becomes `update-index --force-remove`. After the add, the staged entry is read from the locked copy and compared with the one the plan read predicted; any difference is `worktree-changed` and the copy is dropped, so a file edited while the script ran is never staged unseen. Covers binary, new and untracked files, deletions and mode-only changes. An intent-to-add entry is replaced by the content (its mark is lost, as D3 documents). Refusals: unmerged entries, gitlinks, a work-tree path that is neither a regular file, a symlink nor absent. A clean filter that fails is reported with its message and leaves the index as it was (only the copy was touched).
- **Unstage a file.** Under the lock: the index entry equals the plan read's. Then restore the HEAD entry (`update-index --cacheinfo <mode>,<blob>,<path>`), or remove the entry when HEAD has none (a new file, or an unborn HEAD). A renamed file (the listing's `originalPath`) is both paths in the same lock: the new path's entry is removed and the old path's HEAD entry is restored, all or nothing. Refusals: unmerged entries and gitlinks in either side.
- **Discard a tracked file.** The index content goes to the work tree **through smudge**, with the core's discard write: a temporary file next to the target, the target's mode (a new file takes the index entry's mode), `git cat-file --filters --path=<path> <indexblob>`, the raw-hash check immediately before `mv`. An index entry that is a symlink recreates the symlink. It covers a deleted file (recreated) and a staged-added file (`A.`, `AM`: the work tree returns to what is staged; the Trash is never used for it). Refusals: unmerged entries, gitlinks, a read-only target, an index entry that changed since the plan read.
- **Discard an untracked file** goes to the Trash with `WorkspaceFiles.trash`, after the raw-hash check; it is never unlinked.
- **Discard an intent-to-add file** does two things as one action: under the lock it removes the i-t-a entry (checked to still be i-t-a and the work tree to still be what was read), then moves the file to the Trash; if the move fails the entry is put back (`git add -N` on the locked copy) so the person is left with what they had. Removing the entry first, and only then the file, means no phantom deletion can be left.

### 5. Undo records states, not recipes

`ReviewUndo` holds an `UndoManager` created by the session, with 50 levels. An entry is one action. It stores, per path, the state before and after:

- **Index change** (stage, unstage, i-t-a): the index entry before and after, each one of *absent*, *entry (mode, blob)* or *intent-to-add*. **Restore index entry** writes the "before" state only if the current entry equals "after", under the lock of design 7. Writing *intent-to-add* uses `git add -N` on the locked copy: `--cacheinfo` with the empty blob would make a staged empty file, which is a different state. Redo is the same with the two swapped.
- **Work-tree content** (hunk, line and file discard of content): the raw bytes and mode before, and the raw hash after (one shared shell snippet hashes a regular file's bytes and a symlink's **link text**, including readlink's trailing newline as #390's viewed key does, in the plan read, the printed hash and the undo and redo guards alike, because `hash-object --no-filters -- <path>` would follow the link), **printed by the script that wrote the file**, computed on the temporary file immediately before the `mv` (`after=$(git hash-object --no-filters -- "$tmp")`), so no read of the work tree after the action decides it and an agent's write after the `mv` can never become "after". This needs one change in #389's discard script (R4, below); our own file-level discard and restore scripts print their written hash the same way. **Restore bytes** writes raw bytes with **no filters** (not the core's discard script, which smudges): a temporary file next to the target, the target's mode, or when the target is absent the mode recorded in the entry; and the raw hash of the target must equal "after" immediately before `mv`. **Redo** re-checks that the raw hash equals the "before" hash (the bytes the undo wrote) and writes the "after" bytes, so an entry keeps both byte strings and both count towards the cap.
- **Trash** (untracked file; i-t-a file): the `WorkspaceTrashedItem` that `WorkspaceFiles.trash` returned. Undo moves it back with the explorer's inverse (`WorkspaceFileEdit`), and refuses if the path is occupied again. For an i-t-a file the entry also holds the i-t-a index state: undo first checks both guards (the path is free, and the path has no index entry), then brings the file back and then writes the i-t-a entry with `git add -N` under the lock; if the second step is refused after the file came back, the file is moved to the Trash again and the whole undo is refused. Redo removes the entry and trashes the file again, under the same checks.

**A deleted file recreated by a discard** (a file-level discard of a tracked file that was absent from the work tree): "before" is *absent*. Undo removes the file with `rm`, not the Trash (its content is the index blob, so nothing is lost), and only if its raw hash equals "after"; otherwise it is refused. Redo recreates it from the index content only if the path is still absent.

A refused undo changes nothing, says why in a transient message ("Not undone: the file changed after the discard") and the entry is dropped so the stack does not stay stuck. Entries survive a refresh of the diff (they speak of files) and are dropped when the session closes. The kept bytes stay in memory and are never written to disk by wooloo.

**The cap.** 1 MB per file and 4 MB per entry, counting both byte strings of a work-tree entry (a 1 MB file costs 2 MB). A discard that would exceed it asks ("This cannot be undone"), keeps nothing and registers no entry. Index entries have no cap.

**Registering.** The blocking work returns the entry; the **main actor** then registers it with the undo manager, inside one undo group (`beginUndoGrouping`/`endUndoGrouping`, with `groupsByEvent` off), so one action, even a multi-file one, is one ⌘Z. The registration runs after the work returned and never inside the blocking closure.

**Focus.** Undo and Redo reach the manager through the responder chain only while the review has focus: the table overrides `undoManager`; header and toolbar buttons never become first responder (`refusesFirstResponder`), and after an action the session returns focus to the table. The table also implements `undo:`, `redo:` and their validation (titles "Undo Stage Hunk", off with nothing to undo), so Edit > Undo and Redo reach the review's manager through the first responder. A window-level answer (`windowWillReturnUndoManager`) was tried and dropped: a window that was asked once keeps the undo manager it made, and the Edit menu asks early, so the delegate's answer never took effect (found by `ReviewUndoWindowTests` on the first CI run on a Mac). The editors and the explorer keep their own managers, and a text field of the review keeps its field editor's, so one ⌘Z never acts in two places.

### 6. Confirmation and editor tabs

| What is discarded | Asks? |
|---|---|
| One hunk, or a line selection inside one file | No (undoable) |
| A whole file, or anything in two or more files | Yes: names the file count and "You can undo this" |
| Anything whose previous content is over the cap | Yes, always: "This cannot be undone" |
| A whole untracked file, or an intent-to-add file | Yes as a file; goes to the Trash (and says so) |

Confirmation is an `NSAlert` sheet on the window with Discard as the destructive, non-default button. Stage and unstage never ask.

**Editor tabs.** *Discard* is refused while a tab of that path in that worktree has unsaved changes (design 1); *stage* and *unstage* are allowed, because they act on the disk content the person reviewed, not on the tab. A **clean** tab is reloaded after a discard and after its undo. The reload is guarded: the tab's saved text must still equal the disk content from the plan read (its raw bytes or hash), so a tab that someone changed in between is left alone.

### 7. One lock protocol, shared, not copied

The index lock lives in #389's `writeIndex` and is not duplicated. In this change's PR, `writeIndex` and the discard's write pieces become `internal`, or the lock skeleton is extracted into one small shared function that both files call (access level or extraction only; no change to what #389's scripts do, and its tests stay as they are; #391's 3.4 touches the same file, so the edit stays small). The restore operations and the file-level operations in `WorkspaceFiles+GitRestore.swift` call it, passing the checks and the `update-index` step, so every index write follows the 5a0e6d7/aa55b3a discipline:

1. create `index.lock` with `O_EXCL` (`set -C`); if it is held, the core's retry-and-wait policy applies (`stagingRetryDelays`), then `busy`: "Git is busy (another git process, maybe an agent)";
2. check **under the lock** that the entry is what the caller expects (and, where the caller asked, the work tree);
3. `cp -p` the index **into `index.lock` itself** (never a separate temporary file), apply `update-index` (or `add`, or `add -N`) with `GIT_INDEX_FILE="$lock"`, and `mv -f` the lock over the index, keeping the index's modification time so racily-clean entries are not hidden;
4. release the lock **before** printing any verdict, and `trap` HUP, INT, TERM and PIPE so a dropped SSH connection cannot leave `index.lock` behind.

Writing bytes to the work tree (restore bytes, discard) is not under the index lock; it follows the core's discard script except that restore bytes does not smudge (design 5).

**R4: the discard script prints what it wrote.** In #389's discard script, one line is inserted immediately before `mv -f "$tmp" "$f"`: `after=$(git hash-object --no-filters -- "$tmp") || exit 5`, and the success line becomes `ok $new $after`. `parseDiscardRead` and the verdict parsing accept the optional third field; the callers of #389 see no change in behaviour, and #389 gains a test that the printed hash equals `hash-object --no-filters` of the resulting file. This is part of this PR next to the access-level change (lead-approved) and keeps to the same limits: the rest of the script and its tests are untouched.

### 8. "Stage all viewed" and partial failure

A command in the review toolbar and the palette, enabled in Unstaged when at least one file is both viewed and has unstaged changes. It runs the file-level stage (design 4) on each such file in the order of the list, **one at a time**, and **stops at the first refusal**. It registers **one** undo entry for the files already staged, which restores exactly those files (their index entries) in one lock, all or nothing; a mismatch in any of them refuses the whole undo and names the first file that changed. When it stops early it says "Staged 3 of 5: <file> changed" (or the refusal's reason). Viewed marks are keyed by content (D8), so staged files stay viewed.

### 9. Where the code sits

- `ReviewActions` holds protocols for the core (`ReviewStaging`: the core's three calls, the plan read, the file-level operations and the restores), the scope, the listing and the viewed state, so model tests substitute a fake core and need no Git.
- `ReviewUndo` is the `UndoManager` wrapper and the entry kinds; Foundation plus `UndoManager`.
- The session performs: the plan read and the action through `WorkspaceFiles.blocking(at:)`, then invalidates `SharedLoads`, refreshes the affected files through the existing request gate, and registers the entry on the main actor (design 5).
- The table draws header buttons and context menu items from `availability`: hidden when there is no reason, dimmed with a tooltip when there is one.

## Alternatives considered

- **Undo by re-running the inverse action.** Rejected: after a refresh the hunk may have other bounds, and for discard there is no inverse without the old bytes. A guarded state swap is exact or refuses.
- **One app-wide UndoManager.** Rejected by D4.
- **Writing discarded bytes to a recovery file.** Rejected: it leaves possibly private content on disk outside the repository.
- **A second copy of the lock protocol in the new file.** Rejected by the lead: two copies would drift; the one in #389 is made reachable.
- **Using the listing's viewed-key hashes as the race token.** Rejected: they are raw hashes against the HEAD blob and carry no index blob.

## Risks

- Reloading a clean tab races with the store's own file watching; the guard in design 6 decides.
- Over SSH each action is one plan read and one or two script calls; the table shows the busy state per file until the refresh lands.
- Extracting the lock skeleton from #389's file touches code with its own tests; the extraction changes no script text for its callers.
