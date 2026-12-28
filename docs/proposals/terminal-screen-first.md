# A terminal's screen first, its history beside it

Status: accepted, 2026-12-26, for #561 (part 3 of #559). **All four phases are implemented.** "Today" is wooloo before phase 1. Code references are to `32d2c95a`; the core is herdr-core 0.1.23.

**Measured** marks what a run showed. **Read** marks what the code says. Everything else is reasoning.

## Recommendation

1. **On an SSH core, attach with the screen alone** (`history: 0`), always, without measuring the line first.
2. **Bring the history (2,000 lines) by itself, on a second stream,** once every pane of the tab has its picture and nobody has typed for half a second. One pane at a time, the focused one first. On a slow line (under about 250 KB/s) only the first history of a connection comes by itself.
3. **Scrolling up past the top, a new Find and Select All bring it at once,** without that wait. On a slow line this is the only way.
4. **Pace it:** after its first 256 KiB, at most 64 KiB of history are on their way, so that keys pass.
5. **Swap only when both streams have delivered the same output,** and move the scroll position, the selection and the selected match to their new rows. The person should not see the swap.
6. **On a local core, keep today's single attach.** The second stream is used there only when that attach was late and the pane was left without history.

Today's swap was made for a ⌘F, which moves the view anyway. It can't run by itself as it is: it loses the place, it can stop the pane from drawing, and it can take a history with a hole for a whole one. Those corrections come first (phase 1) and are most of the work.

## What was measured

### First picture and history

Milliseconds from the attach request, median of 3. "Today" is the attach with 2,000 lines, asked for again without history 0.2 s after core's answer. "–" means that the pane ends without history.

| Line (delay each way) | Terminal | Today: picture | Today: history | Screen first: picture | Screen first: history |
|---|---|---:|---:|---:|---:|
| none (local) | plain, 80×24 | 4 | 4 | 3 | 5 |
| | coloured, 120×40 | 22 | 22 | 6 | 25 |
| 10 ms, no limit | plain, 80×24 | 27 | 27 | 28 | 60 |
| | coloured, 120×40 | 176 | 176 | 38 | 218 |
| 50 ms, no limit | `git log -p`, 120×40 | 114 | 114 | 112 | 222 |
| | coloured, 120×40 | 445 | – | 120 | 797 |
| 50 ms, 1 MB/s | `git log -p`, 120×40 | 248 | 248 | 112 | 346 |
| | coloured, 120×40 | 605 | – | 134 | 1,567 |
| 50 ms, 250 KB/s | plain, 80×24 | 742 | – | 121 | 846 |
| | `git log -p`, 120×40 | 656 | – | 123 | 747 |
| | coloured, 120×40 | 1,409 | – | 218 | 5,598 |
| | coloured, 200×60 | 1,553 | – | 366 | 6,301 |
| 150 ms, 60 KB/s | `git log -p`, 120×40 | 2,503 | – | 367 | 2,811 |
| | coloured, 120×40 | 5,144 | – | 753 | 22,990 |

Bytes, to the end of the history:

| Terminal | Screen | 2,000 lines | All that core held | Today on a slow line (250 KB/s) | Screen first |
|---|---:|---:|---:|---:|---:|
| plain, 80×24 | 2 KiB | 150 KiB | 223 KiB | 155 KiB | 155 KiB |
| `git log -p`, 120×40 | 2 KiB | 124 KiB | 191 KiB | 128 KiB | 128 KiB |
| coloured, 120×40 | 24 KiB | 1,282 KiB | 1,388 KiB | 571 KiB | 1,309 KiB |
| coloured, 200×60 | 62 KiB | 1,418 KiB | 1,418 KiB | 593 KiB | 1,483 KiB |

- The coloured text is made up, with a new colour for every word. `git log -p --color` of this repository costs a tenth of it, so an ordinary history fits in one 256 KiB window.
- On a slow line, ordinary text costs the same bytes as today, and today they are thrown away.

**Four panes** opened at once (two of `git log`, one coloured, one plain, 100×30):

