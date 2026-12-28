# TODO

## Open-source release

- [ ] Decide whether to move releases to a Developer ID signature with the hardened runtime (`ENABLE_HARDENED_RUNTIME`) and notarization. Releases are signed with wooloo's own certificate (`scripts/sign-release.sh`), not ad hoc. A Developer ID would change the code identity once more, so users would grant folder, Keychain and notification access again one time. That conflicts with CLAUDE.md's "never replace that certificate", so the maintainer decides first. If it goes ahead: check that the test bundle still loads, since library validation may reject a bundle signed with another identity, and keep the Sparkle EdDSA key, so installed copies accept the first Developer ID update.

## Terminal performance

Measure every change with `scripts/terminal-bench.sh` and `scripts/terminal-e2e.sh` (`WOOLOO_E2E_LOAD=N` to measure under load); see `docs/perf/README.md`. wooloo draws every frame Herdr sends (about 43 fps). On a 113×48 grid, arrival to draw takes about 0.8–1.5 ms at p50 and a keystroke reaches the draw in about 0.8 ms; the display then adds an estimated 12–15 ms at 120 Hz. Kitty images cost wooloo little. A tab switch draws 9–13 ms after the click, a two-pane split streams without dropped frames, and the stream thread no longer stalls under machine load. What remains is mostly Herdr's side and the display refresh.

- [ ] Ask Herdr to keep scrolled patches while graphics are on screen. With Kitty images visible, Herdr 0.9.3 sends a complete surface every frame (about 39 KB at 113×48) plus each new image, 11 times the bytes of the same output without images; wooloo's own cost stays low (draw 0.14 ms at p50, main thread 1.2% busy). See `docs/perf/README.md`, "Graphics". In Herdr's source (references checked against v0.9.3), the retained render path sends a complete surface whenever the client's last surface or a changed pane has placements (`src/server/headless/retained_surface.rs`, around lines 376–398 and 516–527), even when the graphics did not change, because a patch (`PaneSurfacePatch`, `src/protocol/wire.rs`) and a scrolled patch carry no graphics. `surface_delta` carries graphics but finds no scrolls, so scrolling output falls back to complete surfaces anyway. An issue is drafted: send the (scrolled) patch when the graphics did not change, or let patches carry the graphics scene behind a capability. The user-facing symptom is #68 (laggy terminal scroll). wooloo now bundles Herdr 0.9.5 (`scripts/bundle-herdr.sh`); the 0.9.4 and 0.9.5 release notes do not touch the retained render path, but re-check the line numbers against 0.9.5 before posting the issue.
- [ ] Find what limits Herdr to about 43 fps under streaming output. A bare endpoint client that draws nothing receives about 56 frames a second from the same workload, so it is not a fixed cap. In Herdr's source (references checked against v0.9.3), renders are at least 16 ms apart (`MIN_RENDER_INTERVAL`, `src/app/mod.rs`), which allows about 56–60 a second. Each client has a render lane of one frame, written by a blocking thread with the system's default socket buffers (8 KB on macOS); a frame rendered while the previous one is still being written is dropped, and the client then gets a complete surface (`src/server/client_transport.rs`, `retained_surface.rs`, `headless.rs`). A larger receive buffer on wooloo's side does not help: an AF_UNIX writer on macOS can queue only its own send buffer, 8 KB, whatever the reader's receive buffer (checked with a socket pair). Next: count complete surfaces received during `ascii` (drops show up as complete surfaces mid-stream) and run Herdr with `HERDR_RENDER_PROF=1`, whose counters include deferred recipients and full renders. An issue is drafted, to post with those numbers. wooloo now bundles Herdr 0.9.5 (`scripts/bundle-herdr.sh`); the 0.9.4 and 0.9.5 release notes do not touch the retained render path, but re-check the line numbers against 0.9.5 before posting the issue.

## Editor

- [ ] Ask Herdr to send popup titles as cells (or with their widths), as it sends pane surfaces, so wooloo no longer repeats ratatui's title layout and the `unicode-width` and `unicode-segmentation` tables, and must regenerate them when Herdr updates those crates. A reviewed [protocol proposal draft](docs/herdr-popup-title-cells.md) specifies server-owned cells, spans, clipping and compatibility. It has not been submitted upstream; retain the fallback until Herdr supports it.

## Explorer

- [ ] Stream transfers between this Mac and SSH machines above 256 MB. Pasting between machines, Download and Upload hold each item's tar archive in memory and refuse one over `WorkspaceFiles.maximumImportBytes` (256 MB). Streaming `tar` between the two processes through a pipe, with progress and cancellation, would lift the cap; an SSH-to-SSH paste would then pipe one `ssh` into the other instead of staging a temporary folder on this Mac.
- [ ] When a stable Herdr honours the state Claude Code reports (its PR 6349, only in the preview of 2026-12-05), raise the bundled version and remove `TUIQuestionWatch` and `ClaudeQuestionScreen` (#497). A person's own older Herdr would miss questions again, so decide then which versions still need them.

## herdr-core terminals

The [herdr-core migration status](docs/herdr-core.md#migration-status) tracks desktop validation, window attachment gaps and the Herdroid migration.

- [ ] Decide whether the first ⌘F also fetches Core's older history on SSH cores (#483). It is local only: the replay has to be measured over a real SSH link first (time to paint, bytes).

- [ ] Drop the kitty image snapshot and its watcher once herdr-core's first paint carries images (herdr-core#234). Until then wooloo keeps the images of terminals it leaves for 30 minutes and restores them where the paint ends (`CoreImageStore`, docs/proposals/herdr-core-backend.md, "Images kept across a re-attach"). Images that arrive while a terminal is not attached are kept by an observer watcher (`CoreImageWatcher`); drop it with the snapshot.

## Testing

The hand checks that need a Mac are tracked in issue #317 (needs-mac).
