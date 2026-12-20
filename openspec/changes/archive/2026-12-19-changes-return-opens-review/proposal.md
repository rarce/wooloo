## Why

The window check of #435 found that ⏎ on a file of the Changes list does nothing, though the spec and `docs/review-shortcuts.md` say it opens the review at the file. The explorer's key monitor takes the first command whose key matches, and ⏎ is Rename, which Changes does not offer, so the key is dropped.

Checked in the window, two more causes came up. ⌘↓ (Open) did nothing either: the key monitor and the palette are registered once, on appear, and their closures kept the first render's view, whose `onOpenReview` acted with that render's window state. And the first entry after launch, into a review tab that was restored but not shown, opened the review at its top: the reveal scrolled to the file, then patches of the files above it arrived and pushed it down.

## What Changes

- In Changes the key monitor matches only the commands that apply there, and ⏎ is a key of Open, as a double click is.
- The Files tab is unchanged: ⏎ still renames.
- The key monitor and the palette reach the current render's handlers through a route the view updates on every render.
- A reveal stays pending, and is applied again, while patches are being read.

## Capabilities

### Modified Capabilities

- `change-review`: the entry from Changes names ⏎ and ⌘↓, says Rename does not take ⏎ there, and that the first entry after launch lands on the file.

## Impact

`ExplorerFileCommand.matching` / `matches` and `ExplorerShortcutRoute` in `WorkspaceBrowserView.swift`; `ReviewSession.applyPendingReveal`; a test in `ReviewShortcutsTests`. Issue #435.
