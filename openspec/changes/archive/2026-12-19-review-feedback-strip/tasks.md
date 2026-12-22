## 1. Session

- [x] 1.1 One numbering for results and refusals (`resultCounter`, `actionMessageID`, `shownMessageID`); `expire(_:after:)` for both, with `refusalLifetime` = 10 s. _Tests: ReviewCritiqueFixesTests: a refusal expires, stays while held and goes after a grace; a newer refusal is not ended by an older timer._
- [x] 1.2 `graceToken`, bumped by every hold and release, checked by `endAfterGrace`. _Tests: ReviewCritiqueFixesTests: letting go twice does not let the first grace cut the second short; the existing grace tests are unchanged._
- [x] 1.3 Texts: "The file changed; reading its new version" (`ReviewActions`) and "<path> changed on disk; reading its new version" (`ReviewSession.describe`). _Tests: ReviewActionsTests, ReviewActionsFlowTests._

## 2. View

- [x] 2.1 The strip is an overlay at the top of the diff, sized to its text, in the theme's bar colors. Hover and keyboard hold it as before.
- [x] 2.2 `ReviewListUndoResponder`: installed after the list's outline view by a probe in each row; it answers Undo and Redo, with their titles, only while the review is focused. _Tests: ReviewCritiqueFixesTests: it answers only while focused, names the step, and installs once without breaking the chain._

## 3. Checks on a Mac

- [x] 3.1 Stage a hunk: the strip floats without moving the diff and shows Undo. With the file list focused, Edit > Undo undoes the stage ("Undid stage hunk"; git shows the hunk unstaged again). Done in the test app on `wooloo-ui-test`.

## 4. Docs and archive

- [x] 4.1 `docs/diff-review.md`: the strip paragraph.
- [x] 4.2 Archive this change and merge the delta into `openspec/specs/change-review/spec.md`.