| Line | Today: last picture | Screen first | Screen first, calls sent together | All histories |
|---|---:|---:|---:|---:|
| 50 ms, no limit | 588 ms | 460 ms | 126 ms | 1.0–1.4 s |
| 50 ms, 1 MB/s | 1,322 ms | 472 ms | 143 ms | 2.1–2.4 s |
| 50 ms, 250 KB/s | 4,667 ms | 496 ms | 228 ms | 6.7–7.0 s |

`arrange` waits for each attach's reply before it sends the next. A reply waits behind the pictures of the panes before it.

### Typing while the history comes

A key every 100 ms on the shown stream, coloured 120×40, 50 ms each way (echo without load: 107–115 ms):

| Line | How | History | Echo, median | Echo, worst |
|---|---|---:|---:|---:|
| 250 KB/s | credited as today | 5.3 s | 980 ms | 1,099 ms |
| | **at most 64 KiB on the way** | 5.3 s | 203 ms | 1,121 ms |
| | at most 32 KiB | 8.8 s | 140 ms | 1,123 ms |
| 1 MB/s | credited as today | 1.4 s | 249 ms | 338 ms |
| | **at most 64 KiB on the way** | 2.9 s | 123 ms | 313 ms |
| 60 KB/s, 150 ms | at most 64 KiB on the way | 21.9 s | 881 ms | 4,646 ms |

- **The worst case is the first window.** Core sends 256 KiB before it needs credit, and a key's echo waits behind them: 1 s at 250 KB/s, 4.4 s at 60 KB/s. The protocol has no way to ask for less. An ordinary history (plain, 150 KiB) held keys back for 0.5 s, 0.7 s at worst.
- **Closing the stream doesn't help the key.** 245 KiB still came after a close sent at once, and the worst echo was the same.
- A line with its own queue for the history kept the echo at 113–116 ms. That needs a second SSH login: another channel of the shared connection waits in the same TCP queue (reasoning, not measured).

### What a second stream does in core

| Question | Answer (measured) |
|---|---|
| Do both streams carry the same output? | Yes. What the second sends after its picture is, byte for byte, the end of what the first sent, in all 4 captures with output and no repaint. |
| Are the rows the same? | Yes, except **one blank row that core leaves between the history and the screen** (wooloo no longer keeps it, see below). With that rule, 10,589 rows of 4 captures (quiet, output, a 250 KB/s line, wrapped lines) mapped with 0 wrong. |
| Are both at the same output at some moment? | Under output of 20–200 KB/s, at about half of the frames, with at most 109 ms between two such moments. It took 1.6 s to get there once, with coloured output on a 250 KB/s line. At 2 MB/s the longest gap was 0.7 s. |
| Is typed input kept in order across a swap? | Yes: 2,000 keys over 200 swaps arrived once and in order, with the old stream closed right after its last key. |
| Does the program notice? | No focus event when the second attaches or the first closes. A later FOCUS 0 on the second gives the program its `ESC [ O`. |
| **Does it take the terminal's size?** | **Yes.** If a phone had made it 60×20, the second attach makes it 80×24 again. With `resumed: true` it does not, its reply says 60×20, and a key typed on it later takes the size as usual. |
| Output faster than the line? | More than 4 MiB behind, core drops the backlog and sends a new picture **of the screen alone**. In the middle of a history, that cuts it: about 690 lines, a hole of 7,231, and then the end of picture that wooloo waits for. |
| On the alternate screen? | The history of the main screen comes with the picture (150 KiB). When the program leaves, core sends no new picture. |

### What today's swap does

Shown with throwaway tests on the fake core (not committed):

- **The scroll position is lost.** A view at row 127 of 201 went to the bottom of 3,001.
- **The shown pane stands still while core answers the second attach.** `startCandidate` waits for the reply on the thread that draws. Output that arrived meanwhile was still not in the pane 1.5 s later.
- **A cut history is taken for a whole one.** `CoreInitialPaintScanner` accepts the end of the second picture. The pane switched to rows that jump from 976 to 9,000.

## 1. When to open the second stream

| | Always, by itself | Except on fast lines | Only on scroll, Find or Select All |
|---|---|---|---|
| First picture | the same | one round trip and 2–62 KiB saved on fast lines | the same |
| Bytes for each attach | as today for ordinary text | as today | 2–62 KiB |
| First scroll up | works, unless it comes before the history | works | waits: 0.7 s for plain text at 250 KB/s, 5.5 s coloured |
| Typing | up to 1 s late at 250 KB/s, during the first window | the same on slow lines | not touched until someone asks |
| Cost in code | one path | two paths and a measurement that must exist before the first attach | one path, and a wait to show |

