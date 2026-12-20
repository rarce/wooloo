## ADDED Requirements

### Requirement: The find bar shows the search's progress
While the bar is open with a query, it SHALL read the search's own status about every 200 ms and show "Searching…" while the search is incomplete and has found nothing, "N+" while it is incomplete and has N matches, "No results" once it is complete with none, "i of N" when complete with a selected match, and "N results" when complete with no selection yet. With no search left after a find finished, it SHALL show "No results". It SHALL never say "No results" while the search's total is above zero, nor between an attach and the end of its paint, while the window's search is waiting to start again (that reads "Searching…").
#### Scenario: A long scrollback
- **WHEN** the query matches in a scrollback that takes several steps to search
- **THEN** the label reads "Searching…" or "N+" first and "i of N" once the search is complete.
#### Scenario: Output prunes a match
- **WHEN** output pushes the selected match out of the scrollback
- **THEN** the label's total drops at the next poll without any key press.

### Requirement: The search survives a new attachment and a reconnect
A search the user has open SHALL continue when the pane's attachment is replaced: the old emulator's search is ended and the search runs again on the new attachment once its first paint is complete. When the connection returns, the bar SHALL run the search again.
#### Scenario: Re-attach mid-search
- **WHEN** a pane with an open search is attached again
- **THEN** the old emulator holds no search, and the new one searches the same query after its paint.
#### Scenario: Reconnect
- **WHEN** `presentationEstablished` goes from false to true with the bar open and a query typed
- **THEN** the search runs again and the label follows the new search.

### Requirement: Every match in view is highlighted
While a search is open, the terminal SHALL draw every match in the visible rows with a match colour and the selected match with a second colour, both derived from the theme. A match that ends on a wide character SHALL cover its second cell. A match partly above or below the viewport SHALL be drawn only on its visible cells. Scrolling SHALL update the highlights without any output.
#### Scenario: A one-letter query
- **WHEN** a query matches many cells on screen
- **THEN** each match cell has the match colours, the selected one the selected colours, and the cells of other rows are untouched.
#### Scenario: A wheel scroll with the bar open
- **WHEN** the user scrolls the scrollback and no output arrives
- **THEN** the highlighted rows change with the text.
