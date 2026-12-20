## Context

`ReviewSession` holds `viewed: ReviewViewedStore` (a copy of the whole file, `[root: Set<token>]`), loads it in `init` and again in `open()` (adopting its root's entry), mutates it and saves its root with `ReviewViewedFile.saveLater`. `saveLater` coalesces by file and root, last value wins, so two sessions of one worktree overwrite each other. The editor has nothing.

## Decisions

### 1. One shared object per worktree and process

`ReviewViewedMarks` (main actor, `ObservableObject`) holds the `ReviewViewedStore` of one root, whether its file could not be read (`loadFailed`, with the same "marks are kept in memory until the file reads again" rule `ReviewSession` has now), and the mutations: `mark`, `unmark`, `toggle`, `prune`, `reloadForOpen`, `save`. Each mutation publishes only when the store changed and saves. `ReviewViewedBoard.shared.marks(root:file:)` hands out the one object per file path and root, as `ReviewNoteInboxes` does; tests inject their own board and file.

`ReviewSession` keeps `viewed` as a read-only view of `marks.store` and routes its mutations through the object; it observes `marks.$store` and refreshes its decorations (and the "only files not viewed" list) when the store changed and it was not itself the cause. The `viewedLoadFailed`, `saveViewed()` and recover/adopt logic move into the object unchanged in behaviour.

### 2. The editor's key is Review's key

`WorkspaceFiles.viewedKey(path:inWorktree:)` runs one batch at the worktree: `hashScript([path])` (a symlink by its link text, a file by `git hash-object --no-filters`, `-` for a missing path) and `headBlobSection([path])` with the empty blob for a path HEAD lacks, exactly as the listing does, and returns `ReviewViewedKey(root: normalized root, path:, headBlob:, contentHash:)`, or nil when a part is unknown (a path with a newline, an unborn HEAD, a failed batch). The root and the relative path are `EditorWorktree.Resolved`'s, normalized as Review's location is (`ReviewWorktrees.normalized`). `document.version` is not used as the hash, but a change of it is what makes the editor ask again; so is a change of the worktree or the path. A stale answer is dropped by an epoch.

### 3. Availability

A pure rule, `EditorViewedAvailability.of(...)`:
- no worktree (outside Git), or the key is not known yet: not available, no reason;
- unsaved changes: not available, "Save first";
- the file equals HEAD (`contentHash == headBlob`): not available, "No changes to mark", since viewed marks are about changed files;
- viewed: the item can unmark; ⌥⌘V does not (Review's command only marks);
- otherwise: can mark.

### 4. The command and the item

⌥⌘V is `ReviewCommand.markViewedAndNextFile`. The editor adds a row to the one table behind its one registration on the review target (as #448 does for Add Note and #445 for the change walk): available only while the editor's text view has the keyboard and the file can be marked. In the editor the command only marks: there is no list to go to the next file in. The status bar item is a leading item after the counts: "Mark Viewed" with an empty circle, "Viewed" with a filled one, a button that toggles; unavailable with the reason in its help.

### 5. Marking advances the baseline

After a mark made in the editor, the editor tells its store that the change has been seen (`clearUnseen`, #444's entry point, reached through `EditorHostActions.onDismissChange`). A mark made in Review for the file the editor shows does the same: the editor watches `isViewed` becoming true while a baseline is pending.

### 6. A mark goes when the content does

Unchanged: the key holds the content hash, so an edit or a reload gives another key and the file is not viewed any more. `ReviewViewedStore.prune` still decides what a Review read drops. The editor never prunes.

### 7. Unmarking does not bring the notice back

Decided with the lead: the baseline is dropped by marking and is not kept, so unmarking leaves the file as it is, without a notice.

## Risks and limits

- The mark is of the content the editor read when it asked: a file that changes between the question and the mark leaves a stale mark, which Review's next read prunes.
- Two machines: the root is the key's first part as it already is; the marks of an SSH worktree and a local one with the same path text are the same entry, as today.
- `hashScript` takes paths relative to the root it runs in; whether that is right for a Space that is a subfolder of its worktree is #458, not changed here.