**Chosen: by itself on SSH, and at once when asked. On a slow line, only when asked** (decided by the user, 2026-12-26). "Except on fast lines" saves about 30 ms that nobody sees, since the picture is there. "Only when asked" on every line makes everyone wait at the first scroll, to save bytes that wooloo already sends today. On a slow line that wait is the smaller harm: a history there holds up typing for over a second. [Section 3](#3-what-it-costs-on-a-slow-line) has the rule.

What the person notices before the history is there:
- **Scrollbar: nothing.** wooloo draws the indicator only while the view is above the bottom (read, `scrollbackIndicatorRect`).
- **First scroll up:** the view stops at the top of what there is. A small "Loading earlier output…" shows at the top of that pane until the swap. The swap then leaves the view where it is.
- **Find:** the bar searches what there is and says "Searching…" until the history is in. Find asks for 50,000 lines, as today, also over SSH (lifts the limit of `widenTerminalFindHistory`).
- **Select All** starts the history. A copy before it arrives has the rows that were there.

Rejected:
- **Both attaches at once.** It saves one round trip for the history. It puts the first pane's history before the other panes' screens and in front of the first keys. The 200×60 picture came at 575 ms instead of 366.
- **One attach and a longer wait.** Typing waits for the whole history: over 5 s for the coloured 120×40 at 250 KB/s. Already rejected in #561.
- **A history cut to what one window holds,** guessed from the bytes of the screen. An empty screen says nothing about its history, and the pane would need a second swap for the rest.
- **`terminal.read` for the history.** It gives plain text, without colours.
- **Keep the first stream and only graft the history above it.** Scrolling, selection, search and resizing would work across two emulators. libghostty has no call to put rows above (read in the wrapper, `VTTerminal.swift`).

## 2. What the swap must keep

| | Today | Change |
|---|---|---|
| **Scroll position** | Lost: goes to the bottom | Scroll the new emulator to the mapped row |
| **Selection** | Lost: its generation contains the attachment's id (read) | The surface says how rows moved (`from` generation, rows added). `TerminalPaneView.show` moves the anchor and the head instead of clearing them. `selectedText` accepts the old generation for a copy made just before the next surface |
| **Search** | Runs again and selects the newest match (read) | `VTSearch` selects the match at the mapped row, without scrolling |
| **Kitty images** | Kept: `retire(handingOff:)` passes them on, tests exist | Nothing. The snapshot holds every placement, also those whose rows are only in the history (read). Add a test for that case |
| **Typed input, held input, a click half done** | Kept, once and in order | Nothing |
| **Queries, clipboard, echo pacing** | Kept (tests exist) | Nothing |
| **Size** | Taken from another viewer | `resumed: true`, and drop the second stream if its reply has another size |

**The row rule.** With both emulators at the same output, a row `n` rows above the end is `n` rows above the end of the other.

**When they are at the same output:** their bytes say so. What the second stream brings after its picture is, byte for byte, the end of what the first one brings. So each keeps the end of its output since the second attach was asked for:

- The second stream's output is the end of the first one's, over at least 32 bytes that occur nowhere else in what is kept: they are at the same output, and the swap can be made while output goes on.
- It is the end, but short or repeated, or there is none on either: only once both have been quiet for twice the time core took to answer the attach (0.1 to 1 s).
- The second has brought nothing after its picture, and the first has: that output may be in the picture or still on its way. The same wait, and the screens and cursors must be equal. If a query was answered meanwhile, the wait is 1 s, since a second answer would reach the program as typed text.
- Anything else: one is ahead, so wait.

The screens alone don't say it. Output that repeats looks the same ten lines further on, a query is not seen at all, and after a resize the same output can look different.

**Which rows may move:** only those whose text is at its place in the other emulator. The rows in view, the selected rows and the row of the selected match are compared at the swap. After a resize they can differ, because core sends a wrapped line as separate rows and those wrap anew here. They also differ above a place where core once dropped the backlog of the shown stream.

| At the same output | What happens |
|---|---|
| Everything is at its place | Swap at once |
| Only the selected match is not, or the streams are not level | After 2 s, swap and start the search again |
| Selected text or a view scrolled by hand is not | Keep the pane as it is. After 10 s, give the history up; a new ⌘F asks again |

A selection never moves to other text. If the window selected something at the last moment and it is not at its place, the selection goes.

## 3. What it costs on a slow line

- **Only when asked for, on a slow line.** The first history of a connection comes by itself and shows the line's speed. If 256 KiB would take over 1 s at that speed (under about 250 KB/s, 2 Mbit/s), the later ones wait until someone scrolls past the top, searches or selects all, with the "Loading earlier output…" notice until they are in. Otherwise each tab change could hold up the first keys for up to 4.4 s at 60 KB/s. The price is a wait at the first scroll: 0.7 s for plain text at 250 KB/s, 5.5 s coloured.
- **Pace:** the first 192 KiB of credit are held back while the stream is not shown, so core never has more than 64 KiB to send. They are paid at the swap, when the stream becomes an ordinary one with the whole window. #589's threshold (32 KiB) stays: it is half of what is left.
- **Wait until quiet:** no key for 0.5 s in the window, nothing typed before the screen still waiting to be sent, and under 64 KiB received by the shown panes in that time. An agent that redraws its status line does not hold it up. This also protects someone who goes through tabs quickly: no history is asked for that would delay the next tab.
- **While it loads, output comes twice,** once on each stream. That is one more reason not to start under heavy output.
- **Drop it** when the tab is hidden, the pane changes size, focus is lost, the terminal closes or the connection ends, as `reconcileCandidates` does today. **Don't drop it because someone types:** the bytes come anyway.
- **Limits:** today's candidate ends after 10 s in all or 1 s without a byte. On a slow line that throws away what it paid for: the coloured 200×60 takes 6.3 s at 250 KB/s, and about 24 s at 60 KB/s. For a history: no limit in all, 10 s without a byte.

## 4. When something goes wrong

| Case | Rule |
|---|---|
| The second stream is cut, or core refuses it | The shown pane stays. Try again after 5 s, three times at most for each attachment, or when the person asks |
| Output faster than the line | A second start of a picture (`CAN`, `CSI ! p`) drops the stream, at any time until the swap. Try again at the next quiet moment. The shown pane has the hole that it has today |
| The pane changes size | Drop it, and start again when the size has been still for 0.5 s |
| Alternate screen | Don't start there, since nobody can scroll. Start when the program leaves it. If the program enters it meanwhile, keep the stream and judge it afterwards. Today it is dropped as "not more" (read: only the screen's rows count there) |
| Several panes | All pictures first, then one history at a time |
| Reconnect | A new presentation: screen first again. Typed text follows `HeldTerminalInput`, as today |
| Focus comes back | Every pane attaches again (read), so its history comes again, as today. Until then the pane has the screen alone |
| A background window | It only watches. On a local core keep its single attach with 2,000 lines; over SSH it shows the screen alone until it is active (phase 4) |
| Memory | A second emulator (10 MB at most) for one pane at a time |

