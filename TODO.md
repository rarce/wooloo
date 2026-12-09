# TODO

## Open-source release

- [ ] Before shipping binaries, turn on the hardened runtime (`ENABLE_HARDENED_RUNTIME`), sign with a Developer ID and notarize. Check that the test bundle still loads, since library validation may reject an ad hoc signed bundle. Keep the Sparkle EdDSA key: with it, installed ad hoc copies accept the first Developer ID update.
- [ ] Keep Remote Access's Keychain item readable across updates. The named-tunnel token (`dev.wooloo.remote-access`) is in the login keychain, whose access list trusts the app by its designated requirement; an ad hoc signature's requirement is its cdhash, which changes with every build. Each Sparkle update therefore asks again for Keychain access when Remote Access starts at launch, and an unattended Mac keeps the tunnel down until someone answers. A Developer ID signature gives a stable requirement (team and bundle identifier). Until then, the release workflow appends a note to every release's notes and update dialog, and the README and Remote Access settings say so.
- [x] UI tests for the QUOTAS consent alert and the Remote Access confirmation: `AgentQuotaActivation` and `RemoteAccessModel` are tested, the SwiftUI alert and buttons that call them are not.

## Terminal performance

Measure every change with `scripts/terminal-bench.sh` and `scripts/terminal-e2e.sh` (`WOOLOO_E2E_LOAD=N` to measure under load); see `docs/perf/README.md`. wooloo draws every frame Herdr sends (about 43 fps). On a 113×48 grid, arrival to draw takes about 0.8–1.5 ms at p50 and a keystroke reaches the draw in about 0.8 ms; the display then adds an estimated 12–15 ms at 120 Hz. Kitty images cost wooloo little. A tab switch draws 9–13 ms after the click, a two-pane split streams without dropped frames, and the stream thread no longer stalls under machine load. What remains is mostly Herdr's side and the display refresh.

- [ ] Ask Herdr to keep scrolled patches while graphics are on screen. With Kitty images visible, Herdr 0.9.3 sends a complete surface every frame (about 39 KB at 113×48) plus each new image, 11 times the bytes of the same output without images; wooloo's own cost stays low (draw 0.14 ms at p50, main thread 1.2% busy). See `docs/perf/README.md`, "Graphics". In Herdr's source (v0.9.3), the retained render path sends a complete surface whenever the client's last surface or a changed pane has placements (`src/server/headless/retained_surface.rs`, around lines 376–398 and 516–527), even when the graphics did not change, because a patch (`PaneSurfacePatch`, `src/protocol/wire.rs`) and a scrolled patch carry no graphics. `surface_delta` carries graphics but finds no scrolls, so scrolling output falls back to complete surfaces anyway. An issue is drafted: send the (scrolled) patch when the graphics did not change, or let patches carry the graphics scene behind a capability.
- [ ] Find what limits Herdr to about 43 fps under streaming output. A bare endpoint client that draws nothing receives about 56 frames a second from the same workload, so it is not a fixed cap. In Herdr's source (v0.9.3), renders are at least 16 ms apart (`MIN_RENDER_INTERVAL`, `src/app/mod.rs`), which allows about 56–60 a second. Each client has a render lane of one frame, written by a blocking thread with the system's default socket buffers (8 KB on macOS); a frame rendered while the previous one is still being written is dropped, and the client then gets a complete surface (`src/server/client_transport.rs`, `retained_surface.rs`, `headless.rs`). A larger receive buffer on wooloo's side does not help: an AF_UNIX writer on macOS can queue only its own send buffer, 8 KB, whatever the reader's receive buffer (checked with a socket pair). Next: count complete surfaces received during `ascii` (drops show up as complete surfaces mid-stream) and run Herdr with `HERDR_RENDER_PROF=1`, whose counters include deferred recipients and full renders. An issue is drafted, to post with those numbers.

## Editor

- [ ] Ask Herdr to send popup titles as cells (or with their widths), as it sends pane surfaces, so wooloo no longer repeats ratatui's title layout and the `unicode-width` and `unicode-segmentation` tables, and must regenerate them when Herdr updates those crates. A reviewed [protocol proposal draft](docs/herdr-popup-title-cells.md) specifies server-owned cells, spans, clipping and compatibility. It has not been submitted upstream; retain the fallback until Herdr supports it.

## Explorer

- [ ] Stream transfers between this Mac and SSH machines above 256 MB. Pasting between machines, Download and Upload hold each item's tar archive in memory and refuse one over `WorkspaceFiles.maximumImportBytes` (256 MB). Streaming `tar` between the two processes through a pipe, with progress and cancellation, would lift the cap; an SSH-to-SSH paste would then pipe one `ssh` into the other instead of staging a temporary folder on this Mac.

## Go to File and command palette

- [x] Symbol search across the Space (⇧⌘T, or `#` in Go to File; ⌘T stays New Tab) via `WorkspaceSymbolIndexer`; ⇧⌘O and `@` search only the focused file's outline symbols.
- [x] For SSH walks outside Git, classify linked folders among the paths already listed. One flag per path keeps the result bounded without repeating path names. The explorer shows confirmed directories as folders, and Go to File omits them. Opening an unclassified path still checks its type.
- [x] On a link inspection timeout, stop the worker and its children when the remote host supports process groups for jobs. An uninterruptible filesystem call may remain on the host until the kernel can deliver the pending signal.

## herdr-core terminals

The [herdr-core migration status](docs/herdr-core.md#migration-status) tracks desktop validation, window attachment gaps and the Herdroid migration.

- [ ] Make the terminal panel the only writer of `HerdrStore.isTerminalPanelVisible`. `transitionToTerminal()` (`ContentView`) also sets it to `true`; if the main panel then still shows a document or Search, no `onDisappear` follows, and a herdr-core presentation attaches and focuses terminals nobody sees.
- [ ] Count visible terminal panels per store instead of one `Bool`, if a store can be the active destination of two windows (for example one from `HerdrMetadataPool`). Then a window that puts a document in its main panel would mark the store hidden for the other window too, and that window's herdr-core terminals would detach and take no input.

## Testing

- [ ] Check by hand in the app, against an isolated Herdr session, what PRs #27–#33 and #36 changed but could not drive here (no Accessibility permission): ⌃⌘G and ⌥⌘↑/↓ over CJK, emoji and tabs; the find bar's ⌘G with ⌘U; View > Wrap Lines and its checkmark; the scroll position after a tab switch or relaunch, wrapped and not; resizing, a sidebar and Markdown's split view with wrapping on; a 2 MB minified file with wrapping on; a font or line height change, also with a wrapped document scrolled into a long line (#36); the explorer's "Showing the first N files found" hint on a large remote folder outside Git.
- [ ] Finish `docs/launch-checklist.md` where PR #42's run on a Mac could not: a clean install on an account without Herdr (`~/.config/herdr` absent, no `herdr` on `PATH`) through the included Herdr's first Space, and an update through Check for Updates… with a named tunnel set to start at launch. (Checked there: Codex started in a terminal shows in the Agents list, blocked while it asks to trust the folder; QUOTAS on an SSH Space asks for that machine alone and shows its Codex quota. An agent on an SSH machine's own Herdr does not show in the Agents list, which covers the connected session only.)
