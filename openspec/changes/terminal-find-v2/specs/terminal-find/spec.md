## ADDED Requirements

### Requirement: The find bar shows the search's progress
While the bar is open with a query, it SHALL read the search's own status about every 200 ms and show "Searching…" while the search is incomplete and has found nothing, "N+" while it is incomplete and has N matches, "No results" once it is complete with none, "i of N" when complete with a selected match, and "N results" when complete with no selection yet. With no status at all (nothing searched yet, the pane closed or hidden) it SHALL show nothing: "No results" comes only from a complete status with no matches. It SHALL never say "No results" while the search's total is above zero, nor between an attach and the end of its paint, while the window's search is waiting to start again (that reads "Searching…").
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

### Requirement: Each pane remembers its query
The window SHALL remember the query last searched in each pane of each connection, identified by the connection's own id (its store's `contextID`, so that the same pane id on two connections, or a new store at a freed store's address, never shares a query), forget it when the pane leaves the connection's tree and when the window no longer has the connection, and show it, selected, when the bar opens on that pane. With the bar open, moving to a pane that has a query uses it; otherwise the text carries over. Nothing SHALL be searched while the field holds an input method's marked text, and searching SHALL write nothing to the terminal's program (no bytes, no focus report).

### Requirement: The bar says how far the search reaches
Once a search is complete the bar SHALL say "Searched the last N lines", N being the lines the emulator holds (screen and scrollback).
