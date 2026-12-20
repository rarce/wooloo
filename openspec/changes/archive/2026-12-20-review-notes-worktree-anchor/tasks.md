## 1. Pure rules (Foundation only, also tested on Linux)

- [x] 1.1 `ReviewNote.Anchoring` (`diff`, `workTree`) and `ReviewNote.anchoring` (default `.diff`), coded by hand: the key is written only for `.workTree` and absent means `.diff`.
- [x] 1.2 `ReviewNotesFile`: `version(of:)` over the whole merged contents (2 when any note anywhere is `.workTree`, else 1); `save` sets it after the merge; `read` accepts up to 2 and calls anything above `.newer`.
- [x] 1.3 `ReviewNoteWorkTree`: `lines(of:)`, `locate`, `resolve(_:file:)`, `make(...)` (a note on a line range of a file's text), `paths(of:)`.
- [x] 1.4 `ReviewNoteResolution.inFile(start:end:)`; `ReviewNoteAnchors.resolve` claims nothing about a work-tree note; `markers` marks a work-tree note only in a scope whose new side is the work tree, by new-side line number, and never marks an outdated one.
- [x] 1.5 `ReviewNoteFormat`: a work-tree note's place is "line 42" or "lines 42-45", its outdated suffix says "the file".
- [x] 1.6 `ReviewWorkTreeFiles`: the cache of file texts by path and `contentHash`, read once per hash.

## 2. Review

- [x] 2.1 `WorkspaceFiles.reviewListing(extraPaths:)` hashes the noted paths the list does not hold, into `ReviewListing.extraHashes`, in the same batch; `entries`, `statusPaths` and the cache are unchanged by them.
- [x] 2.2 `WorkspaceFiles.reviewWorkTreeFiles`: reads the noted files (hash first when the caller has none) on the blocking queue, up to `maximumFileBytes`, UTF-8 only; a missing file, a file too large or not text and a failed read are told apart.
- [x] 2.3 `ReviewSession`: after a read is applied and when the inbox gains a work-tree note, read what the cache lacks off the main thread, then refresh the resolutions and the decorations. A result of an older call is dropped.
- [x] 2.4 `refreshNoteResolutions`, `display(of:)` ("In the file", "Not in the file", never "Written in"), `resolveForSend` (the file now; diff notes only through the scope loop), the marks' filter.
- [x] 2.5 `ReviewSurfaceView`: the tray shows work-tree notes in every scope; no "Show in the diff" for them.

## 3. Tests (CI, macOS; the pure ones also on Linux)

- [x] 3.1 Coding: a diff note decodes to the same value and its JSON has no `anchoring` key; a work-tree note encodes with it and round-trips; a file with no key decodes as `.diff`.
- [x] 3.2 The file's version: no work-tree note → version 1 and no key `anchoring` in the bytes; one in worktree A → version 2; B saves only diff notes → still 2; the last one leaves A → 1; a version-1 reader (`supportedVersion` of 1) sees version 2 as `.newer` and does not write; a version 3 file is `.newer` here and is not written over.
- [x] 3.3 Relocation: same number and text; moved by edits above (step 2); the start of the file (fewer than two lines before) is never relocated by text alone; a repeated `}` is not another `}`; the text deleted → outdated; the file deleted → outdated; a file that cannot be read → unchecked; a range whose end moved before its start → outdated.
- [x] 3.4 Readers: a work-tree note never displays "Written in All", in any scope shown; `resolve` against a diff claims nothing; `resolveForSend` makes no listing for work-tree notes and resolves them against the file; the marks of a work-tree note appear in Unstaged, All and Branch and not in Staged.
- [x] 3.5 Review (CI): a noted file with no changes is not in `state.files`, the counts or the viewed summary, yet its note is located; the text is read once per hash (a counting reader) and again after an edit; the extra hashes are not in `entries`.
- [x] 3.6 Message: "1. src/a.swift, line 42"; an outdated one says it is not in the file any more.
- [x] 3.7 `make`: line, range, quote marks `" "`, the two lines before, a selection past the end of the file, a very long noted line (refused) and a very long line before one (fewer `before` lines).

## 4. Docs

- [x] 4.1 `docs/review-notes.md`: work-tree notes, the file's version and the release note.
- [x] 4.2 Archive the change; the delta is merged into `openspec/specs/review-notes/spec.md`.

## 5. Checks on a Mac (collected in #455)

- [ ] 5.1 Only possible once #448 can write one (nothing in the app calls `ReviewNoteWorkTree.make` before it): a work-tree note shows in the tray in all four scopes, is marked in Unstaged, All and Branch and not in Staged, and is sent as "line 42".
- [ ] 5.2 `review-notes.json` is version 1 with no `anchoring` after the last work-tree note is deleted, and a 0.5.x build shows an empty inbox while it is version 2.
