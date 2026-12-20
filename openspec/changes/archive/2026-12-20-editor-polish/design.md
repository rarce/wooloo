## Context

The list is the critique's closed one (`.impeccable/critique/2026-12-20T11-40-08Z__wooloo-workspacedocumentview-swift.md`, findings F10 to F18) plus five text behaviours. Most are one-line changes; the design below records only where there is a choice. Spanish strings of the issue are written in English, as every string of the app is.

## Decisions

### 1. F11 Blame

`EditorGitBlame` writes "Not committed" and takes its font size from a value the view sets (`typography.small`): the coordinator has no environment, so the view passes `blameFontSize` and `refresh()` already runs when the typography changes (`.onChange(of: typography.codeFont)`).

### 2. F12 The "…" menu

`symbolItems` is deleted. `navigateToSymbol` stays: the Outline and Go to Symbol use it.

### 3. F13 Commands

Five `EditorCommand` cases: `toggleOutline`, `toggleBlame`, `toggleLineComment`, `indentLines`, `outdentLines` (raw values `editor_*`), listed in the palette with their group ("Editor") and, for the last three, the shortcuts the editor already had: ⌘/, ⌘] and ⌘[ (CodeEditSourceEditor's key monitor handles them while the text view has the keyboard). `needsSource` is true for all five. The two toggles have no shortcut; they go in the View menu beside Wrap Lines, the other three in Edit after Find.
- **⌘/ is ours.** The vendored `handleCommandSlash` toggles `cursorPositions.first` only and its cache is a `~Copyable` threaded through shift factors that make a multi-position version risky to patch. `EditorLineComment` (Foundation only) computes the replacements instead: for every selected line (each line once), the comment string of the syntax's language (`lineCommentString`, or the range comments' start and end), one decision for all lines (all commented: remove; else comment), the mark inserted after the line's leading whitespace and removed with one space after it if there is one. The selections are read from `textView.selectionManager.textSelections` (the vendor's `cursorPositions` binding lags the text view by a step); the replacements go to the text view in one undo group, from the end of the text to its start so offsets stay valid, and touch only content, never a line ending. The one line removed from the vendor, `case (commandKey, "/")` in `handleCommand`, hands the key to the menu item, which runs the same code as the palette.
- ⌘[ and ⌘] stay with the vendor's `handleIndent`, which already loops over every cursor; the commands call it (`controller.handleIndent`), so they are the same code with a menu entry. `⌘[`/`⌘]` are not Herdr's (⇧⌘[ and ⇧⌘] are the tabs).
- Toggle Line Comment, Indent and Outdent are `editorDecides` commands: `editorCommandApplies` answers true only with `keyboard.hasKeyboard` and a source editor (Comment also needs a language with comments), so a menu item that does not apply lets its key through to the terminal or field that has it. Where the language has no comments Toggle Line Comment is disabled in the Edit menu and not listed in the palette; the "…" menu, which F12 emptied of an item, gets no entry for it.

### 4. Brackets

`EditorBracketHighlight.value(selectionCount:accent:)` returns `.bordered(color:)` up to 8 selections and nil above (`selectionLimit = 8`); the view passes it as `bracketPairHighlight:`. The colour is the theme's accent at `EditorBracketHighlight.accentOpacity` (0.55), so the outline follows the theme; the vendor's default is a fixed colour that ignores it. A Mac test checks the value for the selection count and that the colour is the accent at that opacity.

### 5. Indentation

