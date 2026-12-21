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

### Requirement: The first find in a pane reaches the history Core keeps (#483)
For a pane of a local herdr-core, when the find bar opens on it (or on it again after a reconnect, or moves to it), the presentation SHALL try once to attach it with `findHistory` lines, which is more than the emulator can hold, so Core's own `history_mb` and the emulator's 10 MB cap are the limits and never the number asked. The try is a candidate: a second attachment of the pane, fed by the same stream pass but never drawn and never typed into, that replaces the displayed attachment only when its first paint is complete and it holds MORE scrollback rows than the one it replaces. Otherwise (fewer or as many rows, a paint that does not end in time, Core refusing the attach, an error) the candidate is dropped and the displayed attachment stays, untouched. Whatever the outcome, the pane is not tried again in that presentation: later searches, a new query, closing and opening the bar and moving between panes make no attach. A pane on an SSH core is not tried (deferred decision: it needs the SSH measurement), and its note is unchanged.
A later attach of a pane the try replaced (focus, a size, a tab that comes back) SHALL ask for `findHistory` straight away, so the reach is kept and no second paint is needed; a pane the try did not replace keeps asking for the usual history. A new presentation (after a reconnect) forgets all of it and the bar tries again. An open search SHALL continue on the replacing attachment as in "The search survives a new attachment", and "Searched the last N lines" SHALL read the new emulator's lines once its paint is complete.
#### Scenario: The first find
- **WHEN** the bar opens on a local pane attached with the usual history, and Core has more history than the emulator holds
- **THEN** a candidate attaches, and when its paint ends with more rows the pane switches to it in one step with its images, size and held input; the search (if a query is open) runs on it; the note reads the new, larger N.
#### Scenario: Core has no more history
- **WHEN** the candidate's paint ends with the same number of rows or fewer (output since the attach filled the old emulator beyond what Core keeps)
- **THEN** the candidate is dropped, the old attachment stays, and nothing is lost.
#### Scenario: A slow paint
- **WHEN** the candidate's paint is late, up to a hard limit, while its bytes keep arriving
- **THEN** it keeps being fed; past the limit it is dropped and the displayed attachment stays, with its input unaffected; no attach with `history: 0` is made for a candidate.
#### Scenario: Core refuses
- **WHEN** Core rejects the attach of the candidate
- **THEN** the tree is not invalidated and reloaded, the displayed attachment stays and the try is not repeated.
#### Scenario: Later finds
- **WHEN** the user closes the bar and opens it again, or types another query, in the same pane, or the first try ended in any way
- **THEN** no attach is made.
#### Scenario: Another attach after a switch
- **WHEN** the pane was replaced by the candidate and later the window changes focus, is resized or returns to the tab
- **THEN** the new attach asks for `findHistory` directly.
#### Scenario: A reconnect
- **WHEN** the connection returns with the bar open on the pane
- **THEN** the new presentation attaches the pane with the usual history and the bar tries once more.
#### Scenario: A full-screen app in front
- **WHEN** vim, less or another full-screen program is in front during the try
- **THEN** the candidate's paint carries the main screen's history and the alt screen's current state and modes; held keys go out after `initialModesReady` in order, no resize is sent, and the program is sent nothing by the try. The bar searches the alt screen meanwhile (D1), and the deeper history is there when the program exits.
#### Scenario: An SSH core
- **WHEN** the bar opens on a pane of a core reached through SSH
- **THEN** no attach is tried and the note keeps reading "Searched the last N lines".
