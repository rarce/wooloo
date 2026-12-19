## Why

Issue 2a (#389) of the diff-review epic (#385, decisions D2, D3, D4). Reviewing an agent's work means keeping some changes and refusing others, by hunk or by single line, and the Git side of that is the dangerous part: a filter, CRLF, a race with the agent's own `git add`, or a held `index.lock` can make a partial stage write the wrong bytes or lose work. The epic wants that logic first, without any interface, with its refusals and its failure modes tested, so the views (#392) only call it.

## What Changes

- Add `HunkSelection.apply(base:hunks:chosen:direction:)` (Foundation only): the one pure function behind stage, unstage and discard. It works on bytes, so CR, a BOM and a missing final newline survive, and fails when the base is not what the patch was made from.
- Add `WorkspaceFiles+GitStaging.swift`: stage and unstage in the index's own space (blob written with `hash-object`, entry set with `update-index --cacheinfo`, no `git apply`), and discard with the clean, selected, smudged pipeline that replaces the working file atomically. Each action first checks that the index blob and the working file are what the patch was made from.
- Refuse, with a reason, whatever it cannot do safely at hunk or line level: unmerged entries, symlinks, gitlinks, skip-worktree or sparse paths, binary and non-UTF-8 files, truncated patches.
- Retry a held `index.lock` three times, then say Git is busy, probably an agent.
- Return what an undo needs (the previous index entry, or the previous file content up to 1 MB). The undo manager and the confirmation rules are #392.
- Run through `WorkspaceFiles.blocking(at:)`, one SSH trip to stage or unstage and two to discard, and invalidate the shared loads afterwards.

## Capabilities

### New Capabilities

- `git-hunk-staging`: how a selection of hunks or lines becomes a staged, unstaged or discarded change.

## Impact

Fills the stubs `HunkSelection.swift` and `WorkspaceFiles+GitStaging.swift` that #386 put in the project; no project lines are added. New tests `HunkSelectionTests.swift` and `GitStagingTests.swift` fill the stubs #386 reserved for them. No view changes: #392 wires the actions to the table, and #390 chooses the scope and supplies the versions this core checks. The existing file-level `stage`, `unstage` and `discard` of the Changes list stay as they are.
