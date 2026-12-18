## Why

Epic #385 (diff review, decisions D1–D13) turns the single-file diff tab into a review surface for agents' work: a continuous diff of a whole worktree, stage, unstage and discard by hunk or line with undo, notes back to the agent, and keyboard navigation. Issue #386 (1a) is the foundation the other issues build on, written so that the rest of the epic can proceed in parallel without editing the same files.

Today the diff model holds decoded `String`s: CR, a BOM and the `\ No newline at end of file` marker are lost, so a hunk cannot be turned back into the bytes of the file. Rows have no identity beyond their index in an array rebuilt on every render, a diff of a file that is not UTF-8 comes out empty without saying why, a staged rename opened from the Changes tab shows as an addition, and a diff read can take git's optional locks, which is wrong for a view that will refresh while an agent runs git.

## What Changes

- Split `WorkspaceDiffView.swift` into a Foundation-only model (`DiffModel`, `DiffAnchors`, `DiffRows`) and the code that needs the editor and SwiftUI (`ParsedDiff+Syntax`, `DiffHighlighter`, the view). The model parses patch bytes and keeps each hunk's raw bytes.
- Stable row ids and anchors that survive a refresh, and a pure `DiffSelection` over rows.
- Explicit inputs to the row builder, with today's behavior as the default: `DiffExpansion`, `DiffOptions` and a hunk-header formatter hook.
- `DiffRowDecorations`, an input to the row builder that carries per file, hunk and line marks (viewed, staged state, notes) for the table to draw.
- The `DiffActions` protocol (what a view can do with a file, hunk or lines, and why not), the `ReviewCommand` enum with every command of the epic, a Review menu with every item disabled, a review palette command target, `WoolooCommandAvailability.reviewActions`, and the `.review` document kind (not openable yet) with session decoding that skips a kind it does not know instead of rejecting the session.
- `WorkspaceFiles+Diff.swift` takes the diff commands out of `WorkspaceFiles+Git.swift`. In it: the patch format is pinned against user and repository configuration; UTF-8 is judged per file, so a non-UTF-8 file is shown with replacement characters and a note and no diff comes out empty; a rename known from status passes both paths (D12); every diff read runs with `GIT_OPTIONAL_LOCKS=0`, locally and on SSH, which needs `git()` to honour `optionalLocks` on a remote.
- pbxproj entries with reserved ids for every file the epic plans (stubs holding one comment), so later issues add no pbxproj lines of their own for those files.
- No visible change: the `diff-unified`, `diff-split`, `compare-disk-unified` and `compare-disk-split` snapshots stay as they are.

## Capabilities

### New Capabilities

- `diff-engine`

## Impact

Code that built `ParsedDiff` from strings keeps working: `ParsedDiff(String)` stays and converts to bytes. `DiffSyntaxSpan.capture` becomes the capture's name (a `String`), mapped to the editor's `CaptureName` only in the files that import the editor. The Review menu appears in the menu bar with disabled items. A renamed file opened from Changes now shows as a rename, and a file that is not UTF-8 shows its changes with a note. Nothing else changes for people using the app; the stubs and seams are for the issues that follow (#388, #390, #392, #394 and the work of dev-2).
