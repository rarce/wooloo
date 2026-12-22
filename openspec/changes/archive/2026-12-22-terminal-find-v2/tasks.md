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
- [x] 7.1 `findHistory` (50,000), `widenTerminalFindHistory()` on the store (local cores only) and the presentation; the bar asks only when it opens on a pane; `Attachment.findTried`; the candidate in `widening[terminal]` through its own `attachCandidate` (none of `attach()`'s install effects), fed by the drain pass, never composed, no `onReply`, no size or focus; the comparison (more rows, same columns); the switch as the one place per-pane state moves.
- [x] 7.2 Candidate deadline (1 s quiet, pushed back while bytes arrive, 10 s hard) and its own failure path: no `invalidateTree`, no `history: 0`, no discarded input. Every event of R5 drops it.
- [x] 7.3 Tests in `CoreFindHistoryTests` and `CoreFindWideningTests` (CI is the first run): a switch with more rows, then no second replay after close and reopen or a new request; no more history is dropped and spends the try; Core refusing keeps the attachment, the tree and spends the try; a paint that never ends is dropped when quiet with no `history: 0` attach; a pending candidate (drain held) is dropped by a resize, a lost focus, another tab, closing the bar and a dropped connection; after a focus re-attach a new find tries again; the verdict and deadline rules (pure).
- [x] 7.3b The rest of 7.3: in `CoreKittyImageTests`, the image stays on every surface across the switch and keys typed before it go out on the old stream and after it on the new one, once each and in order (a held-input hand-over of `draining` is not reachable: a try needs the displayed paint over); in `HerdrStoreCoreTests`, the open search continues on the deeper attachment with the new N in the note, an SSH store is not asked while a local one is, and a pane change and a connection becoming established do not ask.
- [x] 7.4 `core-attach` detail carries `history=` and `candidate=`; `scripts/core-terminal-bench.sh` runs `find-history-*`; docs/perf and docs/herdr-core.md say what a new find costs.
- [x] 7.4b Measure the LONGEST hold of the presentation lock while a candidate's paint is fed (about 5 MB in one drain pass blocks `sendInput` on the main thread): more than a frame means feeding the candidate in slices per pass. **Done on the Mac** ([results](https://github.com/rarce/wooloo/pull/511#issuecomment-7932851617), Mac16,5, core 0.1.23): 1.13 ms at most (80×24, 510 KB in one write) and 1.09 ms at 200×60, so no slices. Measured in the bench's `emulate` stage, not inside the app, and with the default `history_mb`. Not checked: a larger `history_mb`, whose paint is larger, and the memory of the two emulators.
- [x] 7.4c Run `scripts/find-history-mac-checks.sh` on the Mac (it needs Xcode and an installed herdr-core, and starts its own private core, never your sessions): the replay numbers and the longest lock hold of 7.4/7.4b (`build/perf/find-history-*/lock-hold.txt`), and what the core does with `history: 50000`, with output beyond `history_mb`, with queries (XTGETTCAP, kitty graphics, cursor position), focus (1004) and size while a candidate sits beside a displayed viewer (`verdict.txt`, `probe.json`). Paste them in the PR. **Done** ([results](https://github.com/rarce/wooloo/pull/511#issuecomment-7932851617)): `history: 50000` is accepted; of 60,000 lines printed the core kept 2,642, by its `history_mb`; branch (a) of D7 for the queries, only the displayed viewer's FOCUS frames reach the program, and the size does not change.
- [x] 7.5 On the Mac, with the numbers of 7.4 in the PR (draft until then): a real 5 MB history, a new ⌘F finds older lines and the note grows; what Core does with `history: 50000` (clamp or error) and with output beyond `history_mb`; two viewers: with a candidate pending, `printf '\eP+q544e\e\\'`, a kitty graphics query and `\e[?1004h` each answered once, and the focus events counted (decides branch (a) or (b) of D7); the try with vim in front and with a TUI that has the mouse on (keys held then in order, no resize, modes right); a tab switch back to a pane. Deferred, with its own measurement: extending the try to SSH cores needs the replay measured over SSH (time to paint and bytes over a real link) before it is decided. **Done** ([results](https://github.com/rarce/wooloo/pull/511#issuecomment-7932851617)): with 60,000 lines printed, a new ⌘F found lines older than the attach and the note went from 2,051 to 2,648 lines, and a line the core no longer keeps gave "No results"; after a tab switch the note was back at 2,051 and a new ⌘F raised it again; with vim and htop in front the keys arrived once and in order, with no resize. A 5 MB history of real output is out of reach at the default `history_mb`, which these lines fill at about 2,650. The queries and the focus events were checked by the probe of 7.4c, not by hand. Not checked by hand: typing during the try itself (it lasts 0.1 to 0.2 s), exactly whether `mouse=a` stays on, and that closing and reopening the bar asks no second time (an automated test of 7.3 covers it). The try over SSH stays deferred, in `TODO.md`.
