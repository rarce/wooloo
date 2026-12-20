## Context

#447 gave a note an anchor in the work-tree file, #448 lets the editor write one and count the notes waiting. What is missing is the way back: from the editor's lines to the notes, and from a note in the tray to its line.

What the pieces already give:

- `ReviewNoteWorkTree.locate(_:in:)` finds an anchor in the lines of a file (same number and text, else the nearest line with the same text and the same two lines before it). `resolve` does it for both ends of a `.workTree` note.
- `ReviewScope.newSideIsWorkTree` says which scopes show the work tree as the new side (Unstaged, All, Branch), and Review marks its diff with the same rule (`ReviewNoteAnchors.markers`).
- `EditorLineChanges.lineEdits(from:to:)` is the line diff the change bars use, with a budget and an `isExact` flag.
- `EditorNoteModel` (#448) knows the file's worktree and its inbox, and the editor has `onOpenNotes` to open Review with the tray.
- The gutter (`GutterView`, vendored) keeps 20 pt to the left of the line numbers (`edgeInsets.leading`), draws the change bars in the first 3 pt of that, and is a floating subview of the scroll view whose y coordinates are the text view's.

## Decisions

### 1. What is marked, and on which line (`EditorNoteMarks`, Foundation only)

`EditorNoteMarks.compute(notes:path:savedLines:)` answers, for the notes of the file's worktree, the 1-based lines of the saved file that carry a mark, each with the ids of its notes. A note is considered when its `path` is the document's path in the worktree (`EditorNoteModel.resolved.path`, the same string the note was written with), and it is marked at its **last** line, as Review marks its diff (a range is one mark, not one per line):

| Note | Marked when | Line |
|---|---|---|
| `.workTree` | `ReviewNoteWorkTree.resolve` gives `.inFile` | its located end |
| `.diff`, scope Unstaged, All or Branch | its end anchor has `side == .new` and `locate(end)` finds it in the file | the located end |
| `.diff`, scope Staged | never: its new side is the index, which is not the text shown | |
| `.diff` whose end anchor is `.old` | never: a removed line is not in the file | |
| any note that is outdated, or whose file is unreadable | never | |

An anchor found by its text only (not at its number) is marked where it is now, as the tray says. Several notes ending on one line are one mark that says how many. A `.diff` note is placed by `locate` on its end anchor alone: its `before` lines were taken inside its hunk, and `locate` uses them only when it has two, so a note near a hunk's first line is found by its number and text and is not moved.

The lines the compute reads are those of the **saved** text (`ReviewNoteWorkTree.lines(of: savedText)`), because that is what the agent reads and what the notes were made from.

### 2. Unsaved edits: project, or hide

With a clean buffer the saved line is the buffer's line. With unsaved edits, `EditorNoteProjection.project(saved:buffer:)` maps each saved line to a buffer line with `EditorLineChanges.lineEdits` on the two texts split at `"\n"` (the split the change bars use): lines in the common prefix keep their index, lines in the common suffix keep their distance from the end, and a line the middle diff kept maps to its place in the buffer. A line that was removed or replaced has no place (`nil`), and when the middle exceeded the diff budget (`isExact == false`) nothing in it is matched, so every note in it has none. A note with no place is not marked, and `hiddenForEdits` is true: the status bar says "Save to see the notes on their lines" for as long as it is. A projection never guesses: a mark is on a line whose text is the saved line's text, or it is not shown.

The projection runs only when the buffer differs from the saved text, and off the main thread with the compute. It is skipped altogether while the inbox has no note for this path, so a file with no notes costs nothing per keystroke.

### 3. When it is recomputed

`EditorNoteModel` owns the marks: `marks` and `hiddenForEdits` are what it publishes, only when they differ from the last ones, so a keystroke that changes nothing publishes nothing (a redundant `@Published` write per keystroke is a measured cost in this app). Inputs, and when each is applied:

- the inbox (`$list`), the saved text, the document's path and the resolved worktree: at once;
- the buffer's text: after 250 ms without an edit (the debounce of the change bars is the same order), the earlier pending run cancelled. The text is not copied a second time: `EditorLineChangeCoordinator` already reads the buffer when it diffs it for the change bars, and gains a callback (`onText`) that hands over the text it diffs; the model takes it from there.

The work is `Task.detached(priority: .utility)` over value copies (notes, two strings); a result is applied only if its epoch is still the latest, so a slow run never overwrites a newer one. Nothing in it touches the main actor.

### 4. Drawing: our own views in the gutter's 20 pt, no edit of `GutterView`

`EditorNoteMarkView` is an `NSView` of wooloo, a subview of `controller.gutterView`, 12 × 12 pt at x = 7 (the change bars use x 0–3 and the deletion wedge reaches 6; the mark ends at 19 and the line numbers start at 20), with a `note.text` symbol in the accent colour (and a small count when there are several notes). `EditorNoteMarksCoordinator`, a text-view coordinator like the editor's others, owns the views (one per mark, reused), and `layout()` sets each one's frame from `layoutManager.textLineForIndex(line).yPos` (the gutter and the text view share y), hidden when that line does not exist. `layout()` runs when the marks change, on a text change, and when the text is laid out again or resized (`frameDidChange` of the text view and of the clip view). It does not run on the clip view's `boundsDidChange`: the gutter is a floating subview that scrolls with the text, so a mark keeps its place in it while scrolling, and moves only when line heights change (wrapping, a font, an estimate replaced by a measured height). It moves at most 200 views, found by index. A wrapped line has its mark on its first row.

`GutterView.swift` is not touched: subviews are drawn above its own drawing, and its `isFlipped` is true, as the coordinates here assume.

### 5. A click on a mark is the mark's own

The view takes `mouseDown` itself and does not pass it on, and `hitTest` over its frame returns it, so the gutter's own handling does not see the click. The change peek of #446 will put a click recogniser on the gutter, and a recogniser on a view also sees events that land on its subviews, so that is not enough by itself: `EditorNoteMarkView.isMark(at:in:)` (a hit test in the gutter) is the one function the recogniser's `gestureRecognizerShouldBegin` must ask, and begin only when it answers false. #446's owner is told; a test installs a recogniser with such a delegate on a gutter stand-in and checks that a point on a mark does not begin it and a point beside it does. VoiceOver presses a mark with `accessibilityPerformPress`, the same action.

The click shows an `NSPopover` of the notes on that line: the text of each (the first three, each cut at 300 characters, "and N more") and a button **Open in Tray**, which calls `onOpenNotes(root)` and closes the popover. The tray is Review's and nothing is sent from here. Escape closes the popover; the mark's accessibility label is "Note on line 42" or "3 notes on line 42", its help the first note's first line.

### 6. Go to Line in the tray

`ReviewNoteDisplay` gains `fileLine: Int?`, the 1-based number of the first line a note on the file is at now (`.inFile(start:end:)`), in the saved file; nil for everything else. The tray's row shows a **Go to Line** button for such a note, beside Delete and instead of "Show in the diff", which a note of a diff keeps (`located`). It calls `session.openFileAtLine(note.path, fileLine)`, which the window turns into an editor tab at the line (`openReviewFile`), the same path "Open at Line" in the diff takes. When that file is already open with unsaved edits, the window lands on the line where the mark is: the saved line projected onto the buffer with `EditorNoteProjection` (the line itself when it has no place, as nothing better is known). A note that is outdated or not read has neither button.

### 7. The status message is part of the notes item

There is no fifth leading item: the order stays status, progress, notes, changes (#445). The notes item of #448 shows "3 notes"; while some note is hidden for unsaved edits (`hiddenForEdits`) it adds an icon (`exclamationmark.circle`) with "Save to see the notes on their lines" as its help and its accessibility label. The icon is the item's short form, so the item does not grow and push the trailing items out; it truncates like the rest and is never hidden by the width. `EditorChromeContext` carries `notesHint: String?`, set while `hiddenForEdits`.

## Risks and limits

- **The gutter keeps its geometry.** If the vendored gutter's inset changes, the marks overlap the numbers; a test pins `x + width < 20` for the mark's constants (`GutterView` keeps `edgeInsets` internal, so they are ours).
- **Wrapped lines.** The mark is on the first row; a note on a long wrapped line is not on the row its text is in. Acceptable: the line is marked.
- **A projection is line-based.** An edit inside a noted line hides its mark (the line was replaced) rather than moving it; saving shows it again.
- **Large files.** `locate` is linear per note; with at most 200 notes and files up to 1 MB it runs off the main thread. A file over the limit has no saved text read for notes, and no marks.
- **Mac checks (#455)**: marks follow scrolling and edits; VoiceOver reads and presses them; a click on a mark versus a click on the change bar (needs #446).
