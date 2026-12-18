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

**Scopes (stated in the API of 3 and 4).** `stage` and `discard` take the **Unstaged** patch of the file (index → work tree); `unstage` takes the **Staged** one (HEAD → index). The All and Branch scopes have no action here. A caller that passes a patch of another scope is caught by the `index` line check of 2.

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

`HunkSelection.indexLine(of headerRaw: Data) -> (old: String, new: String)?` (pure, tested) reads `index <old>..<new>` from a file's `headerRaw`; it is Foundation-only so it lives here and the checks that use it are in 2.

Vectors (each a test, in unified and reverse form): a `+` not chosen is omitted; a `-` not chosen stays as context; a chosen `-` and `+` pair; a hunk with `-0,0` and with `+0,0`; CRLF files; a BOM; a file with no final newline, with the pair chosen and with only the `+` (refused); two hunks of which one is chosen; a base that differs by one byte in context (refused); chosen ids of another hunk and of context lines (ignored); identical result for "all chosen forward on index→work tree" and the work tree; and for every vector `apply(forward)` followed by the reverse of the same patch on its result returns the base (round trip).

### 2. What a patch was made from: `StagingBase` (D3)

```swift
struct StagingBase: Equatable, Sendable {
    var path: String                // repository-relative, as in the patch
    var entry: IndexEntry?          // mode, blob id, stage, skip-worktree, intent-to-add; nil when the path is not in the index
    var indexContent: Data?         // the blob's bytes; nil when there is no entry
    var workTreeHash: String?       // the clean hash of the work tree file (`hash-object -- <path>`); nil when it is absent
    var workTreeMode: WorkTreeMode  // regular, executable, symlink, gitlink, absent
    var refusal: GitStagingRefusal? // why hunk-level actions are not offered for this path, if so
}
static func stagingBase(for path: String, at location: WorkspaceFileLocation) throws -> StagingBase
```

One round trip (`ls-files -s -z`, `ls-files -t` for the `S` skip-worktree tag, `status --porcelain=v2` for intent-to-add, `check-attr filter`, `cat-file blob`, `hash-object`, and `test -L` for the work tree). #390's review model asks for it **before** it runs the diff and keeps it with the patch. The content is limited to 8 MB: a bigger file is refused as "too large for line actions".

**The patch is checked against the base by its `index` line (M4).** #386's pin helper adds `--full-index` to every repository diff (a one-word change made in this PR after merging the epic, with the #386 tests that assert header bytes adjusted), so the header reads `index <old 40 hex>..<new 40 hex> [mode]`. `HunkSelection.indexLine` reads it from `DiffFile.headerRaw`. Then:

- **stage and discard** (Unstaged patch): `old` must equal `base.entry.blob`, or be all zeros when `base.entry.intentToAdd` (for an intent-to-add entry `git diff --full-index` prints `index 0000…..<blob>` while `ls-files -s` shows the empty blob `e69de29…`; its base content is empty and its hunk is `-0,0`). `new` must equal `base.workTreeHash`, or be all zeros only when the work tree file is absent (a deleted file); `--full-index` hashes the work tree side even for a file that is only stat-dirty;
- **unstage** (Staged patch): `new` must equal `base.entry.blob`.

A mismatch, or a header with no `index` line, throws `baseDiffers`. This catches a patch of the wrong scope, and a patch made before the file changed even when the lines happen to match, before the byte comparison of 1 runs.

**Path space (M2).** A Space root can be a subdirectory of its repository, and a patch names files relative to the repository top. Every staging script therefore starts with `top=$(git rev-parse --show-toplevel) && cd "$top"`, so every Git command and every file operation uses the repository-relative path as the patch has it. Pathspecs are `:(top,literal)<path>`. `stagingBase` works the same way, so `base.path` is always the patch's path.

### 3. Stage and unstage in the index's space (D3)

```swift
static func stage(_ selection: LineSelection, base: StagingBase, at: WorkspaceFileLocation) throws -> StagingResult    // Unstaged patch
static func unstage(_ selection: LineSelection, base: StagingBase, at: WorkspaceFileLocation) throws -> StagingResult  // Staged patch
```

`LineSelection` is `{ file: DiffFile, chosen: Set<DiffLineID>, patchWasCut: Bool }`; the caller sets `patchWasCut` when the diff reached its output limit. The function checks the refusals of 5 and the `index` line of 2 against `base`, runs `HunkSelection.apply` in the app (so a refused or stale patch costs no round trip), then runs **one script** with the new bytes on stdin. The script is a loop of at most 4 attempts (the first and three retries):