## 5. Local cores

**Keep the single attach.** Locally, the history was there after 4 ms (plain) and 22 ms (coloured, 120×40), and the screen alone would come after 3 to 6 ms. That is not worth a second attach and a second emulator at every tab change.

When a busy Mac misses the 0.2 s, the pane loses its history today. With this change the pane is simply owed one, and the same second stream brings it. The condition is one for both: **a shown, active pane whose attach had `history: 0` is owed a history.**

## Plan

Each phase is a pull request that is useful without the next.

**1. A swap that nobody sees** (also improves Find on a local core). **Done.**
- `CoreTerminalPresentation.swift`: ask for the second attach off the thread that draws, with `resumed: true`; the check for the same output; the row mapping; no verdict on the alternate screen. `CoreInitialPaintScanner` reports a picture that starts again.
- `HerdrSurface.swift` and `TerminalPaneView.swift`: the selection moves with its rows.
- `Vendor/GhosttyVt/Sources/WoolooTerminalEngine/VTTerminal.swift`, `VTSearch.swift`: scroll to a row, select the match at a place.
- Tests: `CoreFindHistoryTests` (the three failures above, a scrolled view, a selection, a selected match, the seam between the history and the screen, a reply with another size, output during the swap), `CoreKittyImageTests` (an image only in the history), `CoreTerminalInputTests` (scanner), and `resumed` in `FakeCoreServer`.

