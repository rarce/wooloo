## Context

Option A of #479 (hide the document status while a warning shows, a one-button menu as its short form) keeps the warning in a bar that must also hold the counts, the viewed item and the position, and still needs a short form that hides the text. Option B, chosen, takes the warnings out of the bar.

## Decisions

### D1. One banner component
The strips are `DocumentBanner`, the component of the conflict and error banners: an icon, the message, the buttons beside or below it as the width allows (`ViewThatFits`), an optional close button. It gained a symbol, the close button's texts and an `announces` flag, so the changed-on-disk strip keeps its own paced VoiceOver announcement and does not announce twice. Its second layout (message over a row of buttons) now offers the message an ideal width, so two short buttons share a row at 360 pt instead of stacking.

### D2. Order
Conflict banner (`diskNotice`, hidden while the tab keeps its edits) and error banner, then the overwrite strip, then the changed-on-disk strip, then the walk status, the find bar and the text. The overwrite strip comes first: someone's work comes first. Both stay while their condition holds.

### D3. The overwrite text
"Saving will overwrite the version on disk from 12:03": a statement of what saving does, with the time of this Mac's clock; the status bar's "Unsaved" says the rest, so the word is not repeated (N2).

### D4. The status bar loses their priorities
`EditorStatusPriority.changedOnDisk` and `.keptEdits` go, with the short forms and the accessibility label helpers. The remaining leading items give up room in the same order.

### D5. N16/N5
With the warnings gone the changes item is the one short form that read as a code ("1 ±"): it says "1 change" or "3 changes". The lone icon of the viewed item and the options menu stay: each is a control with a help text and an accessibility label, a word would cost 70–80 pt at the width where the trailing items already compact, and the viewed icon changes with its state.

## Risks
- A strip costs one line of height (two at 360 pt). The alternative cost the person the text and the buttons.
