## ADDED Requirements

### Requirement: The viewed marks of a worktree are one object shared in the process
The viewed marks of a worktree SHALL be kept in one object per file and root for the whole process, which every Review tab and every editor of that worktree reads and writes, so that a mark made in one is seen by the others at once and a tab that saves its marks writes the shared marks and not a copy it loaded earlier. A file that cannot be read SHALL still keep the marks made meanwhile in memory, and save them once it can be read, without replacing other worktrees' marks.
#### Scenario: Two Review tabs of one worktree
- **WHEN** a file is marked viewed in one Review tab of a worktree
- **THEN** another Review tab of the same worktree shows it viewed without reopening, and neither tab's save drops the mark.
#### Scenario: A tab opens before another's save
- **WHEN** a mark is made in one tab, and a Review of the same worktree opens before the mark has been written
- **THEN** the mark is still there in both, and it is written; opening a Review does not read the file over the marks in memory.
#### Scenario: An unreadable marks file
- **WHEN** the marks file cannot be read when a tab opens, and a file is marked
- **THEN** the mark is in memory, nothing is written over the file, and it is saved once the file can be read.
