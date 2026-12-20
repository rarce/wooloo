## Context

The list is the critique's closed one (`.impeccable/critique/2026-12-20T11-40-08Z__wooloo-workspacedocumentview-swift.md`, findings F10 to F18) plus five text behaviours. Most are one-line changes; the design below records only where there is a choice. Spanish strings of the issue are written in English, as every string of the app is.

## Decisions

### 1. F11 Blame

`EditorGitBlame` writes "Not committed" and takes its font size from a value the view sets (`typography.small`): the coordinator has no environment, so the view passes `blameFontSize` and `refresh()` already runs when the typography changes (`.onChange(of: typography.codeFont)`).

### 2. F12 The "…" menu

`symbolItems` is deleted. `navigateToSymbol` stays: the Outline and Go to Symbol use it.

### 3. F13 Commands

Five `EditorCommand` cases: `toggleOutline`, `toggleBlame`, `toggleLineComment`, `indentLines`, `outdentLines` (raw values `editor_*`), listed in the palette with their group ("Editor") and, for the last three, the shortcuts the editor already had: ⌘/, ⌘] and ⌘[ (CodeEditSourceEditor's key monitor handles them while the text view has the keyboard). `needsSource` is true for all five. The two toggles have no shortcut; they go in the View menu beside Wrap Lines, the other three in Edit after Find.
- **⌘/ is ours.** The vendored `handleCommandSlash` toggles `cursorPositions.first` only and its cache is a `~Copyable` threaded through shift factors that make a multi-position version risky to patch. `EditorLineComment` (Foundation only) computes the replacements instead: for every selected line (each line once), the comment string of the syntax's language (`lineCommentString`, or the range comments' start and end), one decision for all lines (all commented: remove; else comment), the mark inserted after the line's leading whitespace and removed with one space after it if there is one. The replacements go to the text view in one undo group, from the end of the text to its start so offsets stay valid, and touch only content, never a line ending. The one line removed from the vendor, `case (commandKey, "/")` in `handleCommand`, hands the key to the menu item, which runs the same code as the palette.
- ⌘[ and ⌘] stay with the vendor's `handleIndent`, which already loops over every cursor; the commands call it (`controller.handleIndent`), so they are the same code with a menu entry. `⌘[`/`⌘]` are not Herdr's (⇧⌘[ and ⇧⌘] are the tabs).
- A menu item that is disabled lets its key through; `editorCommandApplies` answers true only for a source editor with the keyboard, as for the other editor commands.

### 4. Brackets

`EditorBracketHighlight.value(selectionCount:)` returns `.bordered` up to 8 selections and nil above (`limit = 8`); the view passes it as `bracketPairHighlight:`. The colour is the vendor's default.

### 5. Indentation

`EditorIndentDetection.detect(_ text: String) -> EditorIndentStyle?` reads the first 200 lines (by `\n`, `\r\n` and `\r`): a line that begins with a tab counts for tabs; a line of spaces counts for the *difference* from the previous indented line when that is 1...8, a width detected as the most frequent difference (ties: the smaller). Fewer than 2 indented lines: nil. The view keeps `detectedIndent` in `@State`, set where a document finishes loading and on `diskReload`, never while typing, and `indentOption`/`tabWidth` use `detectedIndent ?? setting`. The status bar shows the effective value; the menu still edits the setting (the fallback), with a help that says so. Nothing converts text.

### 6. CRLF

`TextView.insertNewline` inserts `layoutManager.detectedLineEnding.rawValue`, and the formatting filters receive the same ending (`TextViewController+TextFormation.swift:99`), so Return in a CRLF file inserts CRLF. A file with mixed endings gets the majority. This is verified by reading and by a Mac test (`EditorCrlfTests`: a CRLF text view, `insertNewline`, no bare LF), not changed. Our comment code does not touch line endings.

### 7. F10 Find in diffs

Find stays enabled in a diff tab (the lead's decision: a permanent line would be chrome on every diff): `findShortcuts` is attached to `.change` and `.commit` documents too, and `WoolooCommandAvailability` lets the Find commands apply to them, so the menu item does not fall through. In a diff its action is `showsFindNotice()`: it sets `findNotice` (a `@State` flag with the time it was shown), announces "Find works in Review" through `EditorAnnouncement.post`, and a `.task(id:)` clears it after five seconds. The notice is a `DocumentBanner` at the top of the tab, "Find works in Review", with the button "Open in Review" (`actions.onOpenInReview`, which exists for change tabs; for a commit tab, which has no Review entry, the button is absent and the notice reads "A commit's diff cannot be searched here"). Esc clears it (an `.onExitCommand`), as does losing the keyboard.

### 8. Find count

`DocumentFindModel.count` changes after the person typed or moved are posted with `EditorAnnouncement.post` ("1 of 12 matches", "No matches"), debounced by the count/current pair so a re-search without a change is silent.

### 9. F14 to F16

Plain edits: `ContentView` tab icon `.foregroundStyle(selected ? theme.accent : .secondary)`; `QuickOpenView` `.semibold`; `Text("Go to Line").font(.system(size: typography.heading, weight: .semibold))`; the wrap button becomes `Label("Wrap", systemImage: "arrow.turn.down.left")` (text-only at the compact width, in the menu "Wrap Lines" stays); the picker `Text(selected?.name ?? "\(detected.name) (detected)")` and its menu row likewise; the find bar's select-all icon `text.badge.checkmark`.

### 10. F17

The binary view's non-local branch gets a `Copy Path` button (`.bordered`) beside its text. `notebookEditError` becomes "The notebook was not changed. \(reason)" where the reason is the error's `localizedDescription` when it is a `NotebookEditing` error with a message, else "It could not be edited".

### 11. F18

The corner: the editor's `NSScrollView` has both scrollers; with the system's "always show scroll bars" the corner between them is drawn gray. `EditorSessionCoordinator.prepareCoordinator` sets `scrollView.scrollerStyle = .overlay` (an overlay scroller has no corner) and sets it again on `NSScroller.preferredScrollerStyleDidChangeNotification`. Compare is already `.borderedProminent` in `diskBanner`; the screenshot predates it. Both verified on a Mac in #455 with fresh `editor-*` snapshots.

## Risks / Trade-offs

- The scroller style is the most likely to need another pass: it is verified only on a Mac.
- Detection reads 200 lines on load: it is O(1) for the document's size and runs on the main thread in microseconds; no worker is needed.
- ⌘/ becomes a menu key: while the editor does not have the keyboard it is disabled and falls through, as every other editor key.
