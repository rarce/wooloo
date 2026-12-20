## Why

The window check of #435 found that ⏎ on a file of the Changes list does nothing, though the spec and `docs/review-shortcuts.md` say it opens the review at the file. The explorer's key monitor takes the first command whose key matches, and ⏎ is Rename, which Changes does not offer, so the key is dropped.

## What Changes

- In Changes the key monitor matches only the commands that apply there, and ⏎ is a key of Open, as a double click is.
- The Files tab is unchanged: ⏎ still renames.

## Capabilities

### Modified Capabilities

- `change-review`: the entry from Changes names ⏎ and ⌘↓ and says Rename does not take ⏎ there.

## Impact

`ExplorerFileCommand.matching` / `matches` in `WorkspaceBrowserView.swift`; a test in `ReviewShortcutsTests`. Issue #435.