`EditorIndentDetection.detect(_ text: String) -> EditorIndentStyle?` reads the first 200 lines or 64 Ki UTF-16 units (by `\n`, `\r\n` and `\r`). A blank line is skipped; a line that starts with `*` after its indentation (a comment's aligned continuation) is ignored; a line that begins with a tab counts for tabs; a line of spaces counts for spaces, and its step is the distance from the previous non-blank line's indentation (0 for an unindented line). Only steps of 2 to 8 are kept, and the width is the most frequent step (ties: the smaller). Tabs or spaces is the majority of the indented lines. Fewer than 2 indented lines, or no valid step: nil. The view keeps `detectedIndent` in `@State`, set where a document finishes loading and on `diskReload`, never while typing, and `indentOption`/`tabWidth` use `detectedIndent ?? setting`. It walks the string's own UTF-16 view by index, without copying, and stops at either cap, so a file of one huge line is not scanned. The status bar shows the effective value. Choosing in the indentation menu is a per-document `chosenIndent`, which wins over the detection and the setting, changes no setting, and stops later reloads from detecting. "Use as Default for Other Files" in the same menu is how the setting (the fallback of documents with neither) is changed. Nothing converts text.

### 6. CRLF

`TextView.insertNewline` inserts `layoutManager.detectedLineEnding.rawValue`, and the formatting filters receive the same ending (`TextViewController+TextFormation.swift:99`), so Return in a CRLF file inserts CRLF. A file with mixed endings gets the majority. This is verified by reading and by a Mac test (`EditorCrlfTests`: a CRLF text view, `insertNewline`, no bare LF), not changed. Our comment code does not touch line endings.

### 7. F10 Find in diffs

Find stays enabled in a diff tab (a permanent line would be chrome on every diff). One path: in `ContentCommands`, the `.editor(.find…)` commands (menu, palette and the ⌘F key, which is the menu's) check the active document, and for a `.change` or `.commit` tab call `documents.showFindNotice(id)` instead of the editor: it sets `document.findNoticeAt = Date()` (not persisted: `WorkspaceDocumentSnapshot` copies named fields) and posts "Find works in Review" with `EditorAnnouncement.post`. `WoolooCommandAvailability` lets the Find commands apply when the active document is such a tab (`hasDiffDocument`), so the menu item does not fall through. The tab's view shows a `DocumentBanner` while `findNoticeAt` is set, with "Open in Review" (`actions.onOpenInReview`, which exists for change tabs; a commit tab has none, and reads "A commit's diff cannot be searched here"); a `.task(id: document.findNoticeAt)` clears it after five seconds, a local key monitor on Esc, installed for as long as the notice is shown (the diff table has the keyboard, so no SwiftUI view of the notice would see the key; it goes on to whoever wanted it), and losing the keyboard (`isFocused` false) clears it too. The notice's lifetime is the pure `EditorFindNotice.isVisible(shownAt:now:)` (5 s), tested without a Mac.

### 8. Find count

`DocumentFindModel.count` changes after the person typed or moved are posted with `EditorAnnouncement.post` ("1 of 12 matches", "No matches"), debounced by the count/current pair so a re-search without a change is silent.

### 9. F14 to F16

Plain edits: `ContentView` tab icon `.foregroundStyle(selected ? theme.accent : .secondary)`; `QuickOpenView` `.semibold`; `Text("Go to Line").font(.system(size: typography.heading, weight: .semibold))`; the wrap button becomes `Label("Wrap", systemImage: "arrow.turn.down.left")` (text-only at the compact width, in the menu "Wrap Lines" stays); the picker `Text(selected?.name ?? "\(detected.name) (detected)")` and its menu row likewise; the find bar's select-all icon `text.badge.checkmark`.

### 10. F17

The binary view's non-local branch gets a `Copy Path` button (`.bordered`) beside its text. `notebookEditError` becomes "The notebook was not changed. \(reason)" where the reason is the error's `localizedDescription` when it is a `NotebookEditing` error with a message, else "It could not be edited".

### 11. F18

The corner: the editor's scroll view has both scrollers unless wrapping is on (the vendor sets `hasHorizontalScroller = !wrapLines`, so wrapped text has no corner). With wrapping off and legacy scrollers the square where they meet is drawn by the scroll view, in the system's gray. `EditorSessionCoordinator.setBackground` gives the scroll view the theme's background (`drawsBackground`, `backgroundColor`). The scroller style is never overridden: "Always show scroll bars" is the person's. If a corner still shows, it is how the system looks and #455 records it. Compare is already `.borderedProminent` in `diskBanner`; the screenshot predates it. Both are verified on a Mac in #455 with fresh `editor-*` snapshots.

## Risks / Trade-offs

- The corner's colour is verified only on a Mac, and may remain with legacy scrollers.
- Detection reads 200 lines on load: it is O(1) for the document's size and runs on the main thread in microseconds; no worker is needed.
- ⌘/ becomes a menu key: while the editor does not have the keyboard it is disabled and falls through, as every other editor key.