What the implementation adds to the design:
- **The blank row is never drawn.** Between the history and the screen core 0.1.23 sends one line feed more than the screen has rows (measured, also with a full-screen program, coloured, wide and wrapped rows, and fewer lines than the screen has rows). `CoreHistorySeam` drops that one, and only when exactly that many come right before the screen is cleared, in the first picture; a core that sends as many as it takes is left alone. So the rows of both attachments are the program's, and nothing has to step over a blank one.
- **Two things that core's bytes don't tell stay as they are.** Core leaves out the blank lines that end a history: three or twenty of them give the same bytes as none, so the last line with text is right above the screen. And it sends each row of a wrapped line as a line of its own, so a line that the seam cuts can't be joined: a wrapped one and one that ends at the last column give the same bytes.
- **A search without a selected match starts again** in the new attachment, as today, and selects its newest match. There is no place to keep.
- **The window tells the presentation which rows are selected,** so that their text can be compared.
- **A stream is known by the generation its reply brought,** not by its number: core may give the number to another stream before the caller looks.

One limit remains, and it is Core's: it writes the history row by row, so **a line that had wrapped is several lines in the new attachment**. The rows and the view are the same, but a copy of such a line now has line breaks in it, as it already has after any attach. A selected match that goes over the end of a row is not found again, and the search selects another.

The rule and the mapping were also checked with streams captured from core 0.1.23: with output cut and mixed at random, and after resizes to more rows, fewer rows and other widths. Three of them are test fixtures (`woolooTests/Fixtures/CoreHistory`).

What is left: output that repeats without a pause. The streams count as level only once it changes or stops, and the swap is made after 2 s if nothing is lost by it. Until phase 2 they could also count as level while one was ahead by whole repeats, and a query in just those moments was answered twice (the second stream behind) or not at all (ahead). See phase 2.

**2. Pacing. Done.**
- `CoreConnection.swift`: hold back a channel's credit, and pay it when the channel is shown.
- Tests: `CoreConnectionTests`, with the fake core that enforces the window. Nothing stalls, and the credit in the end equals the bytes.

What it does to repeated output: with its credit held back, the second stream has 64 KiB on the way at most and the shown one 256 KiB, so the second is ahead even more rarely, and behind more often. A query would then be answered twice rather than not at all. It is closed for both: an end that repeats itself (by half or by 32 bytes) no longer says that the streams are level, and they are waited for until quiet. One case can't be told from the bytes: the second stream has brought exactly one repeat since its picture, and the shown one the repeat before it. Core would have to send the second stream first, on one connection.

**3. Screen first over SSH. Done.**
- `CoreFindWidening.swift` grows into the rules for both uses (owed, quiet, order, limits, tries). They stay Foundation-only, with the time as an argument. The speed of a connection's first history is one of them: under about 250 KB/s, the later ones are owed until someone asks.
- `CoreTerminalPresentation.swift`: `history: 0` for an active attach to a machine, the requests from scrolling and Select All, the notice. `HerdrConnection.swift`: Find over SSH.
- Tests: `CoreFindWideningTests` for the rules, the slow line included; `HerdrStoreCoreTests` for SSH and local. `testAPaneOfAnSSHCoreIsNotAskedForADeeperAttach` holds today's rule and changes.
- `docs/herdr-core.md` and `openspec/specs/terminal-find`: the new reach over SSH.

