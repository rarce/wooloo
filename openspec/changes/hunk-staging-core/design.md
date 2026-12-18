## Context

Issue 2a (#389) of epic #385, decisions D2, D3 and D4 of the epic body. #386 already gives the model what this core needs: `DiffHunk.raw` and `DiffLine.rawRange` (the patch's own bytes), `DiffLine.missingNewline`, `DiffFile.isLossless`, `DiffHunkID` and `DiffLineID.hunkLine(_, ordinal:)`. #386 also reserved the two stub files this change fills. Nothing here touches a view: #392 maps selections to these calls, handles undo and confirmations, and #390 supplies the scope and the versions.

`HunkSelection.swift` is Foundation-only and is the only file with the byte rules, so it compiles and tests on a host without Xcode. `WorkspaceFiles+GitStaging.swift` owns every Git and shell interaction.

## Decisions

### 1. One pure function for the three actions (D2)

```swift
enum HunkSelection {
    enum Direction { case forward, reverse }
    /// Why a selection cannot be applied.
    enum Failure: Error, Equatable { case baseDiffers(hunk: Int, line: Int), splitsFinalNewline, hunkOutOfOrder, nothingSelected }
    static func apply(base: Data, hunks: [DiffHunk], chosen: Set<DiffLineID>, direction: Direction) throws -> Data
    static func changedLines(of hunk: DiffHunk) -> Set<DiffLineID>   // a whole hunk
}
```

`base` is the side of the patch that exists on disk, and `hunks` are the hunks of one file's patch, in order. Rows of `chosen` that are context, or belong to no hunk of `hunks`, are ignored.

| Action | `base` | Patch | `direction` | Result is |
|---|---|---|---|---|
| stage | index blob (old side) | index → work tree | forward | new index blob |
| unstage | index blob (new side) | HEAD → index | reverse | new index blob |
| discard | work tree, clean form (new side) | index → work tree | reverse | new work tree content, before smudging |

**Forward**: copy base bytes up to each hunk (`oldFirst - 1`), then walk the hunk's lines. Context: emit the base line. `-`: chosen → drop the base line; not chosen → emit it as context. `+`: chosen → emit its bytes; not chosen → nothing.
**Reverse** is the same walk with `+` and `-` swapped and with `newFirst` as the position: `+` chosen → drop the base line, not chosen → context; `-` chosen → emit its bytes, not chosen → nothing. Hunks not in `chosen` are copied through unchanged, so positions need no offset arithmetic: every position is a position in `base`.

Every base line the walk consumes (context, and the line a `-` or reverse `+` names) is compared with the patch line's bytes. A difference throws `baseDiffers`: the file moved since the patch was made, and nothing is written. Positions use the model's `oldFirst`/`newFirst`, so an empty side (`-0,0`) is placed after its line.

**Bytes.** A patch line's content is its `rawRange` bytes without the one-character prefix. When `missingNewline` is set the diff's own trailing LF is not part of the file and is dropped; otherwise the terminator (LF or CRLF) is part of the content and is emitted as it was. Nothing is decoded or re-encoded, so CR, a BOM and any byte survive. Lines past the last hunk are copied from `base`, so a file keeps its final-newline state unless the selection changes it.

**Final newline.** If the walk emits a line that has no terminator (only the last line of a file can lack one) and then emits anything else, it throws `splitsFinalNewline`: selecting an added line below a last line without a newline, without selecting that line's `-`/`+` pair, would glue two lines. A whole hunk always includes the pair. The refusal message says to select the last line together with what follows it.

**Nothing chosen** throws `nothingSelected` so a caller never writes an unchanged blob as if it had acted.

Vectors (each a test, in unified and reverse form): a `+` not chosen is omitted; a `-` not chosen stays as context; a chosen `-` and `+` pair; a hunk with `-0,0` and with `+0,0`; CRLF files; a BOM; a file with no final newline, with the pair chosen and with only the `+` (refused); two hunks of which one is chosen; a base that differs by one byte in context (refused); chosen ids of another hunk and of context lines (ignored); identical result for "all chosen forward on index→work tree" and the work tree; and for every vector `apply(forward)` followed by the reverse of the same patch on its result returns the base (round trip).

### 2. What a patch was made from: `StagingBase` (D3)

```swift
struct StagingBase: Equatable, Sendable {
    var path: String
    var entry: IndexEntry?          // mode, blob id, stage, skip-worktree; nil when the path is not in the index
    var indexContent: Data?         // the blob's bytes; nil when there is no entry
    var workTreeHash: String?       // the clean hash of the work tree file (`hash-object -- <path>`); nil when it is absent
    var workTreeMode: WorkTreeMode  // regular, executable, symlink, gitlink, absent
    var refusal: GitStagingRefusal? // why hunk-level actions are not offered for this path, if so
}
static func stagingBase(for path: String, at location: WorkspaceFileLocation) throws -> StagingBase
```

One round trip (`ls-files -s -z`, `ls-files -t`/`--sparse` info, `cat-file blob`, `hash-object`, a `test -L/-x` for the work tree). #390's review model asks for it **before** it runs the diff and keeps it with the patch, so a file that changes between the two makes the check below fail and never the other way round. The content is limited to 8 MB (the patch limit of #386 is smaller): a bigger file is refused as "too large for line actions".

### 3. Stage and unstage in the index's space (D3)

```swift
static func stage(_ selection: LineSelection, base: StagingBase, at: WorkspaceFileLocation) throws -> StagingResult
static func unstage(_ selection: LineSelection, base: StagingBase, at: WorkspaceFileLocation) throws -> StagingResult
```

`LineSelection` is `{ file: DiffFile, chosen: Set<DiffLineID> }`. The function checks the refusals of 5 against `base`, runs `HunkSelection.apply` in the app (so a refused or stale patch costs no round trip), then runs **one script** with the new bytes on stdin:

1. `git ls-files -s -z -- ":(literal)./<path>"`: the entry must still be the one `base` read (same blob id, mode and stage); if not, print `index-changed` and stop.
2. For stage only: the work tree file's clean hash must be `base.workTreeHash`; else `worktree-changed`. (A stage that wrote bytes the person has since edited away would silently lose their edit from the index; unstage does not read the work tree.)
3. `git hash-object -w --stdin --no-filters` with the new content on stdin. `--no-filters` because the patch and `base` are already in the clean form: a second clean filter or an `autocrlf` conversion here would change CRLF content.
4. `git update-index --cacheinfo <mode>,<sha>,<path>`, with `--add` when `base.entry` is nil (an untracked file or a new one) and `--force-remove -- <path>` instead when the result is an absent entry.

   - **Mode.** An existing entry keeps its mode. A new entry gets 100755 only when the work tree file is executable and `core.fileMode` is not false; otherwise 100644.
   - **Absent entry.** Stage: the patch deletes the file (`newPath == nil`) and every line is chosen, so the result is empty. Unstage: the patch adds the file (`oldPath == nil`) and the result is empty. Otherwise an empty result is a legitimate empty file and is written as such.
   - **intent-to-add.** An entry added with `git add -N` has the empty blob and the intent flag. Staging lines replaces it with a normal entry, so it loses the mark; this is documented and tested, as the epic says. Unstaging back to empty re-adds nothing.
5. `index.lock`: if `update-index` fails because the lock is held (exit status 128 and `index.lock` in its error), the script waits and retries up to 3 times, 0.2 s, 0.5 s and 1 s, inside the same SSH session; if it is still held it prints `busy`. The app then throws "Git is busy (another git process, maybe an agent). Try again in a moment."

The script prints one verdict (`ok <new blob id>`, `index-changed`, `worktree-changed`, `busy`) and exits 0; any other failure exits non-zero and reaches the app as Git's own message. The check in step 1 and the write in step 4 are not atomic: another process can still write the index between them, and `update-index` has no compare-and-swap. This window is documented, short (one process start), and bounded by the lock: the other writer must be holding `index.lock` to write, and `update-index` then waits and retries or reports `busy`.

`StagingResult` carries what #392's undo needs: the previous entry (`mode`, `blob id` or absent) for index actions, and the previous content (up to 1 MB) for discard. The core does not undo.

### 4. Discard: clean → selected → smudge (D4)

Two scripts and two round trips, because the selection runs in the app.

**Script 1** (`discardBase`): refuses when the path is unmerged, a symlink, a gitlink or skip-worktree (5); prints the work tree file's clean content (`git hash-object -w -- <path>` for its blob id, then `git cat-file blob <id>`), its **raw** hash (`git hash-object --no-filters -- <path>`), whether it exists, and its permission bits as an octal number read with a portable `ls -ld` parse, no GNU-only `stat`. The clean content is the base of `apply(.reverse)`. The returned raw hash is the version token.

The app checks that the clean hash equals `base.workTreeHash` (the patch was made from this content), runs `apply(base: clean, hunks, chosen, .reverse)`, and refuses with `useFileAction` if the result is empty (that is a whole-file discard: the Trash and its undo are #392's, through the existing `discard` and `trash`).

**Script 2** gets the new clean content on stdin and the token as an argument:

1. `git hash-object -w --stdin --no-filters` gives the new blob (the object is kept so the undo can use it).
2. `git cat-file --filters --path=<path> <blob>` writes the **work tree form** (smudge, `eol`, `ident`, `autocrlf`) into a temporary file made with `mktemp` in the destination's directory.
3. If the destination exists, `cp -p` first gives the temporary file its owner and mode, then the content is written over it, so the permissions are the destination's. If it does not exist (a deleted file being restored) the mode comes from the index entry.
4. **The token check**: `git hash-object --no-filters -- <path>` must equal the token, else the temporary file is removed and the script prints `worktree-changed`. It is the last step before the move.
5. `mv` the temporary file over the destination. Same directory, so the rename is atomic.

The check and the `mv` are not one atomic step: a write between them is lost. This is the same window the epic accepts, and it is much shorter than the one between the diff and the click. Both scripts are `sh`-portable (macOS `sh` and Linux) and quote every path with `WorkspaceFiles.quote`.

Out of this core, by design: refusing when an editor tab has unsaved changes in the file, reloading a clean tab, sending a whole new or untracked file to the Trash, the undo manager and its 1 MB limit, and confirmation rules: they need the document store and the review view (#392).

### 5. Refusals (D2, D3, D4)

`GitStagingRefusal` is a value with a reason string for the file header or the disabled action; `stagingBase` fills it and the actions check it again.

| Condition | Where it comes from | Hunk and line actions | Reason shown |
|---|---|---|---|
| Unmerged (index stage > 0) | `ls-files -s` | refused | "Resolve the conflict first" |
| Symlink (120000) in the index or the work tree | mode or `test -L` | refused | "Symlinks change as a whole" |
| Gitlink (160000) | mode | refused | "Submodules change as a whole" |
| `skip-worktree` or outside the sparse checkout | `ls-files -t` / `--sparse` | refused | "Not checked out here (sparse checkout)" |
| Binary file | the patch (`Binary files …`) | refused | "Binary file" |
| Not UTF-8 | `DiffFile.isLossless == false` | refused | the model's own note |
| Patch cut at the output limit | the caller says it was truncated | refused | "The diff is too large to change by hand" |
| Mode-only change | patch with no hunks | refused | "Only the whole file can change mode" |
| Empty result on discard | `apply` | refused | "Discard the whole file instead" |
| Index or work tree changed since the diff | tokens | refused | "The file changed on disk: refresh the diff" |
| `index.lock` held after 3 retries | `update-index` | refused | "Git is busy (another git process, maybe an agent)" |
| Whitespace-ignoring or other lossy diff options | `DiffOptions.allowsHunkActions` | refused by the caller | the options' own reason |
| Rename | `originalPath != nil` | allowed for content hunks of the new path; the rename itself stays at file level | none |
| intent-to-add entry | index flag | allowed; the mark is dropped | none |

All refusals are values or thrown `GitStagingError`s with those texts; none is a silent no-op.

### 6. Transport and caches

- Everything runs through `WorkspaceFiles.blocking(at:)`, off the main thread, local or SSH (`WorkspaceFiles.shell` runs the same text both ways). `WorkspaceFiles.shell` gets an additive `input: Data? = nil` parameter, passed to `run` and to `ssh`, which already take it; no other caller changes.
- Round trips over SSH: `stagingBase` one, `stage` one, `unstage` one, `discard` two.
- `SharedLoads` and the recent-results cache are invalidated (`forgetRecentResults(at:)`) after every call that wrote, including a refused one that had already started writing, and not by `stagingBase`.
- The scripts use `GIT_OPTIONAL_LOCKS=0` for their reads, as every read of #386 does; the writes obviously take the lock.

## Risks and open points

- **The non-atomic windows** of 3 and 4 are inherent: Git has no compare-and-swap for the index and the work tree. They are documented. A test cannot make the window between the check and the write deterministic, so the tests cover the stale case that matters (the file changed after `stagingBase`, so the token fails) and the Mac check repeats it with a real agent writing during a stage.
- **`ls -ld` parsing for permissions** is the one non-Git portability risk; a test runs it against a file with mode 0755 and 0644 and one with an ACL marker (`+`) in the listing.
- **`cat-file --filters --path`** applies `.gitattributes` from the work tree and the index: for a repository with an unusual `core.attributesFile` the result is what Git would check out, which is the right answer.
- **Filters with side effects.** A configured `filter.<name>.smudge` is executed by `cat-file --filters`. That is what `git checkout` does with the same configuration, so it adds no new trust, but it is why the sandbox tests use a fake filter script inside the repository.
- **Very large files** are refused rather than streamed (8 MB), keeping the base in memory in both the app and the script's output.
