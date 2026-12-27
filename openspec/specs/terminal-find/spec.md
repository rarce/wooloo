# terminal-find Specification

## Purpose

How Find in Terminal searches a herdr-core pane: its progress, its highlights, the query each pane remembers, and how far back it reaches.

## Requirements

### Requirement: The find bar shows the search's progress
While the bar is open with a query, it SHALL read the search's own status about every 200 ms and show "Searching…" while the search is incomplete and has found nothing, "N+" while it is incomplete and has N matches, "No results" once it is complete with none, "i of N" when complete with a selected match, and "N results" when complete with no selection yet. With no status at all (nothing searched yet, the pane closed or hidden) it SHALL show nothing: "No results" comes only from a complete status with no matches. It SHALL never say "No results" while the search's total is above zero, nor between an attach and the end of its paint, while the window's search is waiting to start again (that reads "Searching…").
#### Scenario: A long scrollback
- **WHEN** the query matches in a scrollback that takes several steps to search
- **THEN** the label reads "Searching…" or "N+" first and "i of N" once the search is complete.
#### Scenario: Output prunes a match
- **WHEN** output pushes the selected match out of the scrollback
- **THEN** the label's total drops at the next poll without any key press.

### Requirement: The search survives a new attachment and a reconnect
A search the user has open SHALL continue when the pane's attachment is replaced: the old emulator's search is ended and the search runs again on the new attachment once its first paint is complete. When a deeper attachment takes the pane's place at the same output (#561) and a match is selected, the search SHALL go on there with the same match selected, without scrolling; with none selected it runs again. When the connection returns, the bar SHALL run the search again.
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

### Requirement: A search never holds the terminal for long (#484)
The search SHALL read the terminal only while it holds the presentation's lock, in steps that copy a bounded number of cells and search the copy: libghostty allows no reading beside output, so nothing is searched outside the lock. A step SHALL not grow with the history or with the number of matches found before (with a one-letter query, usually under about 3 ms; combining characters cost more, about 7 ms for a step and 10 ms to select a match with a 400×100 screen where every cell has one). The rows on screen SHALL be searched again on every step and every frame of output SHALL make one, so the highlights are always those of the text shown; rows still to be read, after a burst, a resize or a change of screen, follow in further steps about every 16 ms without waiting for output to stop.
The matches SHALL be those of libghostty's own search: bytes exactly, except ASCII letters in either case; across a line that wraps; not in the spaces that end a line (for a query that ends in a space, a run of more than 20,000 blank cells may count as the end of its line); overlapping ones each.
#### Scenario: Output at the scrollback's cap
- **WHEN** a program writes without pause over a full history with a one-letter query open
- **THEN** each frame searches only the new rows and the screen, and the count and the highlights follow every frame.
#### Scenario: A full-screen program
- **WHEN** a program opens the alternate screen and leaves it with the bar open
- **THEN** its screen is searched meanwhile, and the match selected before is selected again.

### Requirement: Each pane remembers its query
The window SHALL remember the query last searched in each pane of each connection, identified by the connection's own id (its store's `contextID`, so that the same pane id on two connections, or a new store at a freed store's address, never shares a query), forget it when the pane leaves the connection's tree and when the window no longer has the connection, and show it, selected, when the bar opens on that pane. With the bar open, moving to a pane that has a query uses it; otherwise the text carries over. Nothing SHALL be searched while the field holds an input method's marked text, and searching SHALL write nothing to the terminal's program (no bytes, no focus report).

### Requirement: The bar says how far the search reaches
Once a search is complete the bar SHALL say "Searched the last N lines", N being the lines the emulator holds (screen and scrollback).