What the implementation adds to the design, or does otherwise:
- **The rules are three small values** beside `CoreFindWidening`: `CoreHistoryDebt` (what a pane is owed, its tries and who asked), `CoreHistoryTurn` (whose turn it is) and `CoreLineSpeed`.
- **The speed is that of the first window only,** which core sends without waiting for credit. After it, pacing limits the stream to 64 KiB for each round trip, and a fast line with a long delay would look slow. A history that someone asks for measures the line again, and so does one that is dropped halfway: someone who goes from tab to tab on a slow line sees none of them whole.
- **What counts is how long a history held the line,** from its first bytes to its last. Over a second is slow, at once. Over half a second is slow if the next one says so too. Two things keep a fast line from being called slow:
  - TCP starts slowly, also after a pause, so over 300 ms of round trip a history can take 0.9 s on a line of 5 MB/s, as long as on one of 100 KB/s. But ssh hands over what comes in reads of 32 KiB, and on the fast line two of those come one after the other at some point. One such pair, faster than 256 KiB/s, says that the line is fast; it takes two where the history held the line for over a second. The last read doesn't count: it isn't full, and part of it can have come with the one before.
  - Two are needed there because one stall on a slow line, such as a lost packet, brings two reads together. The recordings at 60 KB/s with one such stall put in each history, at each place in turn: 1 tab came by itself in 31 of 36, and 2 in the other 5. Before, it was 12 of 36, and all four in 11. **At 100 and 150 KB/s this doesn't help,** since a history there holds the line for just under a second: with a stall in every history, all four came by themselves in 13 of 28 and 22 of 28; with one in a single history, in about one of ten.
  - Only bytes that came can call a line slow at once. A silence before a history is dropped counts as time that it held the line, but takes a second history to decide.
  - A pause counts like any other time. A fast line shows two quick reads in most histories, so it does no harm there. In a short history there are too few reads: one pause of over half a second then raises a doubt, and one of over a second calls the line slow, until two histories say otherwise.
  - A line called slow is called fast again only after two histories in a row that say so. Text that compresses well comes fast over any line.
- **The rule was chosen with recordings, not with a model** (`woolooTests/Fixtures/CoreHistory/ssh-arrivals.json.xz`, judged by `CoreFindWideningTests`): 440 histories over real ssh with compression, from core 0.1.23 in a container limited to 60, 100, 150, 400, 1,000 and 5,000 KB/s with 20, 100, 200 and 300 ms of round trip, for text that ssh makes a quarter smaller and text that it makes ten times smaller or more. An earlier rule had been chosen with a model whose data came in single frames of 16 KiB. Over ssh they come in twos, so it took the second of a pair for a fast stretch, and called a line of 60 KB/s fast.

  How many of four tabs brought their history by themselves, with wooloo's own code over that ssh (2026-12-27; base64, 139 KiB each, 71×34):

  | Line | 20 ms | 100 ms | 200 ms | 300 ms |
  |---|---|---|---|---|
  | 60 KB/s | 1 | 1 | 1 | 1 |
  | 100 KB/s | 2 | 2 | 2 | 1 |
  | 150 KB/s | 2 | 2 | 2 | 2 |
  | 200, 250 and 300 KB/s | – | 4 | – | 4 |
  | 400, 1,000 and 5,000 KB/s | 4 | 4 | 4 | 4 |

  At 200 KB/s this text comes at 260 KB/s once ssh has expanded it, which is the limit. Going from tab to tab 0.6 s into each history, eight times, asks for one or two at 60 to 150 KB/s and for all eight at 1 MB/s and more. Text that compresses to a tenth came by itself in all four tabs at 60 KB/s and 100 ms too: it holds the line for 0.1 to 0.3 s.
- **What the rule leaves alone:** a history that holds the line for half a second or less. On a line of 60 KB/s that is one of up to about 50 KiB, so tabs with short histories bring them by themselves.
- **A find during the usual history doesn't start over.** The usual one is shown when it is in, and the rest follows on another stream.
- **Closing the find bar** ends the find's own replay, as before. The pane is still owed its 2,000 lines, and a usual history on its way goes on.
- **A find whose replay core cut** (over 4 MiB behind) falls back to the usual history.
- **What is asked for is 2,000 lines beyond those that the pane has above its screen,** since core counts from the end. A pane that printed more than 2,000 lines before its turn would otherwise get back only what it printed.
- **Who scrolled up for the history gets it, even where its lines wrap elsewhere.** After a pane is made narrower, the text of a scrolled view can be at another place in the new attachment, and the swap would be refused each time. After 2 s it is made anyway, with the view as far from the end as it was. Selected text, and a view scrolled for another reason, still refuse it.
- **An older match of a find keeps its place there too,** also on the last screen, where nothing is scrolled. After the same 2 s it is looked for by its text: everything from the match to the end, without blanks and without where the rows end, must be the same in the new attachment. That takes 4 ms at most (4,000 rows, a Release build). The match stays as far below the top of the view as it was, except at the end of the output: there the view stays at the end, and the match can be just above it. It keeps its number unless rows that end within other matches change the count. Three limits remain:
  - Where a row now ends within the match itself, it is no match there. The view stays on its text, and the next newer match is selected, so Return goes on to the same older one.
  - Where the text differs, or there are more than 4,000 rows after the match, the pane stays as it is. The history is given up after 10 s and asked for again, three times.
  - The newest match has no place to keep: the search starts again, and selects the newest.
