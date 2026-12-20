## Context

SwiftUI's `HStack` offers each child a share of the width, and a `ViewThatFits` inside it chooses the first rendering that fits *the share it was offered*, not the one that fits the row. In the Git bar the name is a truncating `Text`, so its share is always enough to stay on screen and the button, offered more than its label needs, keeps the label. In the editor's status bar the leading items had priority 1 to 3, the trailing group 0: they were laid out first, at their ideal size, and the trailing group received what was left.

## Decisions

- **Choose a rendering of the row, not of an item.** `ViewThatFits` at the row level tests the whole row at its ideal size, so "the label goes first" and "the trailing items keep their place" become the order of the renderings, not a tuning of priorities across files.
- **Git bar:** rendering 1 has the label, rendering 2 the symbol alone (`ReviewEntryButton.showsLabel`); when even that does not fit, `ViewThatFits` takes the last, and the name truncates in the middle, as before.
- **Editor status bar:** rendering 1 is the full trailing items, rendering 2 the compact ones with layout priority above every leading item (the leading ones are 3, 2, 1 and 0). The leading items are not changed: each already has its own short form chosen by `ViewThatFits` against the share it is offered, which is now what remains after the trailing items. The compact rendering's `ScrollView` is removed: it exists to avoid a clip and is a clip.
- **No spec requirement changes order**; the specs said the leading items take short forms and the document status truncates first. What they did not say is that the trailing items keep their place, and now do.

## Risks

A row that fits at its ideal size but only just can flip between renderings as text changes ("Saved" to "Unsaved changes"); each rendering is complete and nothing is hidden, so the flip is a change of form, not a loss.
