## 1. Progress and survival (F6, F8a/b)

- [x] 1.1 `VTTerminal.searchStatus()` from `ghostty_search_get`; `TerminalSurfaceConnection.findStatus(in:)` and `CoreTerminalPresentation.findStatus`.
- [x] 1.2 Active (pane, query) in the presentation; `retire` ends the old search; `onFindRestart` after `initialModesReady`; the store re-runs the find.
- [x] 1.3 The bar polls, labels from the status, and runs again when `presentationEstablished` returns; the bar stays mounted while the pane exists.
- [x] 1.4 Tests: engine status, label function, retire ends the search, restart after the new paint; the reconnect is covered only by the `runsAgain` predicate (no hosted-view test).
- [x] 1.5 Corrections: `restartFind` validates the active (pane, query) under the lock; `findStatus` reads "in progress" while a restart is waiting; the poll assigns only a changed status.

## 2. All matches in view (F3, F4, F5)

## 3. Pacing (F2)

- [x] 3.1 #472's pacing stays (a feed after a slow one waits for quiet or its staleness bound; a scroll always feeds); `find()`'s rest between steps is `findPause`, at least 3× the step, so the lock duty is at most 25% (tested).
- [x] 3.2 `CoreTerminalBenchmarks.testTypingWithAHotSearchOpen`: typing into a full 10 MB scrollback with a one-letter query open, at 80×24 and 200×60, against the same without a search; A/B against main in the PR.

- [x] 3.3 Review corrections: contrast of the colours in every theme (D5), the stress test of reading the list while feeds are put off, the wheel test compares rows with the query, the window's search stays on a hidden pane (D6, tests for the panel, a tab and a zoom).

- [x] 3.4 Bench scenarios: typing while the index runs, and streaming 200 and 2000 lines/s at the cap (p95, p99, max, longest hold); the list read under put-off feeds is shown safe (eviction asserted, fresh ranges are an "e", MallocScribble and GuardEdges run).

## 4. Query memory and edge cases (F7, F8c–f)

- [x] 4.1 `TerminalFindQueries` in the window model, keyed by (connection, pane), pruned when the connection's panes change; reopening the bar shows the pane's query selected, a pane change uses the new pane's own query or carries the text over.
- [x] 4.2 A nil status (the pane closed) clears the label instead of reading "No results"; the label never says it while the total is above zero (alternate screen).
- [x] 4.3 No search while the field has marked text (IME); searching writes nothing to Core (no bytes, no focus frame); a pruned match leaves the count (small cap); Escape's return of the keyboard is covered by the existing focus test.

- [x] 4.x (#485) The queries are keyed by the connection's `contextID`, not `ObjectIdentifier(store)`: pane ids repeat across connections and a freed store's address is reused. The window forgets a connection's entries when it leaves `destinations.stores` (`TerminalFindQueries.keep(connections:)`).

## 5. Reach note (F9)

- [x] 5.1 The bar says "Searched the last N lines" once the search is complete, N the emulator's scrollback rows.
- Follow-up issue (for the lead to file): on the first ⌘F in a pane, re-attach that pane with a bigger `history`. It keeps positions, reuses the re-attach restart (F8a), and replaces the `terminal.read` idea.

## 6. Archive
- [x] 6.0 Final corrections: a resize forces a feed (viewport key holds the size); the queries are pruned only with a loaded, non-empty tree; a find put off by marked text runs when it commits; the reach note uses the locale's thousands separator. Tests: `testAResizeAfterASlowFeedForcesAFeedAndNewMatches`, `testAnEmptyOrMissingTreeForgetsNoQuery`, `testTheBarRestoresAndCarriesQueries`, `testAFindPutOffForMarkedTextRunsWhenItIsCommitted`, `testTheBarSaysHowFarTheSearchReaches`.

## 7. Reach older history (#483)
- [ ] 7.1 `findHistory` (50,000) and `widenHistory(in:)` on the presentation and the store; the bar asks on open, on `established` and on a pane change; `arrange` performs it through `replace`, which carries `history`; the 2 MiB guard.
- [ ] 7.2 Tests: asked once per attachment (a second request, a new query and a reopen make no attach), a resize or a focus change keeps the depth, the guard skips a full emulator, a refused attach keeps the attachment, a reconnect asks again, the open search continues after the new paint and the note reads the new N.
- [ ] 7.3 `core-attach` detail carries `history=`; `scripts/core-terminal-bench.sh` runs `find-history-*`; docs/perf and docs/herdr-core.md say what the first find costs.
- [ ] 7.4 On the Mac: the numbers of 7.3 in the PR (draft until then), and a manual check with a real 5 MB history that the first ⌘F finds older lines and the note grows.