- **A history that is in, and waits for a full-screen program to end, doesn't hold up the other panes.**
- **Asking doesn't skip the wait after a failure** (5 s, or 0.5 s after a repaint). A scroll wheel asks many times a second, and would otherwise do the same to core. The notice stays until the history is in or given up.
- **"At once" is the next pass of the loop.** A history that comes by itself starts up to 0.25 s after its half second of quiet.
- **What is owed may be a few lines.** For a find, "more" means more than a screenful. Here one row more is enough.
- **Select All takes in the older lines that come after it,** and a copy has them. It keeps no place, so it never refuses a swap. Output that comes later is not selected, as before.
- **Dragging a selection above the first row asks for the history** too, once in each drag, and goes on when it is in.

**4. Panes that don't wait for each other**
- `arrange` sends the attaches of a tab together and installs each as its reply comes. This gives 228 ms instead of 496 for four panes at 250 KB/s, and helps without a history too. It touches the order of installs, so it goes last and alone.

What the implementation adds:
- **The loop waits for no attach.** `CoreConnection.begin` sends the call and `take` has its reply later. Each pane has at most one on its way, also when the window comes back or a late picture is asked for again, and is checked when it arrives as before: a stream for another size, tab or focus is closed.
- **Panes that come together show together.** The first pane of a tab waits up to 25 ms for the others. On a slow line the tab then shows with the places of the others empty, each filled as its picture comes.
- **The question how far core's events are,** which text that waits for a pane needs, holds up no pane either.
- **What waits for core in the loop comes after the panes:** a watcher for the images of the tab that was left starts once no attach is on its way.
- **A refused pane is asked for again after 0.25 s,** the pace it had before, since its answer now wakes the loop at once.
- **A window that only watches asks for no history over SSH.** Its panes ask together too, and core answers at once with all their histories, behind which every other call waits: with six panes of text that doesn't compress at 60 KB/s, a call made a second later took 14 s (4.1 s with one attach at a time), and calls are given up after 10. One at a time would keep the history, but each pane would wait for the ones before it again. The window gets its histories as any other once it is active; until then it can't be scrolled back.
- **An attach that is not answered in 10 s counts as refused,** instead of ending the connection. Where the whole connection hangs, the read of the tree that follows ends it, 10 s later than before.
- **A pane without a picture keeps the others' histories from coming by themselves,** as in phase 3, also when core refuses it again and again. Asking for them works.
- **A late picture that comes while it is asked for again is kept,** and the second stream is closed.

**Size:** about 500 lines of code and 700 of tests, most of both in phase 1 (an estimate). **Risk:** medium. A swap happens today only after a ⌘F on a local core, and would happen after every attach over SSH. Phase 1 is where a mistake would show, as a view that jumps or a wrong copy. Phases 2 and 3 can be reverted alone.

## Acceptance

With the line of 50 ms each way and 250 KB/s, and the terminals above:

Checked on 2026-12-26 with wooloo's own code: `CoreTerminalPresentation` and `CoreConnection` in a test (Debug build) against a private core 0.1.23, with a transport that simulates the line. Times end when the surface with the picture is composed; drawing is not in them. A checked box was measured so, or is held by a test where that is said.

