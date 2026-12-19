## ADDED Requirements

### Requirement: The separator steps and the header folds
A gap row SHALL offer "↑ 20" and "↓ 20" for the directions its place allows when one step does not show the whole gap, beside its own "Show N unchanged lines", and a file header SHALL offer "Fold" while the file has revealed lines, which folds them back.
#### Scenario: A gap between hunks
- **WHEN** a 59-line gap between two hunks is shown
- **THEN** its row offers ↑ 20 and ↓ 20; one before the first hunk offers ↑ 20 only, one after the last ↓ 20 only, and a 20-line gap neither.
#### Scenario: Folding
- **WHEN** the person clicks ↑ 20 in long.txt and then Fold in its header
- **THEN** 20 lines are revealed, Fold appears, and Fold hides them again and goes away.
