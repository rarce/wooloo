## 1. Host actions

- [ ] 1.1 `EditorHostActions` (new file) with a defaulted field per closure `ContentView` passes today. `WorkspaceDocumentView` takes `actions: EditorHostActions` and reads its members where it read the loose properties. _Tests: the existing editor and document tests, updated to the new initializer._
- [ ] 1.2 `ContentView.editorView(at:focused:)` builds one `EditorHostActions`. _Tests: none new; compiled in CI._

## 2. Chrome

- [ ] 2.1 `EditorChromeContext`, built by `WorkspaceDocumentView`.
- [ ] 2.2 `EditorStatusBar` (new file): the leading status text and progress, and the three `ViewThatFits` renderings of the item list. Items, each in its extension: cursor position, file facts, syntax picker, indentation and wrapping, compact options menu. The Go to Line popover is attached at the call site.
- [ ] 2.3 `EditorDocumentMenu` (new file): the items location, path actions, commit, inline blame, symbols.
- [ ] 2.4 The old members leave `WorkspaceDocumentView.swift`. _Check: same labels, identifiers, help texts, shortcuts and order._

## 3. Project

- [ ] 3.1 The new files in `project.pbxproj` (ids with the `C9` prefix).

## 4. Checks on a Mac (collected in #455)

- [ ] 4.1 The `editor-*` and `main-window-editor` snapshots do not change; the status bar compacts at the same widths.

## 5. Archive

- [ ] 5.1 Archive this change and merge the delta into `openspec/specs/editor-chrome/spec.md`.
