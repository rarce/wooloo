# space-git-state Specification

## Purpose

What wooloo shows of a worktree's Git: its branch, how far it is from upstream, its branches and its worktrees, the same
wherever it is shown, and honest about its age.

## Requirements

### Requirement: One Git state per worktree

The Git bar, the Branches and Worktrees panels and the list of Spaces SHALL show one state for each worktree and machine, in
every window. Two Spaces in one worktree, also through a symbolic link or a subfolder, SHALL share it; the same path on two
machines SHALL NOT.

#### Scenario: Two windows on one worktree
- **WHEN** two windows show the same worktree and its branch changes
- **THEN** both show the new branch, after one read.

#### Scenario: The list and Explorer
- **WHEN** a commit, checkout, fetch or push changes the worktree on screen
- **THEN** the ↑↓ of its Space and the Git bar change together, within 2 s.

### Requirement: Refreshes do not cancel reads

A refresh SHALL NOT cancel a read in progress nor drop its answer. Any number of refreshes asked for during a read SHALL
give one more read, which starts after it.

#### Scenario: Agents write while Git is slow
- **WHEN** files change all the time, each read takes half a second and the branch changes
- **THEN** the new branch shows within 2 s, while the writing goes on.

#### Scenario: Files that change all the time
- **WHEN** files change several times a second
- **THEN** the state is read at most about once every 2 s.

### Requirement: Never another Space's branch

A Space SHALL NOT show the branch of another one. Until its own is known, the bar SHALL say that it is reading it. A Space seen
before SHALL show its last state at once, and Commit, Push and Switch SHALL wait for a new read.

#### Scenario: Another Space is chosen
- **WHEN** the person goes from a Space on `feature` to one that was not read yet
- **THEN** the bar says "Reading branch…", and never `feature`.

### Requirement: A value that could not be refreshed says so

When a read fails, or takes more than 5 s, the last state SHALL stay, dimmed and with the time it was read. After a failure the
bar SHALL also give the reason and Try Again, and Commit, Push and Switch SHALL be disabled until a read succeeds.

#### Scenario: The machine can't be reached
- **WHEN** a read over SSH fails after an earlier one succeeded
- **THEN** the branch stays, dimmed, with "As of" and the time, the reason and Try Again.

### Requirement: Read while it can be seen

The state SHALL be kept up to date while its window can be seen, also when another app is active. A window that is minimized or
fully covered SHALL run no Git for it, and SHALL read once when it is seen again.

#### Scenario: Beside another app
- **WHEN** wooloo is visible, another app is active and a terminal switches the branch
- **THEN** the bar shows the new branch without a click.

#### Scenario: Minimized
- **WHEN** the window is minimized
- **THEN** nothing is read for it, and one read follows when it comes back.

### Requirement: Herdr's changes start a read

When Herdr's branch or ↑↓ of a Space changes, its state SHALL be read again and the session's snapshot SHALL be asked for, so that
a Space whose terminal changed folder shows the new one. The list SHALL NOT cause reads of its own.

#### Scenario: A terminal changes folder
- **WHEN** the shell of a Space goes to a folder on another branch
- **THEN** Explorer moves to that folder without another event.
