## ADDED Requirements

### Requirement: History shows the work in progress over the base

History SHALL show the base branch's first parents as one line, and above the commit each one left, every branch with
commits the base lacks that is checked out in a worktree or is local. A repository without a base SHALL show HEAD's commits.

#### Scenario: Two independent branches
- **WHEN** two branches left the base at different commits
- **THEN** each is a header and its commits just above its fork, and both use the second lane.

#### Scenario: A stacked branch
- **WHEN** a branch starts from another branch's commit
- **THEN** it hangs from that commit, and shows only its own commits.

#### Scenario: The base was merged into the branch
- **WHEN** a branch merges the base
- **THEN** the merge is one row, and the fork is the newest commit of the base the branch has.

### Requirement: What is not pushed is told without colour

A commit that no remote has SHALL have a hollow dot, and VoiceOver SHALL say "not pushed". A repository without remotes
SHALL mark nothing.

#### Scenario: A long branch
- **WHEN** a branch has more commits than are read
- **THEN** a row says that it goes on, and the other branches keep theirs.

### Requirement: The headers name who works there

A header SHALL show the crew role, or else the agent, of a pane in the branch's worktree, and its state; of several agents, the
one that most needs the person. It SHALL count what is not pushed and what landed on the base since as "↑2 ↓12". A change of the
state SHALL NOT need a read of the repository. A click SHALL open Review Changes of the worktree when the window can.

#### Scenario: An agent of another Space
- **WHEN** the worktree is open in another Space of the connection
- **THEN** its agent is named too.

### Requirement: Landed only with proof

A branch SHALL say "Landed as" and the pull request, or the short hash of a commit without one, only when merging it where that
commit landed gives the commit's files, and the commit came to the base after the branch left and after its last commit. The mark
SHALL say that the branch went into the base, not that its change is still there, and the tooltip and VoiceOver SHALL say that it
may have been reverted since. History SHALL NOT say that a branch has not landed. What can't be read SHALL give no mark.

#### Scenario: A squash merge
- **WHEN** a pull request was squashed as "Title (#588)"
- **THEN** its branch says "Landed as #588" and is folded, with its agent and state on the header.

#### Scenario: A commit without a pull request
- **WHEN** the branch was squashed as commit 1a2b3c4 with a title that names no pull request
- **THEN** it says "Landed as 1a2b3c4".

#### Scenario: A revert
- **WHEN** the squash is reverted on the base, whole, in part or with other work
- **THEN** the branch keeps its mark and its fold.

#### Scenario: Git is slow
- **WHEN** Git takes longer than the search may, or the search is stopped
- **THEN** Git ends and no temporary folder stays, and what is slow by itself is not asked for again and again.

#### Scenario: More commits
- **WHEN** the branch gets another commit after it landed, even if its files are again those that landed
- **THEN** it has no mark and is not folded by itself.

#### Scenario: The same change elsewhere
- **WHEN** another commit makes the same change in another place of the file
- **THEN** the branch has no mark.

#### Scenario: The base moves on
- **WHEN** a commit lands on the base after a branch was marked
- **THEN** the branch keeps its mark and its fold, and Git is not asked about it again.

#### Scenario: The base is rewritten
- **WHEN** the commit is no longer in the base
- **THEN** the mark goes away.

### Requirement: A refresh disturbs nothing

A refresh SHALL keep the selection, the folds, the pages and the scroll position, and SHALL NOT fold by itself a branch that
holds the selection. An unchanged repository SHALL answer with a checksum comparison only, in one round trip over SSH. The
reads SHALL NOT write the index or take its lock. An answer for another Space SHALL be dropped.

#### Scenario: An agent commits
- **WHEN** a commit is made in another worktree
- **THEN** it appears in its group, and the rows in view stay in place.

### Requirement: The graph works from the keyboard and with VoiceOver

Up and down SHALL move the selection, left and right SHALL fold and unfold, Return SHALL do what a click does, and Escape
SHALL leave a commit's page. Headers SHALL be headings, and each row SHALL be read as words.
