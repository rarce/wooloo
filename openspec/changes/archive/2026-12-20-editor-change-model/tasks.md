## 1. Hunks with their base (pure)

- [x] 1.1 `EditorHunk` (Foundation only) and `EditorLineChanges.spans(from:to:base:)`, the traversal `hunks(from:to:)` now maps from; `hunks(from:to:)` and `changes(...)` return exactly what they did. _Tests: the existing `EditorLineChanges` tests unchanged._
- [x] 1.2 `EditorHunk.hunks(text:head:index:)` and `EditorHunk.hunk(touching:count:in:)`. _Tests: additions, removals, modifications, staged against unstaged (and a staged hunk that an unstaged one touches), no index, CRLF, no final newline._

## 2. Geometry and the gutter click (pure plus AppKit)

- [x] 2.1 `EditorHunkGeometry.span(line:count:lineCount:frame:)` and its text-view wrapper `rect(of:in:)`. _Tests: a line, several lines, a deletion, at the end of the text, a line beyond the text, no lines._
- [x] 2.2 `EditorGutterHit.index(atX:y:bars:lineSpan:)`. _Tests: the strip's edges, the bar's top and bottom, a deletion's wedge reach, a bar against a wedge, two wedges, outside the strip._

## 3. The coordinator

- [x] 3.1 `EditorLineChangeCoordinator` is an `ObservableObject` publishing `changes` and `hunks` only when they differ, with `onChange`. `WorkspaceDocumentView` keeps it in `@State`; `EditorStatusBar` observes it (`@ObservedObject`) so its items redraw on a publication. _Tests: a coordinator test with a text view is Mac-only; the comparison is a pure function (`EditorLineChangeCoordinator.differs`), tested._

## 4. The worktree of a file

- [x] 4.1 `EditorWorktree.match(toplevel:directory:known:canonical:)` (pure) and `EditorWorktree.resolve(path:in:)` with its caches. _Tests (`WorkspaceGitSandbox`): `/tmp` against `/private/tmp`, a symlinked checkout, a nested worktree, a file outside any repository, the fake `ssh`, a Space that is a subfolder of its repository (also against the path the review lists), a worktree added behind its back, and in every case the same root `reviewWorktreeEntries` returns for the worktree; the cache is dropped by `forgetRecentResults`._

## 5. Project

- [x] 5.1 The new files and tests in `project.pbxproj` (ids with the `C9` prefix).

## 6. Archive

- [x] 6.1 Archive this change and merge the delta into `openspec/specs/editor-git-changes/spec.md`.
