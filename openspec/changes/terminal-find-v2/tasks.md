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

## 4. Query memory and edge cases (F7, F8c–f)

## 5. Reach note (F9)

## 6. Archive
