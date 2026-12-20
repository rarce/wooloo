## Context

A review note today is `(path, scope, kind, start, end, quote)`. Its lines are found again only in a diff of its `scope`, by `ReviewNoteAnchors.resolve` over a `ParsedDiff`, and five places read `note.scope` to decide what to say or do with it. The inbox is one list per worktree in `review-notes.json`, `{ "version": 1, "worktrees": { key: [note] } }`, which a wooloo that finds a higher version reads as empty and never writes (`.newer`).

The editor epic (#441, D4) needs a note on lines of a file, written where there is no diff. It must not add a scope (the picker and every `switch` over `ReviewScope` would change), must not break an installed 0.5.x, and must not make Review judge such a note "not in this diff".

## Decisions

### 1. One optional key, not a new scope and not an enum with a payload

`ReviewNote` keeps `scope` and gains `anchoring: Anchoring`, `enum Anchoring: String { case diff, workTree }`, default `.diff`. The coding is written by hand: `encode` writes the key only for `.workTree`; `decode` reads it with `decodeIfPresent` and an absent key is `.diff`. A diff note therefore has no `anchoring` key and decodes to the same value as before, and a note of version 1 decodes unchanged. An unknown value of the key fails the decode, as any malformed note does; only a newer wooloo would write one, and it would write a newer file version too.

A work-tree note stores:

- `anchoring = .workTree`, `scope = .all` (its new side is the work tree and its wording is "line 42"; the value is never judged, see 3),
- `kind` `.line` or `.range`, never `.hunk`,
- `side = .new` at both ends, the line numbers 1-based in the file,
- `before`: the up to two lines before each end **in the file**, nearest last (a hunk does not bound them here),
- a quotation whose lines have the mark `" "`,
- `path` relative to the worktree (the editor's helper, #443, gives it).

### 2. The file's version is a property of the whole file

`ReviewNotesFile.save(key:notes:)` reads the file, replaces one worktree's list and rewrites **every** worktree. So the version cannot be a constant and cannot be computed from the worktree being saved: worktree A may hold a work-tree note while B saves only diff notes. After the merge, `save` sets `contents.version = ReviewNotesFile.version(of: contents.worktrees)`: 2 when any note of any worktree is `.workTree`, else 1. The invariant "`anchoring` appears only in a version 2 file" follows: the key is written only for a `.workTree` note, and any such note makes the version 2.

`read` accepts versions up to `supportedVersion` (2) and calls a higher one `.newer`. A 0.5.x build, whose supported version is 1, calls version 2 `.newer`: it shows an empty inbox (diff notes included), saves nothing, and so cannot lose a work-tree note by writing over it. The file goes back to version 1 on the first save after the last work-tree note leaves, so using 0.6 without editor notes never empties 0.5.x's inbox. This is the designed behaviour while a work-tree note exists, and it goes in the release notes (and `docs/review-notes.md`).

A saving race changes nothing: all writers share one queue, and the version is computed inside the one read-modify-write.

### 3. Every reader of `note.scope` looks at `anchoring` first

| Reader | For a work-tree note |
|---|---|
| `ReviewNoteAnchors.resolve` | claims nothing against a diff (`.unchecked`); the file resolver does the work |
| `refreshNoteResolutions` | does not filter it by `scope == scope`; resolves it against the cached file text in every scope, also while whitespace is ignored (the file's text is not a diff) |
| `display(of:)` | no "Written in"; place from its own lines; state "In the file", "Not in the file" or "Loading…" |
| `resolveForSend` | out of the loop over `Set(batch.map(\.scope))` (no listing, no patches); resolved against the file read now |
| `markers` | only in a scope whose new side is the work tree (Unstaged, All, Branch), by new-side line number; never for an outdated note |
| `ReviewNoteFormat.place` | "line 42" / "lines 42-45", no version suffix; the outdated suffix says "the file" |
| the diff decorations' filter (`notes.filter { $0.scope == scope }`) | includes work-tree notes whatever the scope |

The compiler finds the exhaustive `switch`es over `ReviewNoteResolution` (a new case, 4); the others are the sites above, found by search for `.scope`, and a test per row keeps them honest.

### 4. Finding the lines again in the file

`ReviewNoteResolution` gains `.inFile(start: Int, end: Int)`: both ends found, as file line numbers. It is not `.located`, which holds a `DiffLineID` that a file has no use for.

The file's lines are its text split at `"\n"` only, with the empty piece after a final `"\n"` dropped (the editor's `lineEdits` splits the same way); a `"\r"` stays in the line. The anchor of an end is looked for as `ReviewNoteAnchors.locate` does for a diff, over the file:

1. the line with the same number and text;
2. only when the anchor kept two lines before it: the nearest line (by number) with the same text and the same two lines before it.

Because `before` is taken from the file, a line near its start has fewer than two lines before it and step 2 does not apply: a note on the first lines of a file, or on a `}`, is never moved onto another line that merely has the same text. A note whose ends are found but out of order is outdated.

States: `.inFile` when both ends are found; `.outdated` when the text is gone **or the file is deleted**; `.pending` before the text has been read; `.unchecked` when the file is not text, is over `maximumFileBytes`, or could not be read. The last two claim nothing. A work-tree note is never outdated because its lines are not in a diff.

### 5. Reading the file, off the main thread, once per content

Review reads patches, not files, so it needs the text of every file that has a work-tree note.

- **The key is the content hash.** `ReviewFileEntry.contentHash` already is the hash of the work-tree bytes (`hashScript`, `--no-filters`) for every listed file. A noted file that is not listed (no changes in the scope, which is most of them) is added to the refresh's hash request: `reviewListing(extraPaths:)` hashes the paths that no entry holds, in the same batch (`hashSection`), and returns them in `ReviewListing.extraHashes: [path: hash]`. They are not entries, so the list, the counts, `statusPaths`, the viewed summary and the pruning do not see them. `headBlobSection` is not asked: only the work-tree hash matters here.
- **The cache** (`ReviewWorkTreeFiles`) holds, per path, the hash it was read at and the result (`lines`, `missing` or `unreadable`). After a read is applied, the session compares the hashes of the work-tree notes' paths with the cache and reads only the files whose hash changed: once per file per refresh, never once per note. A path no note has is dropped. Over SSH nothing changes: the hash comes from the same batch and the text is read only when the hash does.
- **The read** is `WorkspaceFiles.reviewWorkTreeFiles`, run with `WorkspaceFiles.blocking(at:)`: `readData` up to `maximumFileBytes`, UTF-8 and no NUL bytes, else `unreadable`; a hash of `-` (the file is gone) is `missing` without a read. It takes a hash when the caller has one and gets one with a `hashSection` when not, which is the case of a note added between two refreshes: the inbox's change reads that note's file at once, without waiting for a listing.
- **Ordering.** Results carry the epoch of the call that asked; a result of an older call than the newest is dropped, and the newest call reads what the cache still lacked. The result is stored under the hash that was asked for, so a file that changes between the hash and the read is read again at the next refresh.
- **Whitespace.** The resolutions of work-tree notes do not depend on `-w`: they are made from the file, not from a diff.

The first read of a note's file shows "Loading…" in the tray, as a diff note does while its patch is loading.

### 6. Where they show in Review

- **The tray** lists every note of the worktree, as now, and a work-tree note shows "In the file" in every scope. It has no "Show in the diff" button: whether the line is in the diff shown is not the question it answers, and opening the file at the line is E5's.
- **The diff margin** marks a located work-tree note on the line whose new-side number is the note's end line, only when that line is in a hunk of the diff shown and the scope is Unstaged, All or Branch. In Staged the new side is the index, not the file the note is about, so there is no mark. A note with no hunk line at its number has no mark in that scope (the tray still has it).

### 7. Sending

The same `sendNotes`, `ReviewNoteDelivery`, target and rules. `resolveForSend` reads the work-tree notes' files now (one read per file, with a hash first), resolves each, and leaves diff notes to the scope loop, which now sees only diff notes. A file that cannot be read gives `.unchecked`, a missing file or lost text `.outdated`. The message line is `1. src/a.swift, line 42`, the worktree wording of `ReviewNoteFormat` with the path before it, as for any note; an outdated one is "…, line 42 (these lines are not in the file any more; quoted as they were)".

### 8. The API for the editor

`ReviewNoteWorkTree.make(path:firstLine:lastLine:in:text:id:created:)` builds a note from a file's text and a 1-based line range, with the two lines before each end and the quotation; it returns nil for a range outside the text, or when the first or last noted line is over 4 KiB (the anchors keep those lines whole and a minified file would fill the notes file). A line before an end that is over 4 KiB is not refused: the `before` lines are cut there (fewer than two are stored), so step 2 of 4 does not apply to that end, as at the start of a file. The editor adds it with `ReviewNoteInbox.add`, which already refuses a full inbox and a text over 8 KiB. The caller decides when a note may be written (the buffer is clean); this layer only reads the file on disk.

## Risks and limits

- **0.5.x and version 2.** While any work-tree note exists, 0.5.x shows an empty inbox and writes nothing. It is the cost of a version bump that protects the notes; it lasts until the last one is sent or deleted. The release note says so.
- **The wording of "In the file".** The issue writes it in Spanish; every string in the tray is English, so it is "In the file".
- **Line endings and splitting.** Lines are split at `"\n"`, as the editor's change model does, so a `"\r"` or U+2028 is part of a line. A CRLF file keeps `\r` at the end of each anchor text, consistently between writing and finding.
- **SHA-256 repositories.** The hash is the repository's; the cache only compares hashes for equality, so it works with either.
- **A mark is by line number.** It goes on the new-side line whose number is the note's **located** last line (where the file has it now, not the stored number). A work-tree note on a line that is outside every hunk of the diff shown has no mark there.
- **Many noted files.** The refresh hashes the unchanged noted files each time (one `hash-object` over a few paths) and reads those whose hash changed, bounded by the inbox's 200 notes and `maximumFileBytes` each.