1. **Check the entry.** `git ls-files -s -z -- ":(top,literal)<path>"` must still show the entry `base` read (same blob id, mode and stage); if not, print `index-changed` and stop.
2. **Check the work tree (stage only).** The clean hash of the work tree file must be `base.workTreeHash`; else print `worktree-changed` and stop. (A stage that wrote bytes the person has since edited away would silently lose that edit from the index; unstage does not read the work tree.)
3. **Write the blob.** `git hash-object -w --stdin --no-filters` with the new content on stdin, **once before the loop** (stdin can be read once; later attempts reuse its id, and a refused action leaves only an unreferenced loose object). `--no-filters` because the patch and `base` are already in the clean form: a second clean filter or an `autocrlf` conversion here would change CRLF content.
4. **Take the lock and set the entry.** The script takes `index.lock` itself, the way Git does: it creates the file with `set -C` (exclusive create), so while it holds it no other Git process can write the index. **Under the lock** it repeats the checks of 1 and 2, copies the index into the lock, runs `update-index --cacheinfo <mode>,<sha>,<path>` (or `--force-remove -- <path>` when the result is an absent entry) on that copy with `GIT_INDEX_FILE`, and renames the copy over the index. The copy is made with `cp -p` so it keeps the index's modification time: Git decides which entries are racily clean (modified in the second the index was written) from that time, and a copy stamped now would hide them from `status` and `commit`. The lock is released before each verdict is printed, and `trap` removes it on every exit and on HUP, INT, TERM and PIPE, because an `echo` into a dropped SSH connection raises SIGPIPE and a shell killed by it may not run its EXIT trap.
5. **`index.lock` held by someone else.** If the lock cannot be created because it exists, the script waits 0.2 s, 0.5 s and 1 s between attempts and tries again; every attempt checks under the lock, so a retry after another process released the lock with its own write finds a different entry and prints `index-changed`; it never overwrites what that process just staged. After the third retry it prints `busy`. A creation that fails while no lock exists is its holder letting go at that moment: the script tries again at once, and only two such failures in a row (a read-only `.git`, a missing folder) are an error, not `busy`. The delays are capped at 1 s, because a timeout sends SIGTERM and then SIGKILL two seconds later and a shell runs its trap only when the `sleep` it waits for ends. The delays are `WorkspaceFiles.stagingRetryDelays`.

   - **Mode.** The entry keeps its mode; stage and unstage never create a mode.
   - **Absent entry.** Stage: the patch deletes the file (`newPath == nil`) and every line is chosen, so the result is empty. Unstage: the patch adds the file (`oldPath == nil`) and the result is empty. Otherwise an empty result is a legitimate empty file and is written as such.
   - **No entry, unstage.** A hunk or line unstage of a path with no index entry (a staged deletion whose lines would come back) is refused with "Unstage the whole file instead": the entry would have to be created from HEAD's mode.
   - **Untracked files (M3).** A path with no index entry has no base content, so a hunk or line stage of it is refused with "Stage the whole file first". Staging the whole untracked file stays the existing file-level `stage` (`git add`), which applies the filters itself. No clean-content round trip is needed for this case. The same refusal covers a hunk or line discard of an untracked file: discarding it whole is the file-level discard and the Trash (#392).
   - **intent-to-add.** An entry added with `git add -N` has the empty blob and the intent flag; it is detected by `git status --porcelain=v2 -z --untracked-files=no -- :(top,literal)<path>` reporting `XY` as `.A` (`git ls-files -s` shows the same empty blob as a genuinely empty file, so it cannot tell them apart; porcelain v2 needs Git 2.11). Staging lines replaces it with a normal entry, so it loses the mark; this is documented and tested, as the epic says.

The script prints one verdict (`ok <new blob id>`, `index-changed`, `worktree-changed`, `busy`) and exits 0; any other failure exits non-zero and reaches the app as Git's own message. **What is and is not guaranteed.** `update-index` has no compare-and-swap, so the script is its own: it holds `index.lock` from the check to the rename, and no other Git writer can change the index in between. The first version checked, released, and let `update-index` take the lock, which left a gap of one process start in which another writer's entry was overwritten; macOS CI exposed it (a loaded machine widened the gap), and it is reproduced in tests by holding the lock for a second inside the script and by an `update-index` that sleeps. What remains is a process that does not take `index.lock` (it writes the index without it, as no Git command does), and a script that is killed without a chance to clean up (`SIGKILL`, a lost machine): it leaves `index.lock` behind, as any killed Git does, and the person sees "Git is busy" until it is removed.

`StagingResult` carries what #392's undo needs: the previous entry (`mode`, `blob id` or absent) for index actions, and the previous content (up to 1 MB) for discard. The core does not undo.

### 4. Discard: clean → selected → smudge (D4)

```swift
static func discard(_ selection: LineSelection, base: StagingBase, at: WorkspaceFileLocation) throws -> StagingResult  // Unstaged patch
```

Two scripts and two round trips, because the selection runs in the app. Both begin with the same `top` step as 3.

**Script 1** (`discardBase`): refuses when the path is unmerged, a symlink, a gitlink or skip-worktree (5); otherwise prints, in this fixed order and then stops being a text stream:

```
raw-hash <hex or none>        # git hash-object --no-filters -- <path>; none when the file is absent
clean-hash <hex or none>      # git hash-object -w -- <path>
length <n>                    # byte count of the clean content (0 when absent)
<exactly n bytes of clean content>
--wooloo-end-<random 128-bit hex chosen by the app for this call>
<verdict lines>
```

The app reads the three fixed lines, takes exactly `n` bytes, and only then looks for the marker (which it generated and put in the script) and the verdict that follows, so file content can never be mistaken for a verdict, and a marker inside the content is ignored. The clean content is `git cat-file blob <clean-hash>`. No permission bits are read: script 2 gets the destination's mode with `cp -p`, and the index mode covers a restored file.

The app checks that `clean-hash` equals `base.workTreeHash` (the patch was made from this content) and the `index` line of 2, runs `apply(base: clean, hunks, chosen, .reverse)`, and refuses with `useFileAction` if the result is empty (that is a whole-file discard: the Trash and its undo are #392's, through the existing `discard` and `trash`).

**Script 2** gets the new clean content on stdin and `raw-hash` as an argument:

1. `git hash-object -w --stdin --no-filters` gives the new blob (the object is kept so the undo can use it).
2. **A restored file's directory.** If the destination does not exist (a deleted file being restored), `mkdir -p` its parent first: the directory may have gone with the file.
3. `git cat-file --filters --path=<path> <blob>` writes the **work tree form** (smudge, `eol`, `ident`, `autocrlf`) into a temporary file made with `mktemp` in the destination's directory.
4. If the destination exists, `cp -p` first gives the temporary file its owner and mode, then the content is written over it, so the permissions are the destination's. If it does not exist the mode comes from the index entry (`chmod 755` for 100755, else `chmod 644`).
5. **The token check**: `git hash-object --no-filters -- <path>` must equal the token (or the file must still be absent when the token was `none`), else the temporary file is removed and the script prints `worktree-changed`. It is the last step before the move.
6. `mv` the temporary file over the destination. Same directory, so the rename is atomic.

The check and the `mv` are not one atomic step: a write between them is lost. This is the same window the epic accepts, and it is much shorter than the one between the diff and the click. Both scripts are `sh`-portable (macOS `sh` and Linux) and quote every path with `WorkspaceFiles.quote`.

Out of this core, by design: refusing when an editor tab has unsaved changes in the file, reloading a clean tab, sending a whole new or untracked file to the Trash, the undo manager and its 1 MB limit, and confirmation rules: they need the document store and the review view (#392).

### 5. Refusals (D2, D3, D4)

`GitStagingRefusal` is a value with a reason string for the file header or the disabled action; `stagingBase` fills it and the actions check it again.

| Condition | Where it comes from | Hunk and line actions | Reason shown |
|---|---|---|---|
| Unmerged (index stage > 0) | `ls-files -s` | refused | "Resolve the conflict first" |
| Symlink (120000) in the index or the work tree | mode or `test -L` | refused | "Symlinks change as a whole" |
| Gitlink (160000) | mode | refused | "Submodules change as a whole" |
| Skip-worktree (includes sparse checkout) | the `S` tag of `ls-files -t`; no `--sparse` and no Git version probe | refused | "Not checked out here (sparse checkout)" |
| Stored with Git LFS | `git check-attr filter -- <path>` is `lfs`, read in the `stagingBase` trip | refused | "Stored with Git LFS" |
| Untracked path (no index entry) | `entry == nil` | refused for stage and for discard; whole-file stage stays the file action | "Stage the whole file first" |
| Binary file | the patch (`Binary files …`) | refused | "Binary file" |
| Not UTF-8 | `DiffFile.isLossless == false` | refused | the model's own note |
| Patch cut at the output limit | the caller says it was truncated | refused | "The diff is too large to change by hand" |
| Mode-only change | patch with no hunks and `old mode`/`new mode` notes | refused | "Only the whole file can change mode" |
| Empty file created or deleted | patch with no hunks and no mode notes | refused | "Only the whole file can change" |
| Clean filter fails | `hash-object` of the work tree file fails (any filter but LFS, which is refused first and never run) | refused | "Git's clean filter failed" |
| Read-only work tree file | `-w` is false (checked in both discard scripts: a rename would replace it without asking) | refused for discard | "The file is read-only" |
| Lines of a change that also changes the mode | the patch has `old mode`/`new mode` and hunks | allowed; the entry keeps its **old mode** and the mode change stays unstaged, so the review UI (#392) can say so | none |
| Empty result on discard | `apply` | refused | "Discard the whole file instead" |
| Patch of another scope, or made from other bytes | the `index` line against `base` | refused (`baseDiffers`) | "The file changed on disk: refresh the diff" |
| Index or work tree changed since the diff | `ls-files -s` and the hashes | refused | "The file changed on disk: refresh the diff" |
| `index.lock` held after 3 retries | `update-index` | refused | "Git is busy (another git process, maybe an agent)" |
| Whitespace-ignoring or other lossy diff options | `DiffOptions.allowsHunkActions` | refused by the caller | the options' own reason |
| Rename | `originalPath != nil` | allowed for content hunks of the new path; the rename itself stays at file level | none |
| intent-to-add entry | porcelain v2 `.A` | allowed; the mark is dropped | none |

All refusals are values or thrown `GitStagingError`s with those texts; none is a silent no-op.

### 6. Transport and caches

- Everything runs through `WorkspaceFiles.blocking(at:)`, off the main thread, local or SSH. The scripts do not use `WorkspaceFiles.shell`: they call `run` (local, `/bin/sh -c`) and `ssh` (remote, as one quoted `sh -c` argument, so the login shell does not matter) directly, which already take `input:`, so no shared function changes. Locally the script defines `git()` as the resolved Git (`localGit`, never the `/usr/bin/git` shim), as `gitBatch` does.
- Round trips over SSH: `stagingBase` one, `stage` one, `unstage` one, `discard` two.
- `SharedLoads` and the recent-results cache are invalidated (`forgetRecentResults(at:)`) after every call that wrote, including a refused one that had already started writing, and not by `stagingBase`.
- The scripts use `GIT_OPTIONAL_LOCKS=0` for their reads, as every read of #386 does; the writes obviously take the lock.

## Risks and open points

- **The index window is closed; the work tree's remains.** Stage and unstage hold the lock (3). Discard writes the work tree, which has no lock: the window between its final hash check and the `mv` is inherent and documented in 4. The tests cover what can be made deterministic: a file that changed after `stagingBase`, the lock held from the check to the write, and the lock-retry case. The Mac check repeats them with a real agent writing during a stage.
- **Lock tests.** `stagingWriteHold` (0 in the app) makes the script hold the lock for a second, and a probe thread waits for `index.lock` to appear and then tries `git add` of another file, which must fail. The lock-retry test holds the lock by creating `index.lock`, and releases it the way Git does: it writes the prepared index (a copy with the entry changed, made with `GIT_INDEX_FILE`) into `index.lock` and runs `mv index.lock index`. It sets `stagingRetryDelays` to 0.3 s each and acts after 0.1 s, so a loaded runner has margin.
- **`cat-file --filters --path`** needs Git 2.11 and applies `.gitattributes` from the work tree and the index: for a repository with an unusual `core.attributesFile` the result is what Git would check out, which is the right answer.
- **Filters with side effects.** A configured `filter.<name>.smudge` is executed by `cat-file --filters`. That is what `git checkout` does with the same configuration, so it adds no new trust, but it is why the sandbox tests use a fake filter script inside the repository.
- **`--full-index` in the pin helper** touches #386's `WorkspaceFiles+Diff.swift` and any test that asserts header bytes; it is one word, made after #386 is merged into this branch, and the diff of that commit is separate so the reviewer sees it alone.
- **Very large files** are refused rather than streamed (8 MB), keeping the base in memory in both the app and the script's output.
