## Context

`ReviewSession` holds `viewed: ReviewViewedStore` (a copy of the whole file, `[root: Set<token>]`), loads it in `init` and again in `open()` (adopting its root's entry), mutates it and saves its root with `ReviewViewedFile.saveLater`. `saveLater` coalesces by file and root, last value wins, so two sessions of one worktree overwrite each other. The editor has nothing.

## Decisions

### 1. One shared object per worktree and process

`ReviewViewedMarks` (main actor, `ObservableObject`) holds the `ReviewViewedStore` of one root, whether its file could not be read (`loadFailed`, with the same "marks are kept in memory until the file reads again" rule `ReviewSession` has now), and the mutations: `mark`, `unmark`, `toggle`, `prune`, `reloadForOpen`, `save`. Each mutation publishes only when the store changed and saves. `ReviewViewedBoard.shared.marks(root:file:)` hands out the one object per file path and root, as `ReviewNoteInboxes` does; tests inject their own board and file.

`ReviewSession` keeps `viewed` as a read-only view of `marks.store` and routes its mutations through the object; it listens to the object and refreshes its decorations (and the "only files not viewed" list) when the store changed and it was not itself the cause (the listener gets the origin of the change). The `viewedLoadFailed`, `saveViewed()` and recover logic move into the object unchanged in behaviour. The board holds the objects weakly: the file is the record.

Opening a Review no longer reads the file over the marks: the object already holds them, including a mark another tab made that its write has not reached yet (a read now would drop it). Only after a failed load is the file read again, and then what it holds joins the marks.

### 2. The editor's key is Review's key

`WorkspaceFiles.reviewViewedKey(path:at:)` runs one batch at the worktree, the listing's own pieces: `hashScript([path])` (a symlink by its link text, a file by `git hash-object --no-filters`, `-` for a missing path), the work tree's and the index's `diff-index -M --raw -z` against HEAD for the whole repository (O(changed files), the cost of the listing's first batch), parsed by `ReviewReadParsing.raw`, and `headBlobSection([path])` for a path the raws do not name. The path's HEAD blob is the left oid of its raw record (the work tree's before the index's, zero oid → the empty blob), so a renamed file has the old path's blob as in the listing, and otherwise the `cat-file` answer, the empty blob when HEAD lacks it. It returns `ReviewViewedKey(root: normalized root, path:, headBlob:, contentHash:)` and whether Review lists the file, or nil when a part is unknown (a path with a newline, an unborn HEAD, a failed batch). The root and the relative path are `EditorWorktree.Resolved`'s, normalized as Review's location is (`ReviewWorktrees.normalized`). `document.version` is not used as the hash, but a change of it is what makes the editor ask again; so is a change of the worktree or the path. A stale answer is dropped by an epoch. The key is also read again when the repository changes (a commit, a stage or an unstage moves the HEAD blob and what is listed): the identity carries the document view's repository counter (`gitBasesVersion`, bumped by the Git directory watcher, `repositoryDidChange` and activation). A change of the repository alone does not disable the item while it asks again.

### 3. Availability

A pure rule, `EditorViewedAvailability.of(...)`:
- no worktree (outside Git), or the key is not known yet: not available, no reason;
- unsaved changes: not available, "Save first";
- Review lists the file in no scope: no item. The listing's own source decides: `status --porcelain=v2 -z --untracked-files=all -- <path>` (with `GIT_OPTIONAL_LOCKS=0`, in the same batch) has an entry for the path, so an ignored file has none and a new empty file has. A tracked entry that is only stat-dirty (a touched file) is not listed: its content must differ from its HEAD blob, or its index differ from HEAD (it appears in the index's raw records, as the new path or the old one of a rename), or its mode change. So a file staged and then undone in the work tree (index ≠ HEAD, work tree = HEAD) has the item, as in Review;
- viewed: the item can unmark; ⌥⌘V does not (Review's command only marks);
- otherwise: can mark.

### 4. The command and the item

⌥⌘V is `ReviewCommand.markViewedAndNextFile`. The editor adds a row to the one table behind its one registration on the review target (as #448 does for Add Note and #445 for the change walk): available only while the editor's text view has the keyboard and the file can be marked. In the editor the command only marks: there is no list to go to the next file in. The status bar item is a leading item after the counts: "Mark Viewed" with an empty circle, "Viewed" with a filled one, a button that toggles; unavailable with the reason in its help.

### 4b. Where the item stands

The leading items are, in order: status, progress, the changed-on-disk notice, notes, changes, viewed, and the Markdown hint of #452. The viewed item has priority 1, the counts', and its short form is the icon alone. The ⌥⌘V row is served only by the editor that has the keyboard (`keyboard.hasKeyboard`), which settles two panes.

### 5. Marking advances the baseline

After a mark made in the editor, the editor tells its store that the change has been seen (`clearUnseen`, #444's entry point, reached through `EditorHostActions.onDismissChange`). A mark made in Review for the file the editor shows does the same: the editor watches `isViewed` becoming true while a baseline is pending.

### 6. A mark goes when the content does

Unchanged: the key holds the content hash, so an edit or a reload gives another key and the file is not viewed any more. `ReviewViewedStore.prune` still decides what a Review read drops. The editor never prunes.

### 7. Unmarking does not bring the notice back

Decided with the lead: the baseline is dropped by marking and is not kept, so unmarking leaves the file as it is, without a notice.

## Risks and limits

- The mark is of the content the editor read when it asked: a file that changes between the question and the mark leaves a stale mark, which Review's next read prunes.
- A file renamed in Review's list but not in Git (a new untracked path and a deleted old one) is two entries, as there; only a staged rename has the old blob.
- A tracked file that is only stat-dirty and has a clean filter or an eol conversion: the editor offers the item (its content and index differ from HEAD only through the conversion) and the listing drops it. Rare, and harmless: the mark is of a key the listing computes the same way.
- The editor marks only files with uncommitted changes (work tree, index or untracked). A file committed on the branch is not listed by `status`, so it is marked from Review's Branch scope.
- Another process writing the marks file (two wooloo builds sharing Application Support) is not re-read while a holder is alive: the shared object is the truth of its process, as the notes inboxes are. Only a failed load reads the file again.
- Two machines: the root is the key's first part as it already is; the marks of an SSH worktree and a local one with the same path text are the same entry, as today.
- `hashScript` takes paths relative to the root it runs in; whether that is right for a Space that is a subfolder of its worktree is #458, not changed here.
