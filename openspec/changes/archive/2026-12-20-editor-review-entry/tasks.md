## 1. The rules (pure)

- [x] 1.1 `EditorReviewEntry` (Foundation only): `file(hunks:)`, `change(atCursor:hunks:)`, `availability(...)` with reasons, the hint's text and visibility (`hint(isMarkdown:mode:count:)`). _Tests: scope and line for staged-only, mixed and no hunks; the cursor's hunk, the next, the first; every availability row; the hint's texts and rows._

## 2. Host action and Review

- [x] 2.1 `onReviewChange` takes `EditorWorktree.Resolved`, a line and a scope; `ContentView` gives it for a file local or not; `ContentCommands.openReview(from:line:scope:)`. _Tests (Mac): the Changes tab's review is reused, one tab, also for a staged change; the helper's SSH resolution is `EditorWorktreeTests`' (#443), the entries no longer ask `isLocal`._
- [x] 2.2 The peek's Open in Review and the ruler's ⌥-click pass the resolved worktree (`reviewHere`).

## 3. The entries

- [x] 3.1 "…" menu items, `EditorCommand.reviewFile` and `reviewChange` in the palette with `editorActions`, the context menu items through `EditorNotesMenuCoordinator`. _Tests (Mac): the palette lists both once, with no key, available as the rules say._

## 4. The Markdown hint

- [x] 4.1 `markdownPreviewChanges` in `EditorChromeContext`, the status item and Split; the preview's hunks computed off the main thread and refreshed with the repository.
- [x] 4.2 Move the repository/activation subscription of `sourceEditor` up to the document's view.

## 5. Project

- [x] 5.1 New files in `project.pbxproj` (ids with the `C9` prefix).

## 5b. Chrome spec

- [x] 5b.1 The `editor-chrome` delta is written on #444's block; whoever of #444 and #452 is archived later merges the two blocks (the leading list: status, progress, notice, notes, changes, viewed of #450, hint: the hint goes after "viewed" when #450 is already there, last otherwise).

## 6. Archive

- [x] 6.1 Archive this change; merge `editor-review-entry` into `openspec/specs`.
