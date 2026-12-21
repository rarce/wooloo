## Context

`EditorLineChanges.changes(text:head:index:)` makes the gutter's bars: the text against the index (unstaged), and against HEAD for what is staged, drawn as outlines. It returns `GutterView.LineChange` (vendored: line, count, kind, isStaged), which has no old text, no old range and no base. The coordinator computes them off the main thread after typing pauses and writes them into the gutter; nothing else can read them. `reviewWorktreeEntries` (ContentCommands.swift) is how Review decides what a worktree's path is, and its spelling is the key of the notes inbox.

## Decisions

### 1. One traversal, two lists

`hunks(from:to:)` walks the line edits once. The walk now yields spans with both sides (`oldLine`, `oldCount` as well as the new ones); `hunks(from:to:)` maps them to `LineChange` exactly as before, and `EditorHunk` adds a base to them. `changes()` is not edited, so the gutter and the ruler cannot change.

`EditorHunk.hunks(text:head:index:)` is not `changes()` with more fields, on purpose. `changes()` draws one bar where a staged hunk and an unstaged one touch, shaped by the HEAD hunk. A person who reverts or peeks at that bar means the unstaged part, whose old text is the index: so the list holds every hunk of the index diff (base `.index`) and the hunks of the HEAD diff that no unstaged hunk touches (base `.head`, the staged-only ones), sorted by line. Each hunk's old range is therefore relative to the text of its own base, and a click maps to a hunk with `EditorHunk.hunk(touching:count:in:)`.

When the two touch only in part (a staged hunk of lines 10-20 and an unstaged one at line 20), the list keeps only the unstaged hunk: lines 10-19 are in the gutter's `changes` and not in `hunks`. A feature that needs every changed line, such as E1's tint of unseen changes and E2's ruler, reads `changes`; one that acts on a hunk (peek, revert) reads `hunks`. Both come from one `EditorLineChanges.analyse(text:head:index:)`, a single pair of diffs, and `changes(...)` and `EditorHunk.hunks(...)` are views of its result.

Lines are 0-based, as the gutter's. The review's notes count from 1; what makes a note converts.

Lines are split on "\n" only, as `hunks()` does, so a hunk's line numbers are those of that split; features that turn them into text ranges (E3's revert) use the same split. CRLF lines keep their "\r" on both sides, and a text without a final newline has no trailing empty line.

### 2. The coordinator publishes, and the view does not observe it

`EditorLineChangeCoordinator` becomes an `ObservableObject` with `@Published private(set) var changes` and `hunks`. It sets them only when the new value differs (the diff reruns after every pause in typing and mostly finds the same bars), and calls `onChange` after. `WorkspaceDocumentView` keeps it in `@State`, not `@StateObject`: the whole editor view must not re-render on each publication. A view that shows something from it observes it itself: `EditorStatusBar` holds it as an `@ObservedObject` (from `EditorChromeContext.lineChanges`), so a status item that reads `hunks` or `changes` redraws when they are published and only the bar re-renders. The ruler is not changed: the coordinator still pushes `changes` into it from `refreshOverview()`.

### 3. Geometry

`EditorHunkGeometry.span(line:count:lineCount:frame:)` is pure: given the number of lines and a function from a line to its `(y, height)`, it returns `(top, bottom)`, or nil when there is no such line. An added or modified hunk spans its first line's top to its last line's bottom (the last line clamped to the text); a deletion (`count == 0`) is an edge: the top of its line, or the bottom edge of the last line when it is at the end of the text, the same rule `GutterView` draws its wedge with. The AppKit wrapper reads `textLineForIndex(_:).yPos/.height` from the text view's layout manager and returns a rect across the text view's width (a deletion gets a 12 pt band around its edge so a popover has something to point at).

### 4. Gutter hit

`EditorGutterHit.index(atX:y:bars:lineSpan:)` takes the bars as `(line, count)` and returns the index of the one hit:

- x outside `0..<12` is a miss (the bar is 3 pt wide at x = 0; the strip is the click target, the line numbers are not);
- a bar with `count > 0` is hit when `top <= y < bottom` of its span;
- a deletion (`count == 0`) is hit within 6 pt of its edge (the wedge's size);
- when a bar and a wedge both match, the bar wins: the wedge sits on the boundary between lines and a click inside a changed line means the change;
- among wedges the nearest edge wins.

The gutter's y is the text view's y (it is a floating subview that scrolls with the document and draws with `yPos` directly). The click recognizer itself is E3's.

### 5. The worktree of a file

`EditorWorktree.resolve(path:in:)` (blocking; call it inside `WorkspaceFiles.blocking`, or use the async `worktree(ofFile:at:)`):

1. Run `git rev-parse --show-toplevel --show-prefix` in the file's directory (a location whose root is that directory, so it works for a nested worktree and over SSH). Not a repository: nil.
2. The known places are the Space's root and then the listed worktrees (`WorkspaceFiles.repository(at:).worktrees`, not bare, not prunable), in that order. A known place **matches** when, after canonicalising (`WorkspaceFileWatcher.canonicalPath` for a local Space, as-is for SSH), it holds the file's directory and is the toplevel or inside it. The deepest match wins, and the root is that entry's own spelling, normalised (`ReviewWorktrees.normalized`). That is what `reviewWorktreeEntries` yields for the same file, which is the key `openReview(root:)` and the notes inbox use.
   - The Space's root can be a **subfolder** of its repository (`<repo>/app`): Review offers it as the checkout, so a toplevel that contains it matches it, and the file's root is `<repo>/app`. A file of the repository outside that folder does not match it and gets the toplevel.
   - A worktree nested in the Space matches itself, not the Space's root, because the Space's root is not inside that worktree's toplevel.
   - Nothing matches: the list of worktrees is read once more with `git worktree list` (not the shared load, which may be stale: an agent can add a worktree in a terminal without anything posting `repositoryDidChange`), once per toplevel until the repository reloads; if it still does not match, the toplevel, normalised.
3. The path is the prefix plus the file's name: **from the toplevel**. Review reads with `:(top,literal)` pathspecs and plumbing commands whose paths start at the top, so that is the path it uses for a file whatever its `location.root` is; for an ordinary worktree it is also relative to the root.

Over SSH nothing is canonicalised (no `realpath` per entry): a Space whose root is a symbolic link there matches only if Git reports the link's own spelling; otherwise the toplevel is used. That is a known limit, not something `EditorWorktree` works around.

The matching is a pure function (`EditorWorktree.match(toplevel:directory:known:canonical:)`) tested without Git; the rest is tested on `WorkspaceGitSandbox` repositories, with the fake `ssh`, and against `reviewWorktreeEntries` and the review's own listing for the same file.

**Caches.** The listed worktrees are kept per Space (`WorkspaceFileLocation.identity`) and each directory's `(toplevel, prefix)` per Space, both dropped on `WorkspaceFiles.repositoryDidChange` (for that Space, or all when the notification has no object), which `forgetRecentResults` posts on every explicit refresh and after every Git operation. Failures are not cached, so a `git init` is seen at once.

## Risks

- A deletion's rect and the hit reach follow `GutterView`'s drawing today; if the vendor changes its wedge, the constants here must follow (the tests pin them).
- `EditorWorktree` runs one `git` per new directory; the cache bounds it to one per directory until the repository reloads.
