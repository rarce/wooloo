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

### Requirement: The headers name who works there

A header SHALL show the crew role, or else the agent, of a pane in the branch's worktree, and its state. A change of the
state SHALL NOT need a read of the repository. A click SHALL open Review Changes of the worktree when the window can.

#### Scenario: An agent of another Space
- **WHEN** the worktree is open in another Space of the connection
- **THEN** its agent is named too.

### Requirement: Merged only on an equal patch

A branch SHALL say "Merged" only when its whole patch equals that of one commit that landed on the base after the branch
left, and no later commit of the base undoes it. History SHALL NOT say that a branch is not merged. A failure to find out
SHALL show nothing.

#### Scenario: A squash merge
- **WHEN** a pull request was squashed as "Title (#588)"
- **THEN** its branch says "Merged #588" and is folded.

#### Scenario: More commits, or a revert
- **WHEN** the branch gets another commit, or the squash is reverted on the base
- **THEN** it has no mark.

### Requirement: A refresh disturbs nothing

A refresh SHALL keep the selection, the folds, the pages and the scroll position. An unchanged repository SHALL answer with
a checksum comparison only, in one round trip over SSH. The reads SHALL NOT write the index or take its lock. An answer for
another Space SHALL be dropped.

#### Scenario: An agent commits
- **WHEN** a commit is made in another worktree
- **THEN** it appears in its group, and the rows in view stay in place.

### Requirement: The graph works from the keyboard and with VoiceOver

Up and down SHALL move the selection, left and right SHALL fold and unfold, Return SHALL do what a click does, and Escape
SHALL leave a commit's page. Headers SHALL be headings, and each row SHALL be read as words.
