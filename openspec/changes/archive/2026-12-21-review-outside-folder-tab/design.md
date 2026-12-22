## Context

Review keys a file by `(root, path)`: the root is the Review's `location.root` (the Space's folder for a Space in a folder of its repository), the path is what Git lists, from the repository's top level (`app/x.swift`, `lib/y.swift`). The viewed marks (`ReviewViewedBoard.marks(root:file:)`), the notes inbox (`ReviewNoteInboxes`, by root) and the Review tab (`reviewLocation(root:)`, id by location) are all keyed by that root.

The editor finds the same pair with `EditorWorktree.resolve(path:in:)`: the top level of the file's folder, and the deepest *known place* (the tab's own location root, then the listed worktrees) that holds the file, as the tab's location spells it. For a file inside the Space's folder the tab is at the Space's location, so the root is the Space's (`app`) and it agrees with Review (tested, #458). For `lib/y.swift` opened from Review the tab is at the top level (`opening`), the only known places are `<repo>` and the other worktrees, and the root is `<repo>`.

Not every file of the repository is the Space's: Review's picker can also offer `<repo>` itself as a worktree (its entries include a listed worktree that holds a pane's cwd), and a Review of `<repo>` lists `lib/y.swift` under `(<repo>, lib/y.swift)`. So "the Space owns the repository's other files" is not true of every tab; which Review a tab belongs to is a fact about how it was opened.

## Decisions

### 1. The tab carries the Review's root

`WorkspaceDocument.reviewRoot: String?`: the root of the Review that listed the file, only for a tab whose location is not that root, which is the file outside the Review's folder (`ReviewRepositoryPaths.reviewRoot(for:in:)`, the one function `ReviewRepositoryPaths` gets, is nil inside the folder and at the top level). It is `private(set)`: it is given when the tab is created (`WorkspaceDocumentStore.open(…, reviewRoot:)` and the session's snapshot) and never changes afterwards, which the id depends on (#492's binding by id and the jump history hold ids across edits). It has a default, so the memberwise initializer and every other call site stay as they are.

`openReviewFile(_:in: worktree)` is the one place that sets it: `opening` already says whether the file is inside the folder, and `reviewRoot(for:in:)` says which root, as `reviewLocation(root:)` spells it (`ReviewWorktrees.normalized(worktree.root)`). Everything that opens a file from a Review goes through `openReviewFile`: the rows and the notes of the Review tab, Open File at line, and ⌥⌘V's next file (`openNextReviewFile`), so ⌥⌘V follows the same rule with no code of its own.

### 2. It is part of the tab's identity

`id` gets a last component, `|review:<root>`, only when `reviewRoot` is set, so every other id is what it was. The same file opened from two Reviews (the Space's and `<repo>`'s) is two tabs, each with its Review's marks and inbox, instead of one tab that one of them silently took over. A tab with no root is titled after its own location's root ("Review of repo"), so the pair says which Review each is. This also means a tab never changes its root while open, so the lookups the view makes when the file or location changes (`.task(id: location.identity|path|…)`) never have to run again for it. Two tabs of one file are not new (a terminal link opens one at the file's folder) and the store already tracks each tab's disk state on its own; the tab title tells them apart (`tabTitle(among:)`: "y.swift — Review of app").

The tab's *location* stays the top level, so its text, its Git gutter, its save and its disk checks are what they are: `reviewRoot` is read only by `EditorWorktree`.

### 3. How `EditorWorktree` uses it

`resolve(path:in:reviewRoot:)` and `worktree(ofFile:at:reviewRoot:)` (default nil). Before looking among the known places, when `reviewRoot` is given:

1. `found = location(of: directory)`, as now (the file's top level and its prefix);
2. `review = location(of: reviewRoot)`, the same `git rev-parse --show-toplevel --show-prefix` for the root's own folder, from the same cache;
3. if `ownedRoot(reviewRoot:, reviewToplevel:, fileToplevel:, canonical:)` (pure) says `canonical(review.toplevel) == canonical(found.toplevel)`, the answer is `Resolved(root: normalized(reviewRoot), path: found.prefix + name)`: `reviewRoot` in the spelling Review has for it, the path from the top level;
4. otherwise the lookup goes on exactly as it does today.

Ownership comes from what Git answered, not from comparing text: that `git rev-parse` ran in `reviewRoot` and answered a top level already proves the root is inside it, so the rule has no textual containment check (which would fail for a root spelled through a symbolic link, `~/code` → `/data/code`, since `--show-toplevel` is the physical path and `canonical` is the identity over SSH). What it compares is the two tops, as `match` compares them, with `canonical`.

Step 4 is why a stored root can never point a tab at a root that does not hold the file: these cases fall back because their top levels differ: a file in a nested repository or a submodule (its top level is the nested one), a Space whose root is itself a nested repository (the root's top level is the nested one, the file's the outer one), another linked worktree of the same repository, and a root whose folder is gone (no answer). A `reviewRoot` forged in a session file cannot send a note to an inbox of an unrelated place for the same reason: Git has to say that the root is in the file's own repository. `match` and `root(forToplevel:…)` are not touched, so the files inside a folder and the other worktrees resolve as before (their tests are unchanged and pass as they are).

The path is `found.prefix + name` as always: from the top level, which is what the root's Review lists. `ReviewRepositoryPaths` needs no change for it.

### 4. Everything else follows

`EditorViewedModel`, `EditorNoteModel` and the view take `resolved.root` and `resolved.path` as they are: the viewed key is computed at the root with a `:(top,literal)` pathspec and a `repositoryTop` script (#458), so `(app, lib/y.swift)` is a key it already computes; the note's path is `lib/y.swift` in the inbox of `app`; `openReview(from:)` shows the tab `reviewLocation(root: app)`, the one the Space's Review has; `reviewIsShown` and `reviewSession(root:)` build the same location. No code of theirs changes.

### 5. Session and relaunch

`WorkspaceDocumentSnapshot.reviewRoot: String?` (optional, so a session saved before this change decodes with nil and one saved after it is read by an older wooloo, which ignores the key). On restore the root is kept only when it can be what `openReviewFile` made: the tab is a `.file` that is not untitled, the root is an absolute path with no NUL byte and no `.` or `..` component, it is already normalized (`ReviewWorktrees.normalized(root) == root`, so no trailing slash), and it is not the tab's own `location.root` (then the tab would be inside the Review's folder and has no use for one). Anything else is dropped and the tab is a plain file tab. A restored tab with a root resolves as it did before the relaunch, subject to step 4 above: if the repository is gone or the root is no longer in the file's, the tab falls back to today's answer. `location(of:)` is cached until the repository reloads or the Space is forgotten, so a root whose folder is deleted during a session keeps resolving until then (a relaunch at the latest), as a deleted folder of any tab does today.

When Git does not answer for the root (`location(of: reviewRoot)` is nil: a dropped SSH connection, a timeout, a cancelled read, a folder that is no longer a repository), `resolve` answers nil, unknown, as it does when Git fails for the file itself, and does **not** fall back to the top level, which would leave the tab on `<repo>` with no sign of it. It falls back only when Git answered with another top level, or when the Space is local and the root's folder is gone (a definite no). What nil does: the notes' placement is "outside Git" (the command is Copy as Note…, and it asks again each time it is used, so it recovers), and the viewed item and the Review entries are absent or disabled with "Not in a Git repository". The view looks the worktree up again when the tab's file or location changes (`.task(id:)`) or the tab is shown again, not on a timer: a failure that goes away is seen at the next of those, as for a failure of the file's own lookup.

One case is treated as unknown although Git answered definitively: a folder that is no longer a repository (Git exit 128), for example a checkout that moved after a relaunch. It is rare, and telling it apart from a failed read is left as a follow-up.

A tab restored from a session saved before this change has no root and resolves at the top level, as it did: it keeps working as an editor and does not share. Closing it and opening the file from Review again makes the shared one.

### 6. Other ways to the same file

- The explorer, Go to File, project search and Quick Open only know the Space's folder, so they cannot name a file outside it: no second tab for the same file can come from them, and a file inside the folder opens at the Space's location with no root, from Review and from them alike (it is the same id).
- A terminal link to `<repo>/lib/y.swift` (`openTerminalFile`) opens at the file's own folder (`<repo>/lib`, `y.swift`) because it is outside the Space's root. That tab has no `reviewRoot` and resolves to `<repo>` as today. It is a different tab from the one Review opened, and its marks and notes are `<repo>`'s: the limit of this change. It is not hidden: `docs/diff-review.md` says it. Giving it the root of the Space's Review would be one more call of `reviewRoot` in `openTerminalFile` once someone decides which Review a terminal's file belongs to (the Space's, probably, the way `Open Review Changes` takes the focused pane's worktree).
- Review's own tabs are not files: `reviewRoot` is nil for them.

### 7. The tab's id elsewhere

`openReviewFile` recomputes the id to find the tab it opened (to reveal a line and to go to the first change): it builds the document with the same `reviewRoot`. Nothing else rebuilds an id from a path and a location for a file tab (Save As builds one for a new file, which has no root).

### 8. Saving one of two tabs of the same file

The two tabs of one file at one location (the Space's Review's, with its root, and the rootless one) read and write the same file, so a save in one is a change on disk for the other: today (a terminal link opening a second tab) the other tab then shows "Changed on disk" and rings for the person's own save, or offers Keep Mine when it is dirty. With a Review opening such tabs this becomes common, so `WorkspaceDocumentStore.save`, on a successful write, brings the **clean** tabs with the same `location.identity` and `path` (`kind == .file`, not untitled, not loading or saving, not dirty) to what was saved: `version`, `text` and `savedText` (a clean tab has `text == savedText`, so it is the three together), `diskState = .current`, `unseen = nil`, `error = nil`, and a new `diskReload` so a shown editor takes the text. There is no notice: the person made that write. A **dirty** sibling keeps today's behaviour: the file changed under its edits, it is marked changed and offers Keep Mine.

If the rootless tab is dirty and the same file is then opened from the Space's Review, there are two buffers: the new tab is clean and reads the file from disk, so it shows the text on disk and not the dirty one's edits. A note added in the new tab quotes the new tab's saved text and its line projection (`EditorNoteProjection`) is computed from the new tab's text, as for any tab.

Twins are the tabs with the same `location.identity` and path. A tab for the same file opened at another location (a terminal link opens one at the file's own folder, §6) is not one: it still shows "Changed on disk" for the person's own save, as it does today. The helper clears `asksToOverwrite` and `overwriteVersion` as the tab being saved does. A twin whose reload is in flight (a disk check, Reload, Keep Mine, a reload after a discard; `isLoading` is only true for the first read, so the check is `loadsInFlight`) is left alone: the reload lands on its own and finds the file as it is. A disk check already running when the save completes goes by the version the twin had when it started (`compareWithDisk` skips a tab whose `version` is no longer that one). The twin's cursors are clamped to the new text, as a load does.

The change is in `save`'s success branch and one helper next to it; nothing else of the store's disk logic changes.

## Alternatives not taken

- **Derive it from the Space, with no field** ("the Space's checkout owns the files of its repository outside its folder"). It cannot tell the Space's Review from a Review of `<repo>` (the picker can offer both), so a tab opened from `<repo>`'s Review would be taken over by the Space's; it also needs the Space's location inside `EditorWorktree` and breaks the "other worktrees" rule for the main worktree of a Space in a folder. The tab knowing where it came from is the smaller rule.
- **A mutable root on the open tab** (the last Review that opened it wins). The view's lookups would have to run again when it changes, in `WorkspaceDocumentView`, and the second Review would take the tab's marks from the first.
- **Option (b), a read-only peek.** The issue chose (a); (b) would still leave the file not editable from the Review that lists it.