### Requirement: A new find in a pane reaches the history Core keeps (#483)
For a pane of a herdr-core, on this Mac or at the end of an SSH line, attached by this window as the active viewer, when the find bar opens on it (a new ⌘F, never a pane change, a reconnect or a focus change while the bar is already open) and this attachment has not yet been tried, the presentation SHALL try once to attach the pane with `findHistory` lines, which is more than the emulator can hold, so Core's own `history_mb` and the emulator's 10 MB cap are the limits and never the number asked. The try is a candidate: a second attachment of the pane, fed by the stream pass but never drawn, never typed into, never answering Core and never sending a size or focus. It replaces the displayed attachment only when its first paint is complete and it holds MORE scrollback rows than the displayed one with the SAME number of columns. The attach SHALL be asked for off the thread that draws, so output and input of the pane go on until Core answers, and with `resumed`, so the terminal keeps the size another viewer gave it; a candidate whose reply has another size is dropped. A paint that starts again before its end (Core gave the history up halfway) SHALL never be shown. On the alternate screen, in either attachment, nothing is compared: the candidate waits until the program leaves it. Otherwise (fewer or as many rows, other columns, a paint that does not end in time, Core refusing the attach, an error, an event under it) the candidate is dropped and the displayed attachment stays, untouched. Whatever the outcome (except a candidate dropped so as not to lose the person's place, below) the try is spent for that attachment, and the attachment a switch makes (the candidate itself) is born spent: later searches, a new query, and closing and opening the bar make no attach, so a pane that switched is never replayed again by a reopen. A ⌘F while the bar is already open on an untried attachment (after a focus re-attach, for example) counts as opening.
Every other attach of the pane (focus, a size, `reassertSize`, a tab that comes back, a reconnect) asks for the usual history: the pane loses the deeper reach, and a new ⌘F on that new attachment tries again. A pane that is still owed its history (next requirement) is given all that Core keeps in that one step, and the try is spent only then. An open search SHALL continue on the replacing attachment as in "The search survives a new attachment", and "Searched the last N lines" SHALL read the new emulator's lines once its paint is complete.
While a candidate is pending, a resize or a change of the pane's rectangle, a focus change that attaches the displayed pane again, a switch to another tab, the pane leaving the tree and the connection dropping SHALL each drop it and spend the try; closing the bar SHALL drop it too and spend the try, because nobody is searching any more. The same events SHALL end a candidate whose attach Core has not answered: its stream is closed when the answer comes.
The switch SHALL wait until both attachments have received the same output, which their bytes say: the candidate's output after its paint is the end of what the displayed stream brought since the candidate was asked for. Where that end is short, repeats itself or is empty, both streams SHALL also have been quiet for a moment; where only the displayed one brought output, the screens and cursors SHALL also be equal. The rows in view, the selected rows and the row of the selected match SHALL be compared with the text at their place in the candidate, and nothing moves to a row with other text. When all are the same, the switch keeps the scroll position, the selected text and the selected match. The one line feed too many that Core 0.1.23 sends between the history and the screen of a first picture SHALL be dropped, so that no row is there that the program did not print; a picture with any other number of them, and everything after the picture, SHALL be left as it is. Core replays a wrapped line as separate rows, so a copy of one has line breaks after the switch, and a selected match across the end of such a row is not kept. If the switch has not been possible for 2 s, it SHALL be made anyway when no text is selected in the pane, no older match is, and the view is at the bottom or on the newest match, and the search then runs again. An older match, also one on the last screen, SHALL be looked for by its text, whatever rows it is in: when everything from it to the end is the same in the candidate but for blanks and the ends of rows, the switch is made with that match selected and in view, or with the text in view where someone scrolled on from it; a view at the end SHALL stay at the end, where new output is shown, even if the match is then just above it; where a row of the candidate ends within the match, the next newer one is selected and the view stays on the text. At most 4,000 rows are compared. Otherwise the candidate SHALL be dropped after 10 s without spending the try. A paint that starts again, before its end or while the candidate waits, drops it.
The candidate SHALL have its own path: it touches none of the per-pane state of an install (the attachment table, retirement, kitty images and their watcher, held input, focused viewers, sent sizes, the search's restart mark) until it replaces the displayed attachment, and that switch is the only point where that state moves.
#### Scenario: A new find
- **WHEN** the bar opens on a local pane whose attachment has not been tried, and Core has more history than the emulator holds
- **THEN** a candidate attaches, and when its paint ends with more rows (same columns) the pane switches to it in one step with its images and held input; the search (if a query is open) runs on it; the note reads the new, larger N.
#### Scenario: Reading while the history comes
- **WHEN** the view is scrolled back, with or without selected text or a selected match, and the candidate's paint ends
- **THEN** after the switch the same rows are in view, Copy gives the same text and the same match is selected.
#### Scenario: Output on one stream first
- **WHEN** output has reached one attachment and not yet the other
- **THEN** the switch waits; after 2 s it is made anyway if the view is at the bottom with no selection, and an open search runs again.
#### Scenario: A find after a resize
- **WHEN** the pane was resized before ⌘F, so that rows hold other text in the candidate
- **THEN** the older lines come within a few seconds and the search runs again; selected text or a view scrolled by hand stays as it is, and the candidate is dropped after 10 s.
#### Scenario: A query while both attachments are there
- **WHEN** a program asks the terminal something, and one stream brings it before the other
- **THEN** it is answered once.
#### Scenario: Core answers late
- **WHEN** Core takes a while to answer the candidate's attach
- **THEN** the pane goes on drawing output and sending keys, once and in order; if the pane is resized, hidden or closed, or the connection ends, before the answer, the stream is closed when it comes.
#### Scenario: Another viewer's size
- **WHEN** another viewer has the terminal at another size
- **THEN** the terminal keeps that size, and the candidate is dropped.
#### Scenario: A history given up halfway
- **WHEN** Core starts the candidate's paint again before its end
- **THEN** the candidate is dropped, and no surface shows rows with others missing in between.
#### Scenario: Core has no more history
- **WHEN** the candidate's paint ends with the same number of rows or fewer, or with other columns
- **THEN** the candidate is dropped, the displayed attachment stays and nothing is lost.
#### Scenario: A slow paint
- **WHEN** the candidate's paint is late while its bytes keep arriving
- **THEN** it keeps being fed up to a hard limit and is then dropped; the displayed attachment stays and its input is unaffected; no attach with `history: 0` is made for a candidate.
#### Scenario: Core refuses
- **WHEN** Core rejects the candidate's attach
- **THEN** the tree is not invalidated or reloaded, the displayed attachment stays and the try is spent.
#### Scenario: Events under a pending candidate
- **WHEN** the pane is resized or moves, the window's focus changes, another tab is shown, the pane leaves the tree or the connection drops
- **THEN** the candidate is dropped (its stream discarded) and the try is spent.
#### Scenario: Later finds
- **WHEN** the user closes the bar and opens it again, or types another query, in the same pane with the same attachment (including one a switch made)
- **THEN** no attach is made.
#### Scenario: The bar closes during a try
- **WHEN** the bar closes while a candidate is pending
- **THEN** the candidate is dropped and the try is spent.
#### Scenario: ⌘F with the bar already open
- **WHEN** the pane was attached again by a focus change with the bar open, and the user presses ⌘F
- **THEN** that counts as opening: the new, untried attachment is tried.
#### Scenario: Another attach
- **WHEN** after a switch the window changes focus, is resized, returns to the tab or reconnects
- **THEN** the pane attaches with the usual history, and a new ⌘F tries again.
#### Scenario: Held input and an image across the switch
- **WHEN** keys are held for the displayed attachment and it shows a kitty image at the moment of the switch
- **THEN** the keys go out on the new channel in order, and the image is still shown.
#### Scenario: A full-screen app in front
- **WHEN** vim, less or another full-screen program is in front during the try
- **THEN** the candidate's paint carries the main screen's history and the alt screen's current state and modes; held keys go out after `initialModesReady` in order, no resize is sent, and the program is sent nothing by the try. The bar searches the alt screen meanwhile (D1), and the candidate is judged, and the deeper history there, once the program exits.
#### Scenario: An SSH core
- **WHEN** the bar opens on a pane of a core reached through SSH
- **THEN** the older lines come as on a local core, without a limit to the time they take in all: the candidate is dropped after 10 s without a byte. The bar does not say that the search is complete until a history that the pane was owed is in.

### Requirement: The screen comes first, and its history beside it (#561)
An attach to a core reached through SSH SHALL ask for the screen alone (`history: 0`), and so does the second attach of a pane on a local core whose first picture was late. Such a pane is owed its history, a window that only watches as soon as it is active and has attached the pane again: 2,000 lines beyond the rows that it has above its screen when it is asked for, on a second stream, under the rules of a candidate above (the switch that nobody sees, `resumed`, never a history with a hole). On a local core a picture that is in time, and a window that only watches, SHALL keep their single attach with 2,000 lines.
The history SHALL be asked for without anybody asking only when every pane shown has its picture, no key was typed in the window for 0.5 s and the shown panes brought less than 64 KiB in that time; one pane at a time, the focused one first; and never on a line that the histories of the same connection showed to be slow, where 256 KiB take more than a second. One that is all in and only waits to take the pane's place, such as for a full-screen program to end, SHALL NOT hold up the other panes. What counts SHALL be how long a history held the line, dropped ones included: more than a second, or more than half a second twice in a row. One of half a second or less SHALL NOT count. The round trips of a distant machine SHALL NOT count as the line's speed: full reads that follow one another fast show it, one within a second and two over it. A pause SHALL NOT call a line slow whose history shows that. In a history too short to show it, one pause of over a second can. Only bytes that came SHALL call a line slow at once; a silence before a history is dropped needs a second one. Between about 100 and 150 KB/s a stall can make a slow line pass for a fast one. A line SHALL be called fast again only after two histories in a row that were. Scrolling up to the top of what there is, dragging a selection above it, Select All and a new find SHALL ask for it at once on any line. The top of the pane SHALL then say "Loading earlier output…" until it is in or given up, whether or not the terminal prints anything after that.
A view scrolled up for the history SHALL NOT keep it out: where its text has no place in the second stream, the switch is made after 2 s with the view as far from the end as it was, unless an older match of a find is selected: that keeps its own place, as above. Selected text SHALL, except what Select All selected, which SHALL take in the older lines when they come.
While the second stream is not shown, 192 KiB of its credit SHALL be held back, so that after the first 256 KiB Core never has more than 64 KiB of it to send; they are paid when it takes the pane's place.
A history that is refused or cut SHALL be asked for again after 5 s, and one that Core painted anew or whose text had no place after 0.5 s: three times for an attachment, and once more each time someone asks. A resize SHALL drop it, and it is asked for again when the size has been still for 0.5 s. Nothing SHALL be asked for on the alternate screen, until the program leaves it. Typing and closing the bar SHALL NOT drop it.
The attaches of a tab's panes SHALL be sent together, one at a time for each pane, and each stream SHALL be shown and typed into when its own answer is there, whatever the others wait for. The first pane of a tab SHALL wait at most 25 ms for the others to be drawn with it. A pane that Core refuses SHALL be asked for again no sooner than 0.25 s later, and keeps no other waiting; neither does one whose attach is not answered in 10 s, which counts as refused, and whose stream is closed if the answer comes later. An answer that is closed because the pane changed meanwhile is no refusal: the pane is attached again at once. Nothing SHALL be selected in the place of a pane whose picture has not come.
#### Scenario: Four panes on a slow line
- **WHEN** a tab with four panes is shown over a line of 250 KB/s
- **THEN** each pane shows and takes typing as its own screen comes, and the places of the others are empty until then.
#### Scenario: A background window on a very slow line
- **WHEN** a window that only watches shows six panes of a core over a line of 60 KB/s
- **THEN** they ask for their screens alone, so that other calls are answered in time and the connection stays; their histories come once the window is active.
#### Scenario: A pane changes while it is being attached
- **WHEN** Core's answer comes for a size, a tab or a focus that the pane no longer has
- **THEN** that stream is closed, no input goes to it, and the pane is attached again as it is now.
#### Scenario: A tab over SSH
- **WHEN** a tab is shown whose core is at the end of an SSH line
- **THEN** its panes show their screens and take typing without waiting for any history, and then get their histories one by one with nothing moving on screen.
#### Scenario: A slow line
- **WHEN** the first history of a connection held the line for more than a second, or the first two for more than half a second each, whole or dropped by a change of tab
- **THEN** no other is asked for in that connection until someone scrolls past the top, selects everything or opens the bar on the pane, and that pane says that it is loading.
#### Scenario: A fast line to a distant machine
- **WHEN** the machine is 20 to 300 ms away on a line of 400 KB/s or more
- **THEN** every pane gets its history by itself.
#### Scenario: A pane that has printed much
- **WHEN** a pane printed 2,500 lines before its history could be asked for
- **THEN** it gets the 2,000 lines before them.
#### Scenario: A narrower pane
- **WHEN** someone makes a pane with long lines narrower and scrolls to its top before its history is in
- **THEN** the history is shown at the first try, with the view as far from the end as it was.
#### Scenario: An older match in a narrower pane
- **WHEN** someone makes a pane with long lines narrower, goes to the seventh match and stays there while the history comes
- **THEN** the seventh match stays selected and in view, and Return goes to the eighth.
#### Scenario: Select All before the history is in
- **WHEN** someone selects everything, and copies once the older lines are in
- **THEN** the copy has them too.
#### Scenario: Typing while it loads
- **WHEN** someone types while a history is on its way
- **THEN** it is not dropped, and each echo waits behind its first 256 KiB at most, and later behind 64 KiB.
#### Scenario: Another viewer holds the size
- **WHEN** a phone has the terminal at another size
- **THEN** the terminal keeps it, the history is dropped, and Core is asked again no sooner than 5 s later and no more than three times by itself.
#### Scenario: A window in the background
- **WHEN** the window leaves the front with a history on its way
- **THEN** it is dropped, and none is asked for until the window is in front, where its panes attach again with the screen first.
#### Scenario: A reconnect
- **WHEN** the connection returns
- **THEN** the screens come first again, and what was known of the line's speed is forgotten.
#### Scenario: Little or no history
- **WHEN** Core has only a few lines above the screen, or none
- **THEN** the few are brought, and none is asked for again.
