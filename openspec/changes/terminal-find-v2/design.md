## Context

One live libghostty search per window stays (F7): a live search follows every write, so a pane that is not searched has no handle. libghostty 1.0.1 matches bytes exactly except ASCII letters, which are case-insensitive, and has no other options.

## Decisions

### D1. The label comes from the search, not from the last find
`ghostty_search_get` never reads the terminal, so the bar polls `findStatus(paneID)` (total, selected index, status) every ~200 ms while it is open and has a query. The label is a function of that status: incomplete with no matches "Searching…", incomplete with matches "N+", complete with none "No results", otherwise "i of N". The same poll shows a match that output pruned, and total > 0 never reads "No results" (the alternate screen's results replace the main screen's on the next feed).

### D2. The presentation owns the active (pane, query)
`find()` records it, `endFind()` clears it. `retire` ends the search on the emulator it retires (a re-attach from kitty `replace()`, a focus change or a panel toggle). Once the replacement attachment's paint is complete (`initialModesReady`) the presentation reports the pane to its `onFindRestart` handler, which the store answers with `restartFind`. The restart crosses a global-queue hop and a main-actor hop, so it is validated where it runs: `restartFind` returns nil, under the presentation's lock, unless `activeFind` is still exactly that (pane, query). A search the bar ended, or a newer query, therefore cannot be overtaken by a restart that was put off on the way. Until the new paint ends, `findStatus` reports the search as in progress (total 0, incomplete) so the bar says "Searching…" and not "No results". On a reconnect the presentation is a new object: the bar, which stays mounted while the pane exists, runs the search again when `presentationEstablished` goes false → true.

### D3. Highlights at compose time
Spans are built once per frame per attachment, sorted per row, and applied to the cell colours before the frame is emitted, so row fingerprints redraw only the rows whose spans changed. `find()` marks the attachment dirty explicitly because a search can finish or change with no new frame.

### D4. Pacing
A feed under the lock costs 18–20 ms with 10 MB and a hot one-letter query. After a feed slower than 3 ms, frames feed at most every ~100 ms and reuse the list in between (`followMatch` already does this, with a staleness bound); `find()` sleeps at least 3× a step between steps.

## Risks

- The poll takes the presentation lock for a read: it can wait for a feed. It runs off the main thread.
- A restart after a re-attach selects the newest match again and scrolls to it.
- The poll keeps running while the window is hidden (a few lock reads a second; it stops when the bar closes or the query is empty).
