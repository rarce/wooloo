## 1. The rules (pure)

- [ ] 1.1 `EditorReviewEntry` (Foundation only): `file(hunks:)`, `change(atCursor:hunks:)`, `availability(...)` with reasons, the hint's text and visibility (`hint(isMarkdown:mode:count:)`). _Tests: scope and line for staged-only, mixed and no hunks; the cursor's hunk, the next, the first; every availability row; the hint's texts and rows._

## 2. Host action and Review

- [ ] 2.1 `onReviewChange` takes `EditorWorktree.Resolved`, a line and a scope; `ContentView` gives it for a file local or not; `ContentCommands.openReview(from:line:scope:)`. _Tests (Mac): local and SSH locations (fake ssh) open the review at the helper's root and path; Review of the Changes tab is reused, one tab._
- [ ] 2.2 The peek's Open in Review and the ruler's ⌥-click pass the resolved worktree.

## 3. The entries

- [ ] 3.1 "…" menu items, `EditorCommand.reviewFile` and `reviewChange` in the palette with `editorActions`, the context menu items through `EditorNotesMenuCoordinator`. _Tests (Mac): the palette lists both once, with no key, available as the rules say._

## 4. The Markdown hint

- [ ] 4.1 `markdownPreviewChanges` in `EditorChromeContext`, the status item and Split; the preview's hunks computed off the main thread and refreshed with the repository.
- [ ] 4.2 Move the repository/activation subscription of `sourceEditor` up to the document's view.

## 5. Project

- [ ] 5.1 New files in `project.pbxproj` (ids with the `C9` prefix).

## 6. Archive

- [ ] 6.1 Archive this change; merge `editor-review-entry` into `openspec/specs`.
