## Context

#443 gave the editor `EditorHunk` (0-based lines split at LF, with the base its old side refers to), `EditorHunkGeometry` (a hunk's rect in the text view) and `EditorGutterHit` (a point of the gutter to a change). #445 made the ruler's markers buttons. #448 has the notes composer (`beginNote`). The vendored gutter draws 3 pt bars in a 12 pt leading strip and does nothing on a click.

## Decisions

### 1. The hunks of the buffer now, without freezing the editor

The published `hunks` are from the last pause in typing, and the buffer may have moved; the peek, and above all the revert, must not act on stale lines. But a diff on the main thread when the person clicks costs tens to hundreds of milliseconds on a large file. So the coordinator keeps a **generation**: it is incremented whenever the text or the bases change (`textViewDidChangeText`, `setBases`), and each published result records the generation it was computed for (also when it equals the last one, so "nothing changed" still counts as current).

`EditorLineChangeCoordinator.currentHunks(_:)` hands its completion the hunks of the buffer as it is now, and the text they are for:
- if the published hunks belong to the current generation, immediately and with no diff;
- otherwise it reads the text, runs `analyse` on the coordinator's own queue, and calls back on the main queue only if the generation has not changed since; if it has, the result is dropped and nothing opens (the person typed again, and the next click or command will ask again).

The coordinator exposes `bases` and `generation`. The peek asks for the hunks, then picks one: for a click, the one `EditorHunk.hunk(touching:count:in:)` finds for the change the gutter hit; for the ruler, the one for the marker; for the palette command, the hunk the cursor's line is in, else the first that starts after it, else the first. It records the generation it opened with, and **Revert checks that the generation is still that one before it applies the edit** (any edit closes the popover first, so this is the second guard, not the first).

### 2. What is shown

`EditorHunkPeek` (Foundation only):
- `oldLines(of: hunk, base: String)`: the lines `[oldLine, oldLine + oldCount)` of the base text, split by `EditorLineChanges.lines(of:)` (LF only), so the lines are those the hunk counted. An addition has none ("No previous lines"); the label says the lines were added.
- `visible(_ line)`: spaces as `·` and tabs as `→`, so a whitespace change can be seen; a "\r" stays and is shown as `␍` when the line ends with it (a CRLF file).
- `isWhitespaceOnly(old:new:)`: the two sides are not equal but are equal once every whitespace character is removed. Then the label "Whitespace only" is shown.

An unstaged hunk shows the index's lines (`base == .index`), a staged one HEAD's (`base == .head`). Return is not bound to Revert: no button is the default action. The popover has the hunk's line range as its title ("Lines 12–18", or "Removed above line 40"), the old lines in the editor's font, and the label when it applies.

### 3. The popover

