## Why

Issue #454 (E10) of the editor epic (#441), decision D10: the closed list of polish findings F10 to F18 of the 2026-12-20 critique, plus five behaviours of the text that the critique's personas hit (brackets, indentation, CRLF, comments, Find). It adds no feature: each item makes something that exists say what it is, be reachable, or behave the same in every case.

Findings F1 to F9 are not here: F1 (reloads) and F8 (Keep Mine) are #450 and #451, F2/F3/F4/F6/F7/F9 were done by #445, #446, #448, #449 and #452. Checked against the code of this branch: nothing below was fixed earlier.

## What Changes

- **F11 Blame** on an uncommitted line says "Not committed" (the English of the app's other texts; the issue's Spanish wording is "Sin commit"), and its size comes from the type scale (`typography`), not from `textView.font`.
- **F12** The "…" menu no longer lists the file's symbols (they are the Outline, Go to Symbol and the breadcrumbs). MODIFIED `editor-chrome`.
- **F13** Outline, Inline Git Blame, Toggle Line Comment (⌘/), Indent and Outdent (⌘] and ⌘[) are commands: in the menu bar (View for the two toggles, Edit for the other three) and in the palette, with the shortcuts they already had.
- **F14** The icons of document tabs are secondary, and accent only on the selected tab.
- **F15** Quick Open marks matches in semibold, not bold, and Go to Line's title uses `typography.heading`.
- **F16** The wrap toggle in the status bar reads "Wrap" (an icon and a word), the syntax picker "Swift (detected)", and the find bar's Select All Matches has a clearer icon.
- **F17** An SSH binary file offers "Copy Path", and a notebook that cannot be edited says why in plain words.
- **F18** The gray square of the corner goes and Compare in the conflict banner is prominent. Both are verified on a Mac (#455).
- **F10** ⌘F in a diff or commit tab stays enabled and shows a transient notice, "Find works in Review", with an "Open in Review" button, that goes away after five seconds or on Esc and is announced to VoiceOver. A diff tab has no permanent line.
- **Brackets** The pair of the bracket at the cursor is outlined (`bracketPairHighlight: .bordered`), and not with more than 8 selections.
- **Indentation** is detected for each file, and used only for what is typed new. A file is never converted.
- **CRLF** Return in a CRLF file inserts CRLF, and the commands below never mix endings. Verified in the code; a test records it.
- **Comments** ⌘/ toggles every selection, not only the first.
- **Find** announces the number of matches to VoiceOver.

## Capabilities

### New Capabilities

- `editor-polish`: the behaviours above, each as a requirement with the scenario that tests it.

### Modified Capabilities

- `editor-chrome`: the "…" menu without the symbols.

## Impact

`EditorGitBlame`, `EditorDocumentMenu`, `CommandPalette` (`EditorCommand`: toggleOutline, toggleBlame, toggleLineComment, indentLines, outdentLines), `WoolooApp` (menu items), `WorkspaceDocumentView` (commands, bracket highlight, indentation, Find in diffs, binary/notebook messages, the corner), `EditorMultiCursor` (exhaustive switch), `ContentView` (tab icons), `QuickOpenView`, `EditorStatusBar`, `EditorSyntaxPicker`, `DocumentFind`, `DocumentStatus` (Compare). New Foundation-only `EditorIndentDetection`, `EditorLineComment`, `EditorBracketHighlight`. One line of `Vendor/CodeEditSourceEditor` (`handleCommand` no longer takes ⌘/, which the command now serves, so the menu key and the palette run the same code for every selection).
