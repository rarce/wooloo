# Git and file editing research

## Implementation update

The first version now includes a right Files / Changes sidebar, document and diff tabs beside terminal tabs, a native UTF-8 editor, and a colored unified-diff viewer. Local Spaces use filesystem and Git processes. Saved Herdr SSH profiles are discoverable in the sidebar; selecting one obtains its remote Herdr snapshot and runs bounded, non-interactive SSH commands against the same target for file and Git access. Files are keyed by machine, session, Space and root. There are no saved SSH profiles on this development machine, so the remote path is implemented but has not been tested against a live remote host.

Library review: [CodeEditSourceEditor](https://github.com/CodeEditApp/CodeEditSourceEditor) is an MIT SwiftUI editor package, but its README calls it a work in progress and its manifest brings several packages and language parser binaries. [CodeEditTextView](https://github.com/CodeEditApp/CodeEditTextView) is smaller and MIT, but lacks syntax highlighting and still has dependencies. [lite-edit](https://github.com/arietan/lite-edit) is a maintained MIT application built with AppKit `NSTextView`, not an embeddable library. The current UI uses SwiftUI's native `TextEditor` (backed by AppKit text editing) and a small read-only diff view; these meet the simple-editing scope without new dependencies.

## Explorer synchronization

The visible `WorkspaceBrowserView` owns a cancellable monitoring task for its location.
Local Spaces use one recursive FSEvents stream for the Space root, the actual Git directory,
and the common Git directory of linked worktrees. Paths use POSIX `realpath`, because
Foundation can normalize `/private/tmp` to `/tmp` while FSEvents reports `/private/tmp`.
Git lock files, objects, logs, and changes beneath collapsed ignored folders are filtered.
Events requiring a rescan bypass those filters. Read-only Git batches disable optional locks
so `git status` cannot rewrite the index and cause repeated refreshes.

Changes share a bounded 300 ms batching window. The explorer runs one listing load at a
time and coalesces requests arriving during that load into a follow-up. A location generation
rejects results from a previous Space, including an A → B → A switch. Listing completion
updates Files and Changes through `listingVersion`. The Git bar, Branches, Worktrees and the list
of Spaces follow their own state, one per worktree ([space-git-state.md](space-git-state.md)).
Caches are invalidated per location; stale in-flight results cannot repopulate them.
Reloading keeps the selected row and expanded folders. Automatic loads wait while an inline
name field is open and resume when it closes.

SSH Spaces poll every 3 seconds while the browser is visible and the app is active, using the
existing shared refresh batch. Local Spaces fall back to the same interval if their event stream
cannot start. Activation reconciles changes, and hiding the browser or changing its location
stops the old stream and pending refresh. SSH polling is covered with an injected listing
reader and the existing local SSH-command fixture, rather than a live remote host.

References: [Zed worktree scanner](https://github.com/zed-industries/zed/blob/main/crates/worktree/src/worktree.rs),
[VS Code explorer](https://github.com/microsoft/vscode/blob/main/src/vs/workbench/contrib/files/browser/explorerService.ts),
[VS Code Git watchers](https://github.com/microsoft/vscode/blob/main/extensions/git/src/repository.ts), and
[Apple FSEvents guide](https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/FSEvents_ProgGuide/UsingtheFSEventsFramework/UsingtheFSEventsFramework.html).

## Original API boundary research

wooloo connects one named **local** Herdr session through Unix sockets. It has no machine identity or remote workspace selector. Herdr's JSON `session.snapshot` supplies workspace, tab and pane IDs, plus `workspace.worktree.checkout_path` when a Space is a worktree and `pane.cwd` for ordinary panes. It does not expose Git file status, diffs, directory listings, file contents or file writes. `pane.read` returns terminal screen content, not a file. Herdr's `--machine` CLI forwards API commands over its saved SSH bridge, which likewise has no file API.

Herdr's `machine list --json` is the supported way to discover saved SSH profiles. Each row contains `id`, `label`, `target`, `session`, `enabled` and `selected`. A profile targets one remote session. On this development machine the list is empty, so remote behavior cannot yet be checked against a live host.

## Proposed first version

1. Introduce a Space identity containing session, machine ID (Local or saved profile ID), and workspace ID. Herdr IDs can repeat across machines. Show a machine selector and obtain remote snapshots with `herdr --machine <id> api snapshot` until wooloo has a persistent remote client connection. Keep the existing local terminal path as it is during this stage.
2. Resolve a Space root from `worktree.checkout_path`; otherwise use the selected pane's stable `cwd`, falling back to another pane in that Space. Avoid `foreground_cwd` as the root because an agent can change its foreground process directory. Resolve the root again when the selected Space changes.
3. Use one file service interface for Local and SSH: list files, read a text file with a version token, save only if that version still matches, and run Git status/diff. Return paths relative to the Space root to the UI.
4. Add a compact Files / Changes panel. Changes lists staged, modified and untracked files. Selecting a tracked change shows unstaged and staged diffs; selecting a file opens a simple monospaced text editor. Open untracked files directly. Save with Command-S and show dirty and external-change states.

For Local, use `Process` with Git argument arrays, not shell command strings. `git -C <root> status --porcelain=v1 -z --untracked-files=all` provides machine-readable changes, including names with whitespace; a parser must handle renames with two NUL-terminated names. Use `git diff --no-ext-diff --no-textconv -- <path>` and `git diff --cached --no-ext-diff --no-textconv -- <path>` for the two diff sections. A Space outside a Git repository can still show Files; Changes should explain that no repository was found.

For SSH, reuse the **saved Herdr profile's OpenSSH target**, not a second host configuration. Herdr's bridge only transports its API, so Git and file operations need a separate non-interactive SSH transport. Pass file content over stdin and return data on stdout. Keep remote commands fixed and quote every root/path argument for the remote shell; never interpolate file contents. Support Herdr's SSH host aliases and `ssh://user@host:port` form. Remote Git and file operations should be isolated from the terminal's Herdr socket and should time out independently.

## File safety and limits

- Resolve the canonical Space root and candidate path before access; reject paths that escape the root through `..` or symlinks. Never accept an absolute path supplied by a UI row as authority.
- Start with UTF-8 text only, a bounded file size, and a bounded diff size. Detect binary files and show a clear read-only message.
- Read a version token with the file. Before save, re-read the version and refuse to overwrite if the file changed. Write to a temporary sibling and rename it into place.
- Use `BatchMode=yes` and a connection timeout for SSH so the app does not hang on an authentication prompt. Surface host-key or authentication failures as errors; do not silently fall back to another machine.
- Keep any open editor tied to machine ID, session, Space ID and relative path. Switching Spaces must not redirect an unsaved editor to a same-named path elsewhere.

## Verification gates

Use a temporary local Git repository with staged, unstaged, untracked, renamed and whitespace-containing paths. Verify file save, external-change refusal, symlink escape refusal, binary/size handling and a non-Git Space. For SSH, use a saved **test** machine profile and a disposable remote repository; this environment currently has no saved SSH machines. Do not use or alter the default Herdr session.

Sources: [Herdr Socket API](https://herdr.dev/docs/socket-api/), [Connecting machines](https://herdr.dev/docs/connecting-machines/), and the installed Herdr 0.9.1 schema and CLI source.

## Save conflict checks

Local and SSH saves check the opened content version, stage the full replacement in the
same directory, then resolve the requested path again and check its content version before
renaming. An edit, deletion, or symlink retarget during staging aborts the save and removes
the temporary file. A replacement inode with identical contents at the same resolved path
is accepted: document versions identify contents, not file identity.

This is optimistic conflict detection, not atomic compare-and-swap. An uncooperative writer
can still change the destination between the last check and rename; advisory locks cannot
prevent that. The editor keeps an unsuccessful save dirty, with its normal recovery backups.
No separate recovery copy of external disk contents is created by this check. Avoid claiming
that concurrent external writes can never be overwritten.

The regression tests inject edits after local staging and after the SSH upload finishes,
without relying on timing. SSH tests execute the production shell command through a local
fake SSH executable; they do not cover a live remote filesystem or network interruption.

## Implementation map

`WorkspaceFiles` remains the common API for callers. Its implementation is divided by responsibility:

- `WorkspaceFiles.swift`: shared models, limits, document reads/saves and disk versions, path validation, and explorer mutations.
- `WorkspaceFiles+Transport.swift`: Herdr machine commands, process execution, SSH connections, blocking-work adapters, and process logging.
- `WorkspaceFiles+Git.swift`: repository queries and mutations, diffs, Git-backed listings, batch execution, and shared refresh caches.
- `WorkspaceFiles+Listing.swift`: directory traversal, non-Git listings, and symbolic-link metadata.

Git-backed listings stay beside repository refreshes because the explorer, Git bar, and repository
panel share one SSH batch and its cache. File-version caches, refresh caches, and transport state
remain private to their implementation files. Only helpers used across those boundaries have
module visibility; callers continue to use the existing `WorkspaceFiles` methods.

## Staging and discarding lines

`HunkSelection.apply` (Foundation only) is the one function behind stage, unstage and discard of hunks
and lines: it takes the file's bytes, the patch's hunks and the chosen changed lines, and walks the
hunks with positions in the base, comparing every line it consumes with the patch's own bytes. A
difference means the file moved since the patch: nothing is written. `WorkspaceFiles+GitStaging.swift`
runs it against the right base:

- **Stage and unstage** write the index directly (`hash-object -w --stdin --no-filters`, then
  `update-index --cacheinfo`), never the work tree, in one script per call. The patch must be the
  Unstaged one (index to work tree) for stage and the Staged one (HEAD to index) for unstage; its
  `index <old>..<new>` line (`--full-index` is pinned) must name the blobs `stagingBase` read.
- **Discard** reads the work tree file's clean form, applies the reverse selection in the app, and
  writes `cat-file --filters` output (smudge, `eol`, `ident`) into a temporary file next to the
  destination with the destination's permissions, then checks the file's raw hash again right before
  the `mv`. A whole-file discard is not a line action (Trash and undo belong to the review view).
- **The index is written under its own lock.** `update-index` has no compare-and-swap, so stage and
  unstage take `index.lock` themselves (exclusive create), check the entry and the work tree file, copy
  the index into the lock, let `update-index` change the copy through `GIT_INDEX_FILE` and rename it
  over the index: no other Git writer can change the entry between the check and the write, and a
  lock held by someone else is retried with every check repeated, so an entry another process staged
  while this one waited stops the action. A first version checked and then let `update-index` take the
  lock, and a loaded CI machine showed the gap of one process start in which another writer's entry
  was overwritten. The copy keeps the index's modification time (`cp -p`), so racily clean entries stay detectable, and the lock is let go before each verdict is printed and on HUP, INT, TERM and PIPE. A script killed without a chance to clean up (SIGKILL) leaves `index.lock`, like any killed Git.
- **The work tree has no lock.** A discard's write between its final hash check and the `mv` is
  lost; that window is one process start long.
- **Not offered by line**: unmerged, symlink, gitlink, skip-worktree and sparse paths, Git LFS files,
  untracked paths (stage the whole file first), binary and non-UTF-8 files, patches cut by the output
  limit and mode-only changes. Lines of a change that also changes the mode keep the entry's old mode.
- Every script runs from `git rev-parse --show-toplevel`, because a Space root can be a subfolder and
  patch paths are repository-relative.

## Gradual concurrency checking

The app remains in Swift 5 language mode. CI's existing test build sets
`SWIFT_STRICT_CONCURRENCY=complete` and saves the complete output to the
`wooloo-concurrency-log` artifact. `scripts/concurrency_audit.py` summarizes distinct
repository diagnostics and rejects every warning or error in the explicitly migrated
files: `wooloo/BlockingWork.swift`, `wooloo/RemoteAccessLineBuffer.swift`,
`wooloo/RemoteAccess.swift`, and `wooloo/HerdrRemoteBridge.swift`. Other files' warnings remain visible in
the log and summary; the gate does not certify them as concurrency-safe. Ordinary
local builds keep their existing settings so that unfinished migration warnings do
not obscure daily development.

The audit requires the complete-mode build-setting confirmation, a successful test
completion marker, compile commands of the app that all have the strict flag, and a
compile record that names each migrated file: its own in a per-file build, or the
module's in a whole-module one. A file list passed to the compiler is not a record. CI caches package
sources only, not app build products. When running this audit locally, use a fresh
DerivedData directory (or clean app build products) so an incremental no-op build
cannot masquerade as a checked migration. A missing or truncated log fails the audit.
The test step retains `pipefail`, so logging cannot turn an xcodebuild failure into
success. Add paths to `MIGRATED` only after their complete-mode diagnostics are fixed.

`BlockingWork` now owns its machine registry and limiter state in typed
`OSAllocatedUnfairLock` values. The limiter uses checked `Sendable`; count, waiter
continuations, and IDs are only accessed through its lock. Admission and cancellation
select the continuation under the lock and resume it after unlocking. Tests cover
FIFO, both ordered cancellation/release outcomes, concurrent cancellation/release,
and conservation of exactly one available slot after those transitions. This does
not change the established behavior that cancellation does not interrupt work that
already started.

`RemoteAccessLineBuffer` also uses checked `Sendable` with typed lock-protected state.
Its EOF transition is terminal: an append concurrent with `finish()` either contributes
before EOF or returns no lines after it. Exactly one `finish()` returns the remaining
tail (or an empty array); later calls return nil. UTF-8 bytes stay buffered across read
boundaries until a newline or EOF, preserving empty lines and literal carriage returns.
Dedicated tests cover these rules and concurrent appends/EOF.

`RemoteAccess.swift` is also checked in complete mode. Its token store is `Sendable`
with main-actor-isolated closures, matching every existing credential access; tokens
still stay in Keychain and the child process's environment. Process callbacks capture
the model weakly at each dispatch boundary and continue delivering output and exit
notifications through the main queue, with generation checks rejecting obsolete
processes. The DNS-check default is a contextually `@Sendable` closure. Tests cover
output before exit, trailing output without a newline, inherited pipes, token handling,
and stopping during the SSH check. These compiler checks
do not prove all callback schedules safe; the existing ordering and generation rules
remain necessary.

`HerdrRemoteBridge` uses checked `Sendable` with a typed lock holding listener, child,
stopped, and diagnostic state. Synchronous listener setup, accepts, process registration,
and teardown run on its lifecycle queue. A quick process exit queues removal after
registration; teardown atomically detaches the resource snapshot before cancelling
listeners, shutting down child sockets, or terminating processes outside the lock.
The listener cancellation handler retains sole ownership of its descriptor close.
Concurrent `stop()` calls remain idempotent, and calls already on the lifecycle queue
use the reentrant path instead of synchronously dispatching to the same queue.

## Reading a diff: steps, titles and ignoring whitespace

The review diff reads three ways beyond the plain patch (`diff-reading` spec, `DiffExpansion+Steps.swift`,
`HunkHeaderFormatter.swift`, `DiffOptions.swift`).

- **Context in steps.** A gap of unchanged lines opens 20 lines at a time from either end (`up` above the
  next hunk, `down` below the previous one), a file opens whole, and any of it folds back to the default rows.
  A gap that ends up fully shown is stored as such so it stays open if the gap later grows; the gap after
  the last hunk, which no hunk names, survives a refresh only while the file's last hunk keeps its id.
- **Titles.** "Lines 4–10 · func greet" names the new side, the old side for a pure deletion, and what git
  printed after the closing `@@`, cleaned (controls to a space, format characters shown as `\u{202E}`, cut to
  60 Characters). A hunk whose numbers cannot be right keeps git's raw header, which is also the tooltip.
- **Ignoring whitespace (`-w`)** is off by default. What it hides is counted from two numstat runs, plain
  and with `-w`, as the difference of additions per file: every hidden change is one old line and one new
  line that git matched while ignoring whitespace, so additions and deletions fall by the same count, and no
  patch has to be read. A file whose only change is its line endings (CRLF to LF) disappears from the `-w`
  numstat and counts as whitespace-only.
- **Why a `-w` patch is marked.** Under `-w` git prints, for a line that differs only in whitespace, the
  new side's text as context (`  b` becomes `b`: the hunk shows ` b`). The `index` line still names the same
  blobs, so the staging core's checks pass for stage only when such a line happens to fall in context, and
  for unstage and discard (which read the new side) they pass always. `WorkspaceFiles.patchText(_:options:)`
  therefore writes `wooloo-note: ignores-whitespace` into each file's header of a patch made with `-w`
  (the rules of the not-UTF-8 mark), and the staging actions refuse a file that has it.