`EditorHunkPeekCoordinator` (a `TextViewCoordinator`) owns the `NSPopover` and the gutter recognizer. The content is a SwiftUI view in an `NSHostingController`, with `accessibilityElement(children: .contain)` and the label "Change at lines 12–18, modified", and buttons "Revert", "Add Note…" and "Open in Review" (each also a VoiceOver action). The popover is anchored to `EditorHunkGeometry.rect(of:in:)` over the gutter strip, preferred edge to the right. It is `.transient`, so a click elsewhere closes it, and the coordinator closes it from `textViewDidChangeText` (any edit, including the revert's own), from `destroy`, and when the document changes.

Focus: opened by a click it does not take the keyboard from the editor; opened by the palette command it becomes key and Esc closes it and returns the first responder to the text view (`EditorRevealCoordinator.focus()`).

### 4. Opening

- **The gutter.** An `NSClickGestureRecognizer` on `controller.gutterView`, added in the coordinator once the gutter exists (the same next-main-turn pattern the line-change coordinator uses), with `delaysPrimaryMouseButtonEvents = false` so nothing else about clicks in the gutter changes. Its delegate's `gestureRecognizerShouldBegin` answers, in this order: **false when `EditorNoteMarkView.isMark(at:in:)` of #449 says the point is on a note mark** (the marks are subviews of the gutter inside the strip, x = 7 to 19, and a click there is the mark's, never the peek's); then whether `EditorGutterHit.change(at:in:textView:)` hits a change. Only then does the click run the peek. Until #449 is on the epic the seam is a closure the coordinator owns (`isNoteMark`, false by default) and a test with a stand-in recognizer holds the order; #449 supplies the real function and its own test.
- **The ruler.** `EditorGitOverviewView` gets `onPeek: ((GutterView.LineChange, _ takesFocus: Bool) -> Void)?`. A mouse click scrolls to the change as before and opens the peek without the focus; a VoiceOver press does the same and opens it **with the focus**, like the palette (a person who presses with the keyboard must land in it). The peek opens on the next main turn after the scroll, anchored to the rect the change has after it. ⌥-click and the context menu still open the review.
- **The palette.** `EditorCommand.showChange`, "Show Change", listed under Editor, no shortcut (⌥⌘↓ is taken twice already), available only with the source shown and `!changes.isEmpty`. It scrolls to the change as the walk does, then opens the peek with the focus.

**Scrolling and the popover.** The scroll the peek itself causes (to bring the change into view before showing it) must not close it: the popover is shown after the scroll has settled. If AppKit closes a transient popover when the text view scrolls under it, that is how a later scroll by the person dismisses it; a Mac check confirms it.

### 5. Revert

`EditorHunkPeek.revertEdit(text:base:hunk:)` returns the range of the buffer (UTF-16 offsets, from the LF split) and the replacement text, or nil when the hunk does not fit the text. With `N` the buffer's lines and `O` the base's, `[a, b)` the hunk's lines in `N` and `[o, p)` its lines in `O`:
- lines on both sides: replace from the start of line `a` to the end of line `b - 1` (without its terminator) with `O[o..<p]` joined by "\n";
- only old lines (a deletion, `a == b`): insert `O[o..<p]` joined, plus "\n", at the start of line `a`; when `a == N.count` (the text has no final newline and the lines were removed after its last line), insert "\n" followed by `O[o..<p]` joined, with no trailing "\n", at the end of the text;
- only new lines (an addition, `o == p`): delete the lines with one terminator: the one after them, or, when they are the last lines, the one before.
Because "\r", U+2028 and the rest never split a line, a CRLF line keeps its "\r" on both sides and a lone CR or U+2028 is inside a line. The edit is applied by `EditorRevealCoordinator.replace`, which groups it in the text view's undo manager, so one ⌘Z undoes it and the document is dirty as with any edit (the binding writes the text; nothing goes to disk, and a save goes through the version check it always does). The status: "Unsaved: ⌘S writes the file" is **the document status text**, the first leading item of the status bar, not a new item, so there is no `editor-chrome` delta. It replaces "Unsaved" while a revert made the buffer dirty, and goes away on save, on reload from disk, and when undo brings the buffer back to the saved text (then it reads "Saved"). "Saving…", a failed save and a conflict with the disk take priority over it. The result is checked: `revertEdit` applied to the buffer must equal the buffer with the hunk's lines replaced; a test does this for every case below.

Revert is offered only for an unstaged hunk (`base == .index`) and an editable source; a staged hunk would put HEAD's text over text the index already has, which is not what the peek is for.

### 6. Add Note and Open in Review

"Add Note…" follows #448's `noteAvailability`: it calls `beginNote(selection:)` with the hunk's range (the lines it covers; for a deletion the line it precedes) when the note applies, and is shown disabled, with the reason as its help text, when it does not (it publishes with #448 on the epic). "Open in Review" calls `actions.onReviewChange(line, scope)` with the 1-based first line and the scope the hunk is in: Staged for `base == .head`, Unstaged otherwise. `EditorHostActions.onReviewChange` gets that second parameter, with a default, and its callers are updated (the ruler's ⌥-click and menu pass Unstaged unless the change is outlined, and `ContentView` opens the review in that scope). It is absent for a file Review cannot open (SSH).

## Risks

- A recognizer on the vendored gutter could take clicks the gutter used: it begins only on a hit of a change in the strip, and the line numbers, 20 pt in, never hit. A Mac check confirms it with the gutter's own click behaviour.
- Anchoring a popover to a rect of a text view that scrolls: the popover closes when the editor scrolls (`.transient` plus closing on scroll if AppKit keeps it open); a Mac check.
- A revert in a document with several cursors is one edit; the cursors do not move into the hunk.
