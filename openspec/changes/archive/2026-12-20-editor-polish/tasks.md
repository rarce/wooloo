## 1. The rules (pure)

- [x] 1.1 `EditorIndentDetection`, `EditorLineComment`, `EditorBracketHighlight` (Foundation only). _Tests: indentation (tabs, 2, 4, mixed, none, CRLF text); comments (one line, many selections, mixed state, a shared line, CRLF, range comments, empty lines, indentation kept); the bracket limit (8 and 9)._

## 2. The editor

- [x] 2.1 Commands: five `EditorCommand`s, the View and Edit menu items, `editorCommandApplies`, `run`; the vendor's ⌘/ case removed. _Tests (Mac): each listed once with its keys, available only for a source editor, no collision._
- [x] 2.2 Brackets, per-file indentation, Return in CRLF (verified), the find count announcement. _Tests (Mac): `EditorCrlfTests`, the bracket value for the selection count, the indentation of a loaded file._
- [x] 2.3 Find in a diff: the transient notice with "Open in Review", through one path in `ContentCommands`. _Tests: Find is available in a diff tab and shows the notice rather than the editor; the notice's lifetime (a pure `EditorFindNotice`: shown at a time, expired after five seconds)._

## 3. The details

- [x] 3.1 F11 blame label and size; F12 menu without symbols; F14 tab icons; F15 weights; F16 labels and icon; F17 Copy Path and the notebook message; F18 corner and Compare.

## 4. Project

- [x] 4.1 New files in `project.pbxproj`.

## 5. Integration

- [x] 5.1 At integration with #444 and the other chrome changes, the status bar's leading block is the union, in this order: status, progress, overwrite, notice, notes, changes, viewed, hint. The "…" menu is the union without the symbols.

## 6. Archive

- [x] 6.1 Archive this change; merge `editor-polish` into `openspec/specs` and the modification into `editor-chrome`.

## 7. Review round

- [x] 7.1 Range comments on a blank line, one whitespace set, the text commands decided by the editor, the indentation cap, the corner without overriding scrollers, Esc in the Find notice, a per-document indentation choice. _Tests: the pure rules; Mac: the three commands are `editorDecides`._
