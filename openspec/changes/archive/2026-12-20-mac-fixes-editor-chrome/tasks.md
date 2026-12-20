## 1. Fixes

- [x] 1.1 Git bar: the row chooses between the Review button with its label and without it (`WorkspaceGitBar.statusRow`, `ReviewEntryButton.showsLabel`).
- [x] 1.2 Editor status bar: the row chooses between full trailing items and compact trailing items with the top layout priority; the scrolling rendering is removed (`EditorStatusBar.body`).
- [x] 1.3 Unit tests for the choice of renderings where they can be tested.

## 2. Snapshots

- [x] 2.1 Re-record the six snapshots on this Mac and look at each.

## 3. Specs

- [x] 3.1 Merge the delta into `openspec/specs/{editor-chrome,change-review}` and archive this change.

## 4. Checks

- [x] 4.1 Plain and strict build-for-testing; the full suite (only the eight failures known on this Mac); `ViewSnapshotTests` apart from the four that fail on `main`.
