## Context

The table already draws hunks and selects lines (#388) and asks a `DiffActions` what is available (#386). The review surface (#390) knows the scope, the viewed marks and the diff the person sees. The staging core (#389) takes a selection and a version token and either does the work or refuses with a reason. This change connects them and decides the behaviour that is not in Git: undo, confirmation, tabs. Epic decisions: D4, D6, D8.

## Decisions

### 1. Availability is a pure function of scope, target and file

`ReviewActions.availability(of:for:)` answers from data the session already has, with no I/O:

| Scope | stage | unstage | discard |
|---|---|---|---|
| Unstaged | file, hunk, lines | not offered, "Already unstaged" | file, hunk, lines |
| Staged | not offered | file, hunk, lines | not offered, "Discard works on unstaged changes; switch to Unstaged" |
| All, Branch | not offered, "This view only reads; switch to Unstaged" | same with "Staged" | same with "Unstaged" |

On top of the scope, the file decides: a hunk or line target on a file the core refuses at that granularity (binary, symlink, gitlink, unmerged, skip-worktree or sparse, not UTF-8, patch cut at the size limit) is `.unavailable(reason:)` with the core's own reason, and the file-level action stays available when the core allows it (a binary file can still be staged whole). The reasons are the core's strings, not rewritten here, so the two cannot drift. A discard of a file with unsaved editor changes is unavailable with "Save or close the editor tab first". While an action runs in a worktree, every action there is unavailable ("Working…"); actions on one worktree run one at a time, in the order asked.

### 2. The action runs against the diff on screen

`perform` hands the core the selection plus the version token of the diff the person is looking at: the index blob and the working-tree content hash of the file, which the review's listing already computes for the viewed key. If either changed, the core refuses (the agent edited the file, or something else staged), the session refreshes that file, and the person sees "The file changed; review it again". Nothing is applied against a diff the person did not see. A hunk target is resolved to its raw bytes through its `DiffHunkID`; a line target to the line ids inside one hunk's parse. A selection that crosses hunks is split per hunk and sent as one core call per file, so a file is staged atomically or not at all.

### 3. Undo records states, not recipes

`ReviewUndo` holds an `UndoManager` created by the session, with a levels limit of 50. The surface (the table's scroll view, and the session's toolbar) overrides `undoManager` so the Edit menu and ⌘Z reach it through the responder chain only while the review has focus; the document editors and the explorer keep their own, so one ⌘Z never undoes in another place. Each entry stores:

- **Index change (stage, unstage):** the index entry before and after for each path (`mode`, blob id, or absent), the worktree root and the path. Undo writes the "before" entry back with the core's `update-index --cacheinfo` (or `--force-remove` when it was absent) **only if** the index entry still equals "after". Redo is the same with the two swapped.
- **Worktree change (discard of content):** the exact bytes and mode before, the raw hash after. Undo writes the bytes back by the core's atomic, mode-preserving write **only if** the file's raw hash still equals "after". Redo re-applies by writing the "after" bytes under the same check, so the entry keeps both byte strings (each up to the cap).
- **Trash (whole untracked or new file):** the `WorkspaceTrashedItem` the explorer's `WorkspaceFiles.trash` returns. Undo moves it back with the explorer's inverse (`WorkspaceFileEdit`), and refuses if the original path is occupied again.

A refused undo does nothing to the file and says why in a transient message ("Not undone: the file changed after the discard"), and the entry is dropped so the stack does not stay stuck. Entries survive a refresh of the diff (they speak of files, not rows) and are dropped when the session closes. The "before" bytes are kept in memory only, never written to disk by wooloo.

**The cap.** The content a discard replaces is kept up to 1 MB per file, 4 MB per entry. If a discard would exceed it, the action asks (point 4), says "This cannot be undone", and registers no entry. Stage and unstage have no cap: their entries are two index entries.

### 3b. Restore primitives live in a file this change owns

The restore operations (write an index entry back, write bytes back under a hash guard) go in a new `wooloo/WorkspaceFiles+GitRestore.swift`, which this change adds to the Xcode project; nothing in #389's `WorkspaceFiles+GitStaging.swift` is edited, and if something there has to change, the lead decides first. The file reuses #389's internals (its script pieces and helpers), not a second variant of them. Writing an index entry follows #389's final lock discipline, as its scripts do:

1. take `index.lock` with `O_EXCL` (a noclobber create); if it is held, the core's retry-and-wait policy applies, then "Git is busy (another git process, maybe an agent)";
2. check **under the lock** that the entry is still the "after" state the undo entry recorded, so the check and the write cannot be separated by another writer;
3. `cp -p` the index to the temporary file, set `GIT_INDEX_FILE` to it, run `update-index --cacheinfo` (or `--force-remove`) there, and `rename` it over `index` while the lock is still held, so the swap keeps the index's permissions and is atomic;
4. release the lock before reporting any verdict, and `trap` PIPE (and the other exit paths) so a closed stdout cannot leave `index.lock` behind.

Writing bytes back to the working tree follows the core's discard script: temporary file next to the target, the target's mode, the raw-hash check immediately before `mv`. Tests reuse the core's sandbox cases for lock held, race refused and no stale `index.lock` after a failure.

### 4. Confirmation

| What is discarded | Asks? |
|---|---|
| One hunk, or a line selection inside one file | No (undoable) |
| A whole file, or anything in two or more files | Yes: names the file count and "You can undo this" |
| Anything whose previous content is over the cap | Yes, always: "This cannot be undone" |
| A whole untracked or new file | Yes as a file; goes to the Trash |

Confirmation is an `NSAlert` sheet on the window (the repository's pattern), with Discard as the destructive default-off button. Stage and unstage never ask.

### 5. Editor tabs

Before a discard (and before staging a hunk of a file whose tab has unsaved edits, which would stage something other than what the tab holds) the session asks `WorkspaceDocumentStore` for tabs of that path in that worktree. A dirty tab refuses the action (point 1). A clean tab is reloaded from disk after a discard (the store already reloads a clean document when its file changes; this change asks for it explicitly so the tab is current before the next action) and after an undo of it.

### 6. Stage all viewed

A command, in the review toolbar and the palette, enabled in Unstaged when at least one file is both viewed and has unstaged changes. It stages those files at file level (`git add`-equivalent through the core, including new files) as one action: one undo entry, one confirmation-free step. Viewed marks are keyed by content (D8), so a file stays viewed after it is staged; the action is idempotent.

### 7. Where the code sits

- `ReviewActions` is a `@MainActor`-free value type holding closures/protocols for the core (`ReviewStaging`: stage, unstage, discard, restore-index, write-bytes, trash), the scope, the listing and the viewed state, so tests substitute a fake core and need no Git.
- `ReviewUndo` is the `UndoManager` wrapper and the three entry kinds; Foundation plus `UndoManager`, testable on Linux except `NSAlert`-free parts.
- The session performs: `await actions.perform` off the main actor through `WorkspaceFiles.blocking(at:)`, then invalidates `SharedLoads`, refreshes the affected files through the existing request gate (so a refresh after an action is one coalesced read), and registers the undo entry.
- The table draws the hunk header buttons and context menu from `availability`, so an unavailable action is hidden when it has no reason and shown dimmed with a tooltip when it has one.

## Alternatives considered

- **Undo by re-running the inverse action** (unstage the same hunk). Rejected: after a refresh the hunk may have different bounds, and for discard there is no inverse without the old bytes. A state swap with a guard is exact or refuses.
- **One app-wide UndoManager.** Rejected by D4: ⌘Z in the review must not undo a rename in the explorer or typing in an editor.
- **Writing the discarded bytes to a recovery file.** Rejected: it leaves possibly private content on disk outside the repository; memory with a cap is enough for the in-session undo the issue asks for.
- **Asking before every discard.** Rejected: the review flow is many small decisions; a hunk is undoable, so it should not interrupt.

## Risks

- Undo depends on restore primitives: they are written in this change's own `WorkspaceFiles+GitRestore.swift` on top of #389's internals (point 3b). If an internal is not reachable from another file, the lead is asked before #389's file changes.
- Reloading a clean tab after a discard races with the store's own file watching; the order is guarded by checking the tab's saved text equals the pre-discard disk content.
- Over SSH each action is one or two round trips (the core's scripts); the table shows the busy state per file until the refresh lands.
