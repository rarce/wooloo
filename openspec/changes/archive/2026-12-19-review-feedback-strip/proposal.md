## Why

Two follow-ups of the diff review (#385), and observations from the Mac pass of #420:
- **#417 N16:** the message strip sits between the header and the diff. Every message pushes the diff down by a row and pulls it back when it goes, and a refusal stays until the next action.
- **#417 N15:** two refusals ask the person to refresh, but the review rereads the file on its own. "The file changed; review the update first" also reads as if the person had to do something.
- **#417 (from the #416 review):** releasing the strip, holding it and releasing it again leaves two grace timers running, so the first can end the second grace early.
- **#435:** Edit > Undo is disabled while the review's file list has the keyboard, although that list is part of the review.

## What Changes

- **The strip floats over the top of the diff.** It no longer moves the diff, and its width follows its text.
- **Refusals expire too,** after 10 seconds, under the same rules as results: never under the pointer or the keyboard, a grace after both leave, and never while VoiceOver runs.
- **A grace ends the message only if nothing held or released the strip since the grace began** (`graceToken`).
- **The two texts say what is happening:**
  - "The file changed; reading its new version";
  - "<path> changed on disk; reading its new version".
- **The file list answers Edit > Undo and Redo with the review's undo manager,** as the table does, and only while the review is the focused document.

## Capabilities

### Modified Capabilities

- `change-review`:
  - "The result of an action is seen, with Undo": the strip floats, refusals expire, one grace at a time.
  - "Undo belongs to the review": gains a scenario for the file list.
