## Why

Find in Terminal (Pane → Find in Terminal, ⌘F) searches the pane's local libghostty emulator, but it is thinner than herdr-app's: it highlights only the selected match, ends when the bar's pane changes or the stream is replaced, shows only a final "i of N", forgets the query when the bar closes, and its pacing was never measured with the 10 MB scrollback that #472 made real. The design is `.herdr/designs/terminal-find.md` ("v2 consensus changes" F1–F10); F1 (the 10 MB scrollback) shipped in #472.

## What Changes

Delivered in five steps, one commit each:

1. **Progress and survival (F6, F8a/b).** `findStatus(paneID)` reads total, selected index and status from `ghostty_search_get` (which does not read the terminal). The bar polls it every ~200 ms and says "Searching…", "N+", "i of N" or "No results". The presentation keeps the window's active (pane, query), ends the search on the emulator of a retired attachment, and starts it again once the new attachment's first paint is complete. The bar runs the search again when the connection comes back.
2. **All matches in view (F3, F4, F5).** Every match in the viewport is highlighted at compose time, with per-row sorted spans, a match colour and a selected-match colour derived from the theme, clipped to the visible rows, clamped at either end, and extended over the spacer of a wide character.
3. **Pacing (F2).** #472's pacing stays; `find()`'s sleeps keep the lock duty at or below 25%. Measured against main: a hot one-letter query, 10 MB of scrollback, the bar open, typing latency.
4. **Memory and edges (F7, F8c–f).** The query is remembered per (connection, pane) in the window model, pruned on tree updates. The alternate screen, a closed pane, a pruned match, IME marked text and focus are handled.
5. **Reach note (F9).** The bar says "Searched the last N lines".

Out of scope: case, regex and whole-word options, the TUI backend, searching deeper than the emulator holds.

## Capabilities

### New Capabilities
- `terminal-find`: what Find in Terminal shows and when it searches.
