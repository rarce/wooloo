## Why

Issue E4a (#447) of the editor ADE epic (#441), decision D4 (consensus v3.1). Review notes exist only on the lines of a diff: a note names a scope, and its lines are looked for in a diff of that scope. The editor epic lets a person note lines of a file they are reading (#448 builds that interface), where there is no diff and no scope. The model must be able to say "these lines of this file, as they are in the work tree" without breaking the inbox, `review-notes.json` or an older wooloo.

## What Changes

- **A note can be anchored to the work-tree file** (`ReviewNoteAnchors.swift`): `ReviewNote` gains an optional `anchoring` key, encoded only when it is `.workTree` and read as "a note of a diff" when it is absent. `ReviewScope` and the scope picker do not change. A work-tree note keeps `scope = .all`, `kind` line or range, side new at both ends, a quotation whose lines have the mark `" "`, and a `path` relative to the worktree.
- **The notes file is version 2 only while it needs to be** (`ReviewNoteModel.swift`): after the merge `save(key:notes:)` makes of every worktree's notes, the file is written as version 2 when any worktree has a work-tree note and as version 1 otherwise. The key `anchoring` appears only in a version 2 file. This wooloo reads versions 1 and 2; a version-1 wooloo (0.5.x) reads version 2 as a newer file: it shows an empty inbox, for diff notes too, and never writes over it.
- **Work-tree notes find their lines in the file on disk** (`ReviewNoteWorkTree.swift`, new): by number and text, then by text and the two lines before it, the second step only when those two lines were kept (so never at the start of the file). A note is outdated only when its text is gone from the file (or the file is), never because the lines are not in a diff.
- **Every reader of a note's scope looks at `anchoring` first**: `resolve`, `refreshNoteResolutions`, `display(of:)` with its "Written in", `resolveForSend` with its loop over scopes, `markers`, and the wording of `ReviewNoteFormat`. A work-tree note never says "Written in All".
- **Review shows them** (`ReviewSession+WorkTreeNotes.swift`, new; `WorkspaceFiles+Review.swift`): the tray lists them in every scope as "In the file". The diff marks them only in Unstaged, All and Branch, whose new side is the work tree; Staged does not. The text of each noted file is read off the main thread, up to `maximumFileBytes`, cached by the file's `contentHash` and read once per file per refresh. A noted file that has no changes is not in the list, so its path is added to the refresh's hash request; the hashes come back apart (`ReviewListing.extraHashes`) and never enter `entries`, so the list, the counts and the viewed marks do not see them.
- **Sending is the same send**: the same `ReviewNoteDelivery`, target and rules; each work-tree note is resolved against the file as it is when the message is made, and its place reads "line 42" after its path.
- **An API for the editor** (#448): `ReviewNoteWorkTree.make(...)` builds a work-tree note from a file's text and a line range, and `ReviewNoteInbox.add` takes it. No interface here.
- **Docs**: `docs/review-notes.md`, with the release note about version 2.

Not in this change: the editor's interface to write, list or open notes (#448), margin marks in the editor (E5), notes on a file with unsaved edits (the editor decides; here the text is the file on disk), `headBlob` hashes for viewed marks (E6).

## Capabilities

### Modified Capabilities

- `review-notes`: how a note is anchored; how its lines are found again; the file's version; where it is marked; how its place reads in a message.

## Impact

`ReviewNoteAnchors.swift` (the field, the coding, `resolve`, `markers`), `ReviewNoteModel.swift` (the file's version rules), `ReviewNoteFormat.swift` (place and outdated wording), `ReviewNoteTray.swift` (`refreshNoteResolutions`, `display(of:)`, `resolveForSend`), `ReviewSurfaceView.swift` (the file cache, `Read`, the marks' filter, the call after a read), `WorkspaceFiles+Review.swift` (`extraHashes`, a file read), new `ReviewNoteWorkTree.swift` and `ReviewSession+WorkTreeNotes.swift`, `docs/review-notes.md`, tests (`ReviewNotesTests`, a new `ReviewWorkTreeNotesTests`), `project.pbxproj` for the new files. No change in the wire format of version-1 files. Depends on nothing; #442 (editor status bar) runs in parallel and owns `WorkspaceDocumentView`, `ContentView` and the new editor files, none of which this touches. #443 (the worktree helper) supplies the root and relative `path` the editor passes in.
