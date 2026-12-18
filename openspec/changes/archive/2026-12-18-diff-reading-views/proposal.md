## Why

Epic #385 (decisions F6, F14, F15, D13 in the issue) gives the diff table its reading options. #388 draws the rows and #391 decided what is in them (context, headers, whitespace); what is left of the *reading* is small things that each make a diff harder to read than it should be:

- Wrapping is not one option. The review wraps when View > Wrap Lines is on **or** the mode is Split; a file tab, a commit, Compare with Disk and the Settings preview wrap only in Split and ignore View > Wrap Lines. Split cannot be turned off wrapping: its sides have no sideways extent.
- Split in a narrow window gives each side too few columns to read; every code review tool falls back to Unified there (VS Code at 900 px, Zed by the pane width).
- Compare with Disk shows the path three times: the sheet's heading, a caption under it, and the table's own file header row, with the status text hidden.
- The word-level emphasis (the brighter tint behind the edited words) is `kindColor` at 0.35 alpha over a 0.12 line tint, whatever the theme; the syntax colours drawn on top were never checked against it.
- A binary, LFS, submodule or too-large file shows its placeholder in the review (#390) but a file tab (`.change` and commit documents) shows git's raw `Binary files … differ` line, a pointer file's text as a diff, `Subproject commit` lines, or an error banner.

## What changes

- **One wrap option.** View > Wrap Lines (`EditorWrapLines`) decides wrapping in Unified and Split, in every host of the table. Split unwrapped scrolls sideways as one: both sides move together.
- **Unified below a width.** A Split preference is shown as Unified while the table is narrower than 900 pt, and as Split again when it is wider. The stored preference never changes. A hint says so.
- **Compare with Disk** draws no file header row: the sheet's heading already says what is compared.
- **Emphasis contrast.** The word-emphasis fill is chosen per theme: the plain text keeps its contrast (and the WCAG threshold it had) and every syntax colour keeps 0.8 of its contrast on the line, while the fill stays visible (a test over the included themes).
- **Placeholders in a file tab.** A single-file diff of a binary, LFS-pointer, submodule or too-large file shows the review's banner text and no hunks, in file tabs, commits, Compare with Disk and the Settings preview.

## Impact

- Capability `diff-reading` gains requirements; nothing existing is removed. Split users with View > Wrap Lines off see long lines scroll sideways instead of wrap, which is the point of one option; turning the option on gives the old Split.
- Files: `DiffRows.swift`/`DiffRowInputs` (the file header row can be off), `DiffTableHost.swift` and `DiffTableView.swift` (effective mode from the width, split extent), `DiffRowHeights.swift` (the widest line of a split side), `DiffRowViews.swift` (emphasis fill), `WoolooTheme.swift` (emphasis tint), `WorkspaceDiffView.swift`, `WorkspaceDiskComparisonView.swift`, `WorkspaceDocumentView.swift`, `HerdrSettingsView.swift`, `ReviewSurfaceView.swift` (one call each), new `DiffWrap.swift` and `DiffPlaceholders.swift` for the pure rules, and tests. The Xcode project lists the new files.
- No change to the staging, notes or keyboard code.
