## Context

One live libghostty search per window stays (F7): a live search follows every write, so a pane that is not searched has no handle. libghostty 1.0.1 matches bytes exactly except ASCII letters, which are case-insensitive, and has no other options.

## Decisions

### D1. The label comes from the search, not from the last find (a nil status shows nothing)
`ghostty_search_get` never reads the terminal, so the bar polls `findStatus(paneID)` (total, selected index, status) every ~200 ms while it is open and has a query. The label is a function of that status: incomplete with no matches "Searching…", incomplete with matches "N+", complete with none "No results", otherwise "i of N". "No results" comes only from a complete status with no matches; with no status at all (nothing searched yet, the pane closed or hidden) the label is empty. The same poll shows a match that output pruned, and total > 0 never reads "No results" (the alternate screen's results replace the main screen's on the next feed).

### D2. The presentation owns the active (pane, query)
`find()` records it, `endFind()` clears it. `retire` ends the search on the emulator it retires (a re-attach from kitty `replace()`, a focus change or a panel toggle). Once the replacement attachment's paint is complete (`initialModesReady`) the presentation reports the pane to its `onFindRestart` handler, which the store answers with `restartFind`. The restart crosses a global-queue hop and a main-actor hop, so it is validated where it runs: `restartFind` returns nil, under the presentation's lock, unless `activeFind` is still exactly that (pane, query). A search the bar ended, or a newer query, therefore cannot be overtaken by a restart that was put off on the way. Until the new paint ends, `findStatus` reports the search as in progress (total 0, incomplete) so the bar says "Searching…" and not "No results". On a reconnect the presentation is a new object: the bar, which stays mounted while the pane exists, runs the search again when `presentationEstablished` goes false → true.

### D3. Highlights at compose time
Spans are built once per frame per attachment, sorted per row, and applied to the cell colours before the frame is emitted, so row fingerprints redraw only the rows whose spans changed. `find()` marks the attachment dirty explicitly because a search can finish or change with no new frame.

### D4. Pacing
A feed under the lock costs 18–20 ms with 10 MB and a hot one-letter query. After a feed slower than 3 ms, frames feed at most every ~100 ms and reuse the list in between (`followMatch` already does this, with a staleness bound); `find()` sleeps at least 3× a step between steps.

### D5. The colours read in every theme
`FindColors` picks each text colour from the actual background (the theme's foreground or background, black or white, whichever reads best: 4.5:1 is always reachable with black or white), raises the yellow share of the match background until it stands out from the plain background (1.5:1), picks the selected background as the theme colour furthest from the match background, and gives the selected match bold and underline so colour is not the only cue. A test loops over every bundled theme.

### D6. The window's search stays on a pane that is hidden
A retire without hand-off (another tab, a zoom, the panel toggled) keeps `activeFind` and arms the restart for the pane's next attach; a hidden pane has no status, so the bar shows nothing meanwhile (the zoom comes from `backend.zoomedPane(in:)`, read by `arrange()`, so another client's zoom hides a pane the same way; a hidden pane answers nil, which the bar shows as ""). The search ends with the bar, with a find in another pane, or when the terminal leaves the tree.

## Risks

- `spans` are rebuilt only when the feed count changes (or the grid size or a find step says so), not on every frame. While feeds are put off, the highlights of all matches stay on the rows of the last feed as the text scrolls, for up to max(1 s, 10× a feed), and the selected match moves by `followMatch`'s own place, so it can drift differently from the others until the next feed. `composeForBenchmark` always calls `refreshMatches`, which the drain does only after a feed.
- The viewport match list is read from libghostty only inside a feed and cached; the spans change only with the feed count, so nothing reads the list while a feed is pending (a scroll forces a feed).
- Streaming at the scrollback cap (80-column log lines, a one-letter query) reproduces the slow feeds: 15–50 ms each, a hold of the lock that long. Deferral keeps them to 4–6 in 5 s at 2000 lines/s (the 1 s staleness bound), and 16–20 at 200 lines/s; a frame that carries one costs 15–50 ms, every other frame 0.6–3 ms.

- Between feeds the highlights can lag: while a slow feed is put off (up to max(1 s, 10× a feed) with output flowing) the match list is the one of the last feed, so text that output scrolled meanwhile is highlighted where it was. The selected match always behaved so. A scroll feeds at once. libghostty says grid references are valid until the terminal changes; `testReadingTheViewportMatchesWhileOutputFlowsAndFeedsArePutOff` reads the list every frame for 3 s with a 20 KB scrollback, a hot query and put-off feeds, and every match stays inside the viewport without a crash.

- The poll takes the presentation lock for a read: it can wait for a feed. It runs off the main thread.
- A restart after a re-attach selects the newest match again and scrolls to it.
- The poll keeps running while the window is hidden (a few lock reads a second; it stops when the bar closes or the query is empty).

- The long holds are not new: on `main`, with the same search open, the same scenario holds the lock 14 / 43 / 7 / 54 ms (200 and 2000 lines/s, 80×24 and 200×60) against 13 / 45 / 7 / 58 ms here. `sendInput` and `resize` take the same lock from the main thread, so a hold of that length can delay a key or a resize that arrives during it; a follow-up should feed outside the lock.
