## 1. The rules (pure)

- [ ] 1.1 `EditorIndentDetection`, `EditorLineComment`, `EditorBracketHighlight` (Foundation only). _Tests: indentation (tabs, 2, 4, mixed, none, CRLF text); comments (one line, many selections, mixed state, a shared line, CRLF, range comments, empty lines, indentation kept); the bracket limit (8 and 9)._

## 2. The editor

- [ ] 2.1 Commands: five `EditorCommand`s, the View and Edit menu items, `editorCommandApplies`, `run`; the vendor's ⌘/ case removed. _Tests (Mac): each listed once with its keys, available only for a source editor, no collision._
- [ ] 2.2 Brackets, per-file indentation, Return in CRLF (verified), the find count announcement. _Tests (Mac): `EditorCrlfTests`, the bracket value for the selection count, the indentation of a loaded file._
- [ ] 2.3 Find in a diff: the reason and "Open in Review". _Test: availability of Find in a diff tab._

## 3. The details

- [ ] 3.1 F11 blame label and size; F12 menu without symbols; F14 tab icons; F15 weights; F16 labels and icon; F17 Copy Path and the notebook message; F18 corner and Compare.

## 4. Project

- [ ] 4.1 New files in `project.pbxproj`.

## 5. Archive

- [ ] 5.1 Archive this change; merge `editor-polish` into `openspec/specs` and the modification into `editor-chrome`.