- [x] First picture within 300 ms at 120×40 and 450 ms at 200×60, in 5 of 5 rounds. No pane is left without a way to its history. **Measured:** 124–129 ms (git log, 120×40), 216–231 ms (coloured, 120×40), 131–138 ms (git log, 200×60), 371–377 ms (coloured, 200×60).
- [x] Four panes: the last picture within 600 ms after phase 3, and 300 ms after phase 4. **Measured:** 476–510 ms in five rounds after phase 3. For phase 4 on 2026-12-27, medians in a Release build before and after, from the change of tab: 482 and 246 ms at 250 KB/s (five rounds, at most 252), 457 and 154 ms at 1 MB/s, 454 and 136 ms without a limit, 82 and 42 ms at 5 ms each way. The first of the four shows at 176 ms at 250 KB/s, and with the last on the faster lines.
- [x] A key typed every 100 ms while a coloured history loads: median echo under 250 ms. No echo later than the first window takes (256 KiB at the line's speed) plus 150 ms. **Measured:** median 226 ms and at most 1,086 ms at 120×40, 221 and 1,085 ms at 200×60 (limits 250 and 1,199); 115 to 131 ms without a history. At 1 MB/s 125 and 292 ms. No key was lost.
- [x] No history is asked for within 0.5 s of a key, or before every pane of the tab has its picture. **Tests,** and none came while a key was typed every 100 ms.
- [x] Slow line (measured before the rule changed; see the table below for the new one): after a first history that shows under about 250 KB/s, no other is asked for by itself in that connection, whatever tabs are opened. Scrolling past the top, a new Find and Select All each bring it, with "Loading earlier output…" until it is in. On a faster line every pane gets its history by itself. **Measured:** at 250 KB/s none of three more tabs asked in 4 s; a scroll brought theirs in 0.8 s (git log), 1.3 s (plain) and 4.9 s (coloured, 200×60), with the notice. At 1 MB/s all three came by themselves. Find and Select All are held by tests.
- [x] Across a swap, with and without output: the same text at the same place in a scrolled view, the same copied text (except for line breaks in lines that had wrapped), the same selected match, the same images. No surface shows the pane empty. **Tests** of phase 1; no empty surface in the measurements.
- [x] The shown pane draws output within 50 ms while the reply of the second attach is held back. **Measured** with the fake core: 1–5 ms from the output's arrival to the surface, 20 times. A test holds that it draws and that keys go out meanwhile.
- [x] A history cut by a repaint is never shown. **Test.**
- [x] A size set by another viewer stays until the person types or focuses here. **Test,** with the fake core.
- [ ] A local core makes the same attach calls as today when its picture is in time: **measured,** one attach with 2,000 lines for each tab. Four panes on a local core take the same with phase 4: 122 and 121 ms until the last (30 rounds, Release). `scripts/core-terminal-e2e.sh tabs` does not get slower: not run, since it opens a window.

What only a real line or a person can say: SSH's own buffers, which can be larger than the 256 KiB assumed here; losses; a line whose speed changes; and whether the notice and the late history feel right.

## Decision

**On a line so slow that a history holds up typing for more than a second, it comes only when asked for** (the user, 2026-12-26). The rule is in [section 3](#3-what-it-costs-on-a-slow-line), and it is part of phase 3.

## How the figures were taken

- **Core:** hc 0.1.23 on this Mac (macOS 26.6.2, arm64), in a private session with its own configuration, state and socket directories, removed afterwards. Terminals had 3,000 lines. "All that core held" is limited by that, or by `history_mb` (5 MB) for the coloured 200×60.
- **Line:** a Python client of `hc connect` with a simulated line in between: a send buffer, a speed limit, and a delay each way. The buffer was 256 KiB for the pictures and 1 MiB for the pacing table. Its speed was checked (250,018 and 1,001,463 bytes/s for 250 KB/s and 1 MB/s). The client credits as #589 does. The 60 KB/s line was not checked that way.
- **"Today" and the other ways are sequences of calls** that this client makes in the order wooloo does. The app itself was not measured on a slow line. Its own time to draw comes on top: 4 to 5 ms for a tab in `docs/perf/README.md`.
- **Rows and mapping:** the captured streams, fed to wooloo's own emulator (`VTTerminal`).
- **Load:** other builds kept the load average between 80 and 270 on 16 cores. The figures without a speed limit are the noisy ones; three rounds are few. At 1 MB/s and less, the slowest first picture of screen first was within 25 ms of its median.
- **Not measured:** a real SSH line with its own buffers and losses, the app with a person in front, memory during a swap, and a history over 1.5 MB (`history_mb` raised).
