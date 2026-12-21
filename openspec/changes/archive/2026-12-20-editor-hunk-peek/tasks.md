## 1. The peek's data (pure)

- [x] 1.1 `EditorHunkPeek.oldLines(of:base:)`, `visible(_:)`, `isWhitespaceOnly(old:new:)` and `revertEdit(text:base:hunk:)` (Foundation only). _Tests: the revert's range and text, checked by applying it, for CRLF, no final newline, a lone CR, U+2028, the first hunk, the last, a deletion (also at the end) and an addition (also the last lines); whitespace-only detection; the visible markers._
- [x] 1.2 `EditorLineChangeCoordinator`: `bases` readable, a `generation` incremented on text and bases changes, each published result recording its generation, and `currentHunks(_:)` (current published hunks at once, else `analyse` on the coordinator's queue, dropped if the generation changed); the hunk for a click, a marker and the cursor (`EditorHunkPeek.hunk(atCursor:in:)`, pure). _Tests: the cursor in a hunk, between two, after the last, none._

## 2. The popover

- [x] 2.1 `EditorHunkPeekView` (SwiftUI) and `EditorHunkPeekCoordinator` (the popover, closing on edits, focus and Esc).
- [x] 2.2 The gutter recognizer with the note-mark seam (`isNoteMark`) and `EditorGutterHit`; `isNoteMark` defaults to `EditorNoteMarkView.isMark(at:in:)` of #449, so the gutter's recogniser never begins over a mark. _Tests: the mark is asked first and the changes are not read; the default is the mark view's own hit test (on the mark, beside it, left of it, hidden); the strip's geometry is `EditorGutterHit`'s (#443)._
- [x] 2.3 The ruler's `onPeek` for a click and for the accessibility press.
- [x] 2.4 `EditorCommand.showChange` ("Show Change", no key, available only with changes) in the palette and in `WorkspaceDocumentView.run`; `EditorCommand.shortcut` becomes optional.

## 3. The actions

- [x] 3.1 Revert through `EditorRevealCoordinator.replace`, the "Unsaved: ⌘S writes the file" document status (priorities as in the spec), Open in Review through `actions.onReviewChange(line, scope)` (new parameter, defaulted, callers updated), Add Note… through `beginNote(selection:)`, disabled with its reason when it does not apply. _Tests (Mac): one ⌘Z undoes a revert; the palette lists Show Change once and runs it._

## 4. Project

- [x] 4.1 New files in `project.pbxproj` (ids with the `C9` prefix).

## 5. Archive

- [x] 5.1 Archive this change; merge `editor-hunk-peek` and the modified `editor-change-walk` requirement into `openspec/specs`.
