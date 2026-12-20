# Viewed marks in the editor

Review's "viewed" mark answers "have I read this file as it is now?". The editor shows and sets the same mark.

- **One object.** The marks of a worktree are one `ReviewViewedMarks` per marks file and root in the process (`ReviewViewedBoard`). Every Review tab and every editor of that worktree reads and writes it, so a mark made in one shows in the others at once and a tab that saves writes these marks, not a copy it loaded earlier. Opening a Review does not read the file over them; only after a failed load is the file read again.
- **One key.** The editor's key is Review's (`ReviewViewedKey(root, path, headBlob, contentHash)`). `WorkspaceFiles.reviewViewedKey` computes it with the listing's own scripts and parsing: `hashScript` (a symlink by its link text, which is why the version the editor read is not used), the work tree's and the index's `diff-index -M --raw`, whose left oid is the HEAD blob also for a renamed file, and `headBlobSection` for any other path. The mark goes when the content does.
- **When the item is there.** For a file Review lists in some scope: its content differs from HEAD, or its index does (a file staged and then undone in the work tree is still listed), or only its mode changed. A buffer with unsaved changes shows it disabled, "Save first": the mark is of the file on disk.
- **⌥⌘V** is Review's "Mark Viewed and Go to Next File"; in the editor it only marks, and only the editor that has the keyboard serves it.
- **Marking** drops the baseline of what changed on disk (`docs/editor-disk-changes.md`); unmarking does not bring it back.

The rules are `EditorViewed.swift` (Foundation only) and `ReviewViewedMarks.swift`; the model is `EditorViewedModel`; the design is `openspec/changes/archive/2026-12-20-editor-viewed-marks/design.md`. Limits:
- The editor only marks files with uncommitted changes. A file committed on the branch is marked from Review's Branch scope.
- A stat-dirty tracked file with a clean filter or an eol conversion: the editor offers it and the listing drops it. Rare.
- A symbolic link's key is the hash of what `readlink` prints, which includes a trailing newline, as Review's listing has done since #385. The editor matches it; the hash is not of the bare link text, and changing it would invalidate saved marks.
- Reading a file's key runs `status` and `diff-index` as the listing does, so a clean filter configured for the path may run, as it does for Review. It writes no object and does not touch the index.
- Another process writing the marks file (two wooloo builds sharing Application Support) is not re-read while a holder is alive.

Not fixed here: `hashScript` takes root-relative paths (#458).
