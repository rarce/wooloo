## Why

The rest of the final critique of the diff review (#417), after the strip and the counts:
- **N5. Where am I?** The header doesn't say which change you are on, and the file list doesn't follow the scroll.
- **N7. A crowded header.** Up to 11 controls in one row.
- **N9. A fixed list.** The file list is 240 pt wide, and you can't resize it or hide it.
- **N10. System colours.** The list, the composer and the diff selection use system colours instead of the theme's.
- **N12. Two viewed marks.** The list shows a circle, while the diff header shows a green ✓ that can't be clicked.
- **F9. A way through.** There's no way to go through only what is left to read: a "not viewed" filter.
- **N4. Notes you can't see in the diff.**
  - Notes aren't marked in the diff (`noteCount` and `outdated` are never drawn).
  - The notes button only shows up after the first note.
- **N2. A change tab that looks like the review.** It has none of the review's actions, and no way to get there.
- **F8. Context controls.** The context separator only offers "Show all". You can fold revealed lines only from the menu.

## What Changes

- **Header:**
  - "File 3 of 22 · Change 2 of 4" (`ReviewPosition`), taken from the selection, else the row at the top of the diff (`DiffTableController.onTopRowChanged`). It is shortened to "3/22 · 2/4" when narrow.
  - The file list selects the current file and scrolls to it, without scrolling the diff back.
  - One View Options menu holds:
    - Layout, with the narrow hint;
    - Wrap Lines;
    - Ignore Whitespace;
    - Show File List;
    - Only Files Not Viewed.
- **The file list:** dragged by its divider (160–520 pt) and hideable, both remembered (`ReviewFileListLayout`).
- **Theme colours** in the list, the composer and the diff selection (`DiffPalette.accent`).
- **One viewed mark:** the list's circle, also in the file header as a control (`DiffFileDecoration.canMarkViewed`).
- **The "not viewed" filter:** a viewed file leaves the list and the diff (`ReviewSession.listedFiles`). When every file is viewed, the review says so and offers "Show All Files".
- **Notes in the margin:** a bar at a note's last line, in the accent colour; in the warning colour for an outdated note, at the nearest line (`ReviewNoteAnchors.markers`). The notes button always shows, with its count.
- **A change tab** shows "Open in Review Changes". It opens the review in the scope that holds the file, at the selected change.
  - A reveal now waits until the review's table exists and can scroll. Before this, a reveal into a review tab that wasn't shown was lost.
- **The context separator** shows ↑ 20 and ↓ 20 where a step doesn't show all. A file header shows Fold while it has revealed lines.

## Capabilities

### Modified Capabilities

- `change-review`, `diff-reading`, `review-notes`: requirements added.
