## 1. Pure rules (Foundation only)

- [x] 1.1 `EditorWorktree.ownedRoot(reviewRoot:reviewToplevel:fileToplevel:canonical:)`: the root, normalized as given, when `canonical` of the two top levels is one place (Git has said the root is inside its own); nil otherwise. No textual containment of the root in the top level.
- [x] 1.2 `ReviewRepositoryPaths.reviewRoot(for:in:)`: nil for a listed path inside the folder and at the top level, the Space's root normalized for one outside it.

## 2. The tab

- [x] 2.1 `WorkspaceDocument.reviewRoot` (`private(set)`, in `id`, in `tabTitle(among:)`), `WorkspaceDocumentSnapshot.reviewRoot` (saved; on restore kept only for a non-draft `.file` tab, absolute, normalized, with no `.`/`..`/NUL, and not the tab's `location.root`), `WorkspaceDocumentStore.open(…, reviewRoot:)`.
- [x] 2.3 `WorkspaceDocumentStore.save`: on success the clean tabs of the same location and path take `version`, `text`, `savedText`, `diskState`, `unseen`, `error` and `diskReload`; a dirty one is left to the disk check. Only `save` and its helper are touched.
- [x] 2.2 `ContentCommands.openReviewFile` passes it and builds the same id.

## 3. The editor's worktree

- [ ] 3.1 `EditorWorktree.resolve(path:in:reviewRoot:)` and `worktree(ofFile:at:reviewRoot:)`; `ContentView` passes the document's root in the one place it builds `worktreeOfFile`.

## 4. Docs

- [x] 4.1 `docs/diff-review.md` (the limit is replaced by what holds and the terminal-link limit), `docs/editor-viewed-marks.md` (the line that cites #489), `docs/review-notes.md` (one sentence). Not `docs/editor.md`.

## 5. Tests (CI, macOS; the pure ones Foundation only)

- [x] 5.1 Pure: `ownedRoot` (same top, other top, nested repository, other linked worktree, `/tmp` and `/private/tmp`, trailing slash, a root spelled with a prefix that is neither top level's, with `canonical` the identity), `reviewRoot(for:in:)`.
- [x] 5.2 `WorkspaceDocument`: `id` with and without the root and stable while the tab is edited, saved and reloaded; the title of a pair of tabs at one location (`tabTitle(among:)`); the snapshot round trip and an old snapshot without the key; a root dropped when relative, with `..`, with a trailing slash, with a NUL, equal to the location, or on a tab that is not a file or is a draft.
- [x] 5.5 Saving one of two tabs of the same file: the clean one takes the text with no notice; a dirty one is marked changed; a disk check in flight during the save leaves the twin current.
- [x] 5.3 Sandbox (`WorkspaceGitSandbox`), Space at `<repo>/app`, changed `lib/y.swift`: `resolve` with the root, without it, with a root of another repository, from a tab at the top level and from one at `<repo>/lib`; the mark from the editor shows in the Space's Review and the reverse; the note is in that inbox; `openReviewFile` opens a tab with the root and Open in Review shows the Review's tab without opening another; a file inside `app/` opens with no root.
- [x] 5.4 The existing `EditorWorktreeTests` pass unchanged.
