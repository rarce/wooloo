# core-starting-folders Specification

## Purpose

Where a new Space or tab in a herdr-core session starts its shell when its default folder is gone, and how wooloo tells the user.

## Requirements

### Requirement: Default folders that are gone are skipped
When wooloo opens a new Space or tab in a herdr-core session without an explicit folder, it SHALL start the shell in the first of its default folders that is not known to be gone, and in the home folder when all of them are gone. A new Space's default folders are the source Space's folder, then its first terminal's folder. A new tab's default folders are its Space's worktree, then its first terminal's folder, then the Space's folder.

#### Scenario: New tab in a Space whose folder was deleted
- **WHEN** the user opens a new tab in a local herdr-core Space whose folder and terminal folders were deleted
- **THEN** the tab's shell starts in the home folder instead of failing.

#### Scenario: Existence unknown
- **WHEN** wooloo cannot tell whether a folder exists, as on an SSH machine
- **THEN** the folder is used as before.

#### Scenario: Explicit folder
- **WHEN** the user opens a Space or tab in a folder they chose
- **THEN** that folder is used as given.

### Requirement: The user is told when the folder changed
When a new Space or tab does not start in its first default folder because that folder is gone, wooloo SHALL show a notice that names the missing folder and the folder used.

#### Scenario: Notice after a fallback
- **WHEN** a new Space opens in the home folder because `~/x` is gone
- **THEN** the sidebar shows "~/x no longer exists, so the new Space opened in ~." until dismissed, and VoiceOver announces it.

#### Scenario: No fallback
- **WHEN** the first default folder exists
- **THEN** no notice is shown.
