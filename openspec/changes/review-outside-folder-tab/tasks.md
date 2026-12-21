## 1. Pure rules (Foundation only)

- [ ] 1.1 `EditorWorktree.ownedRoot(reviewRoot:reviewToplevel:fileToplevel:canonical:)`: the root when both tops are one place and the root is inside it, spelled as given and normalized; nil otherwise.
- [ ] 1.2 `ReviewRepositoryPaths.reviewRoot(for:in:)`: nil for a listed path inside the folder and at the top level, the Space's root normalized for one outside it.

## 2. The tab

- [ ] 2.1 `WorkspaceDocument.reviewRoot` (in `id`, in `tabTitle(among:)`), `WorkspaceDocumentSnapshot.reviewRoot` (saved, validated on restore), `WorkspaceDocumentStore.open(…, reviewRoot:)`.
- [ ] 2.2 `ContentCommands.openReviewFile` passes it and builds the same id.

## 3. The editor's worktree

- [ ] 3.1 `EditorWorktree.resolve(path:in:reviewRoot:)` and `worktree(ofFile:at:reviewRoot:)`; `ContentView` passes the document's root in the one place it builds `worktreeOfFile`.

## 4. Docs

- [ ] 4.1 `docs/diff-review.md` (the limit is replaced by what holds and the terminal-link limit), `docs/editor-viewed-marks.md` (the line that cites #489), `docs/review-notes.md` (one sentence). Not `docs/editor.md`.

## 5. Tests (CI, macOS; the pure ones Foundation only)

- [ ] 5.1 Pure: `ownedRoot` (same top, other top, root outside, `/tmp` and `/private/tmp`, trailing slash), `reviewRoot(for:in:)`.
- [ ] 5.2 `WorkspaceDocument`: `id` with and without the root, the title detail, the snapshot round trip and an old snapshot without the key, a relative or NUL root dropped.
- [ ] 5.3 Sandbox (`WorkspaceGitSandbox`), Space at `<repo>/app`, changed `lib/y.swift`: `resolve` with the root, without it, with a root of another repository, from a tab at the top level and from one at `<repo>/lib`; the mark from the editor shows in the Space's Review and the reverse; the note is in that inbox; `openReviewFile` opens a tab with the root and Open in Review shows the Review's tab without opening another; a file inside `app/` opens with no root.
- [ ] 5.4 The existing `EditorWorktreeTests` pass unchanged.
