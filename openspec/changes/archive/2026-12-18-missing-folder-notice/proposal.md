## Why

Issue #382, the follow-up to #355. #380 made a new herdr-core Space skip a folder that was deleted, but two cases are still open:

- **The folder changes silently.** wooloo opens the Space somewhere else without saying so.
- **New tabs aren't covered.** A new tab in a Space whose folder was deleted still tries to start its shell there and fails with "cannot start /bin/zsh".

## What Changes

**New tabs**
- A new tab without an explicit folder checks its default folders in order: the Space's worktree, then its first terminal's folder, then the Space's folder. It uses the first one that isn't known to be gone, and the home folder if all are gone. A new Space already does this.

**Notice**
- When a new Space or tab doesn't start in its first default folder because that folder is gone, the backend reports the missing folder and the folder used.
- The sidebar shows a notice such as "~/x no longer exists, so the new tab opened in ~". VoiceOver announces it.

**Scope**
- A folder the user picked explicitly (`cwd`) is used as given.
- Herdr TUI sessions, where Herdr picks the folder, are out of scope.

## Capabilities

### New Capabilities

- `core-starting-folders`

## Impact

- **Code**
  - `SessionBackend` gains `open(_:)`, which returns the new ID and the folder fallback. Its default implementation wraps `create(_:)`, so `TUISessionBackend` and existing callers are unchanged.
  - `CoreSessionBackend` implements `open(_:)`.
  - `HerdrStore` publishes `actionNotice`.
  - `HerdrActionNotice` shows that notice when there is no error.
- **SSH herdr-core sessions:** unchanged. There `CoreFolders.exists` is unknown, so no folder is skipped.
