## Why

The first run of the epic on a Mac (Xcode 27.2, 3637 tests, six `ViewSnapshotTests` that had never been recorded on a Mac) found two layout regressions that no unit test sees:

- **R1.** The Git bar lost the branch name. With the Review button of #452 beside it, the bar read "⑂ …" at 2560 px and at the minimum width: the button kept its label and the name truncated to nothing. The button already falls back to its symbol, but only when it is *offered* too little, and the stack offers it the room the name could have had.
- **R2.** The editor's status bar clipped at the minimum width. The leading items kept their full text ("1 uncommitted change", "Mark Viewed"), and the trailing items were left what remained: the last one was cut mid-glyph ("S'"). The short forms the specs define for a narrow width were not reached, because the trailing items had the lowest priority and a scrolling rendering as their last resort.

## What Changes

- **Git bar:** the row is a `ViewThatFits` of two renderings, with the Review label and without it. The label goes first; the branch name truncates only after that.
- **Editor status bar:** the bar is a `ViewThatFits` of two renderings: the leading items with the full trailing items when everything fits at its natural size, else the compact trailing items with the highest layout priority, so they keep their place and the leading items take their short forms or truncate (the document status first) in the order the spec gives. The scrolling rendering, which could cut a glyph, is gone.
- The six snapshots that show these bars are recorded on a Mac (`testDocumentEditor`, `testConfigurationEditor`, `testMainWindowEditing`, `testMainWindowAtMinimumWidth`, `testMarkdownPreview`, `testMarkdownPreviewDocument`). The four that fail on `main` too are left alone.

## Capabilities

### Modified Capabilities

- `editor-chrome`: the trailing items keep their place and are never cut; the leading items shorten for them.
- `change-review`: the Git bar's Review button gives up its label before the branch name gives up any of its own.

## Impact

`WorkspaceGitBar.swift`, `ReviewEntryButton.swift`, `EditorStatusBar.swift`; tests for the choice of renderings; six snapshots under `woolooTests/Snapshots/Views`. No change to what an item says, to a key or to a file format.
