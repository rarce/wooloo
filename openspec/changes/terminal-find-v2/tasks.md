## 1. Progress and survival (F6, F8a/b)

- [x] 1.1 `VTTerminal.searchStatus()` from `ghostty_search_get`; `TerminalSurfaceConnection.findStatus(in:)` and `CoreTerminalPresentation.findStatus`.
- [x] 1.2 Active (pane, query) in the presentation; `retire` ends the old search; `onFindRestart` after `initialModesReady`; the store re-runs the find.
- [x] 1.3 The bar polls, labels from the status, and runs again when `presentationEstablished` returns; the bar stays mounted while the pane exists.
- [x] 1.4 Tests: engine status, label function, retire ends the search, restart after the new paint; the reconnect is covered only by the `runsAgain` predicate (no hosted-view test).
- [x] 1.5 Corrections: `restartFind` validates the active (pane, query) under the lock; `findStatus` reads "in progress" while a restart is waiting; the poll assigns only a changed status.

## 2. All matches in view (F3, F4, F5)

## 3. Pacing (F2)

## 4. Query memory and edge cases (F7, F8c–f)

## 5. Reach note (F9)

## 6. Archive
