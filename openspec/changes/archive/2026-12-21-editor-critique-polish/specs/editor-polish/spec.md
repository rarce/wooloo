## MODIFIED Requirements

### Requirement: The corner square is gone and Compare is prominent
The editor's scroll view SHALL hide a scroller that has nothing to scroll (`autohidesScrollers`), and when both legacy scrollers show it SHALL hide the square the system draws where they meet (`CornerlessScrollView`), so the theme's background shows there and no gray corner square is drawn in the editor snapshots (#480 N6). It SHALL NOT change the scroller style, which is the person's setting ("Always show scroll bars"). Compare in the changed-on-disk banner and in the overwrite strip SHALL be the prominent button, drawn as the theme's accent fill with a black or white label that reads on it at 4.5:1 (`DocumentProminentButtonStyle`), so that it stands out whether or not its window is the key window: the system's `.borderedProminent` turns gray in an inactive window (#480 N7).
#### Scenario: The corner
- **WHEN** a source file is shown with both scrollers visible
- **THEN** the lower right of the text area has no square, the theme's background shows there.
#### Scenario: Compare in an inactive window
- **WHEN** the changed-on-disk banner is shown in a window that is not the key window
- **THEN** Compare is filled with the theme's accent and the other buttons are not.

## ADDED Requirements

### Requirement: The marks and the peek follow the design rules
The note marks of the margin and the popover of a change SHALL be drawn with the theme's colours and the type scale (`typography.caption`, `typography.tiny`, `typography.emphasis`, `typography.body`), never with a system accent or a system text style, and never in a weight above semibold: the title of the peek is semibold (the system's `.headline` is bold on macOS). The popovers of the editor (the peek, the notes popover, the syntax picker) SHALL follow the same rule. A popover's own window does not inherit the editor's environment, so the editor SHALL hand the peek its theme and scale.
#### Scenario: A note mark
- **WHEN** a line has several notes
- **THEN** its mark is the theme's accent, its glyph is `typography.caption` and its digit `typography.tiny` in semibold.

### Requirement: The current find match reads in every theme
The current match of a find in the editor SHALL be drawn with the ground's own shade moved away from the text (darker in a dark theme, lighter in a light one) and an outline in the theme's peach, so that every token colour of the theme, the comments included, keeps at least the contrast it has on the plain ground, and the text and the comments at least 4.5:1, in every bundled theme (#480 N14). The other matches keep their translucent yellow.
#### Scenario: A match in a comment
- **WHEN** the current match is inside a comment
- **THEN** the comment text reads at 4.5:1 or more against the match's fill, and the outline tells it from the other matches.

### Requirement: The replace chevron and the page style toggle say what they do
The replace chevron of the find bar SHALL have an accessibility label ("Show or hide replace", its help without the shortcut) and a value ("Expanded" or "Collapsed"); the Markdown preview's page style toggle SHALL have the label "Document Page Style", a help text and a value ("On" or "Off").
