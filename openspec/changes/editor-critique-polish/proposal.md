## Why

The final critique of epic #441 (#455) left the design-rule breaches and the polish of issue #480: the note marks used the system accent, a 7 pt bold digit and a 10 pt glyph (N8); the change peek used `.headline`, which is bold on macOS (N9); a gray corner square stayed in every editor snapshot (N6); Compare in the conflict banner did not stand out in an inactive window (N7); the current find match made comments unreadable (N14); and the replace chevron and the page style button needed their labels (N15, N19).

## What Changes

- Note marks: the theme's accent, `typography.caption` and `typography.tiny`, digit in semibold. The peek, the notes popover and the syntax picker: the type scale, semibold at most; the editor hands the peek its theme and scale.
- The editor's scroll view hides a scroller with nothing to scroll (`autohidesScrollers`), which takes the corner with it.
- A banner's main button is drawn with the theme's accent fill (`DocumentProminentButtonStyle`).
- The current find match is the ground's shade moved away from the text plus a peach outline; a test walks every theme.
- The page style toggle gains a value; the replace chevron already had its label and now a test says so.

## Capabilities

### Modified Capabilities
- `editor-polish`: the corner and Compare requirement is restated; four requirements are added.

## Impact

`EditorNoteMarksView.swift`, `EditorHunkPeekView.swift`, `EditorHunkPeekCoordinator.swift`, `EditorNotesPopover.swift`, `EditorSyntaxPicker.swift`, `DocumentStatus.swift`, `WoolooTheme.swift`, `WorkspaceDocumentView.swift`, the vendored `TextViewController+LoadView.swift` (a marked patch, in `Vendor/README.md`); the editor snapshots.
