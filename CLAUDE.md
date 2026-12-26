# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

wooloo is a native macOS (14+) SwiftUI client for [Herdr](https://herdr.dev/), a server that manages terminal/agent sessions. Herdr owns the processes, layout and terminal state; wooloo only renders and sends input. `AGENTS.md` holds the repository conventions (style, commits, testing expectations) and also applies.

## Commands

```sh
# Build (the project signs ad hoc; keep a signature — without one macOS refuses notification permission)
xcodebuild -project wooloo.xcodeproj -scheme wooloo -configuration Debug -destination 'platform=macOS' build

# Unit tests: same command with `test`. Single class or method:
#   ... test -only-testing:woolooTests/SurfaceDecodingTests
#   ... test -only-testing:woolooTests/SharedLoadsTests/testSomeMethod

# Re-record terminal pixel snapshots (woolooTests/Snapshots, font-dependent)
TEST_RUNNER_WOOLOO_RECORD_SNAPSHOTS=1 xcodebuild ... test -only-testing:woolooTests/TerminalRenderingTests

# Performance (Release builds, results in build/perf/, compared with docs/perf/*baseline*)
scripts/terminal-bench.sh [--save-baseline]   # decode/layout/draw stage benchmarks
scripts/terminal-e2e.sh                       # live run on its own `wooloo-perf` Herdr session
scripts/workspace-bench.sh                    # WorkspaceFiles ops; WOOLOO_BENCH_SSH_TARGET=none skips SSH
scripts/{editor,markdown,notebook,notebook-editable}-bench.sh   # editor/preview benchmarks, same baseline scheme
scripts/diff-bench.sh [--save-baseline]   # diff engine budgets (model, first paint, scroll, resize); a Mac check, not a gate

# Python tooling (CI policy, concurrency audit, perf helpers); runs on any OS, also in CI
python3 -m unittest discover -s scripts/tests -v

# The logic that needs no Apple framework, on Linux with Swift and Git, without Xcode; also takes Class[/test]
python3 scripts/linux_logic_tests.py

# Bundled runtime + launchd lifecycle against a real server (temporary roots, `wooloo-ui-test` session only)
TEST_RUNNER_WOOLOO_RUNTIME_E2E=1 xcodebuild ... test -only-testing:woolooTests/HerdrRuntimeTests
```

`xcodebuild` needs macOS with Xcode 26; on Linux only the Python tooling tests and `scripts/linux_logic_tests.py` can run. That script leaves out the views, the terminal and the editor, and only finds mistakes earlier: the macOS jobs are what a change is accepted on (CONTRIBUTING.md, "Testing the logic on Linux"). When another wooloo build may be running (e.g. a concurrent worktree), add `WOOLOO_APP_BUNDLE_IDENTIFIER=dev.wooloo.<unique>` and a separate `-derivedDataPath` to the `xcodebuild` command so the test app gets its own macOS identity and preferences.

Pull requests and pushes to `main` run only a quick check (`.github/workflows/ci.yml`): a plain build and a strict one in parallel, sharing the tests that `scripts/ci-quick-tests.txt` does not name as slow. A pull request that changes only documentation (root `*.md`, `docs/`, `openspec/`, `site/`) skips macOS. The full verification (`full.yml`: every test, both builds, every check) runs when a release is tagged, or by hand with `gh workflow run full.yml --ref <branch>`: a green pull request has not run the slow tests, so run it before merging changes to crew launching or messaging, files over SSH, or Git staging.

The strict build sets `SWIFT_STRICT_CONCURRENCY=complete` and `scripts/concurrency_audit.py` fails on any warning in the migrated files listed in its `MIGRATED` set (`BlockingWork`, `RemoteAccess*`, `HerdrRemoteBridge`); keep those clean and extend the set when migrating more files. The audit needs fresh compilation evidence and runs in the quick check and in the full verification that a release requires, so don't add build-product caching to either. Both also build the app and the tests plainly, without that flag, in a job of its own (#476): don't remove it as redundant, it catches what the strict flag accepts.

Benchmarks and trace replay are skipped in normal `test` runs unless their env vars are set (the scripts do this). Pixel snapshots run locally only: CI (macos-26, `full.yml` included) skips `ViewSnapshotTests` and `TerminalRenderingTests/testSnapshotsMatch` to stay fast. Terminal snapshots also need FiraCode Nerd Font Mono; view snapshots are saved per macOS version (`woolooTests/Snapshots/Views`, re-record with `TEST_RUNNER_WOOLOO_RECORD_SNAPSHOTS=1`). No linter or formatter is configured.

Git, SSH and Herdr socket tests use `WorkspaceGitSandbox` (disposable repos under `/private/tmp/wooloo-tests`, global Git config ignored), a fake `ssh` via `WorkspaceFiles.sshExecutable`, and `FakeHerdrServer`. After changing a dependency, run `scripts/third-party-notices.py` to regenerate `THIRD_PARTY_NOTICES.txt` (after `scripts/herdr-notices.py <herdr checkout>` when the bundled Herdr changes).

Develop against an isolated Herdr session, never `default` or your primary one. The app opens the last session it used (`default` on first launch), so switch to the test session in the sidebar's session picker:

```sh
herdr --session wooloo-ui-test server
herdr --session wooloo-ui-test workspace create --cwd "$PWD" --label wooloo-test
herdr --session wooloo-ui-test server stop
```

The Xcode project lists sources explicitly: adding a Swift file requires editing `wooloo.xcodeproj/project.pbxproj`.

## Architecture

**Windows and connections.** Each window chooses its own Herdr connection (local session or an SSH host): `HerdrConnectionCatalog.shared` (`HerdrConnections.swift`) lists the known connections and persists per-window state, and `HerdrDestinations` (`HerdrDestinations.swift`, one per `ContentView`) owns that window's `HerdrStore`(s), with a shared `HerdrMetadataPool` for stores other windows also need. SSH sessions go through `HerdrRemoteBridge` (Herdr's `remote-api-bridge`).

**Bundled Herdr runtime (`HerdrRuntime.swift`).** The app ships a pinned universal Herdr (`scripts/bundle-herdr.sh` downloads and hash-checks it into `build/herdr/<version>` at build time). `HerdrRuntimeService` installs it under `~/Library/Application Support/wooloo/runtime` and runs the server as a user launchd job that outlives the app; `HerdrSetupView` is the first-run wizard (app-managed `wooloo` session). `WOOLOO_RUNTIME_ROOT`, `WOOLOO_SETUP_SESSION` and `XDG_CONFIG_HOME`/`XDG_STATE_HOME` redirect it for isolated runs.

**Blocking work (`BlockingWork.swift`).** Processes, SSH commands, socket requests and file reads run on dedicated threads via `BlockingWork`, never the cooperative pool, with a concurrency limit per machine (an SSH ControlMaster allows ~10 sessions). Start Space/machine work through `WorkspaceFiles.blocking(at:)` / `blocking(on:)` so it counts against the right machine; long-lived streams pass `limited: false`. Synchronous blocking APIs are `@available(*, noasync)` — call them inside the `BlockingWork` closure.

**Herdr connection (`HerdrConnection.swift`).** `HerdrStore` (one per connected session, `ObservableObject`) talks to Herdr over two Unix sockets in the session directory (`~/.config/herdr/` for `default`, `~/.config/herdr/sessions/<name>/` otherwise; tests repoint `HerdrStore.sessionRoot`):
- `herdr.sock`: newline-delimited JSON. A persistent `events.subscribe` stream (`HerdrEventStream`) triggers a fresh `session.snapshot` on each event; commands (`workspace.create`, `tab.create`, `pane.split`, `server.reload_config`, …) are one-shot requests via `HerdrSocket`. `herdr api schema --json` is the method contract.
- `herdr-client.sock`: binary generation-1 client endpoint for the selected tab — streams terminal surfaces and carries keyboard, paste, mouse and split-resize input. `pane.read` / JSON `pane.send_input` are fallbacks when it is unavailable.

**Terminal pipeline** (details and measurements in `docs/perf/README.md`): `HerdrSurfaceStream` (its own `.userInteractive` thread) → `HerdrSurfaceDecoder` (`HerdrSurface.swift`, full surfaces, incremental patches and `surface_scroll` scrolled patches, follows Herdr's frozen field order) → `HerdrSurfaceMailbox` (keeps only the newest surface, wakes main once) → `HerdrSurfaceFeed` → `TerminalPaneView` (row-reusing layout matched by row fingerprints, Core Text shaping in pieces cached by `TerminalShapeCache`, draws only changed rows). Surfaces deliberately bypass SwiftUI; only `HerdrStore.surfaceLayout` is published, when panes change. Avoid publishing `@Published` values per frame or per keystroke — a redundant write to `inputError` once cost ~8 ms per key. Tests check the decoder against an independent `ReferenceSurfaceDecoder`.

**Workspace files and Git (`WorkspaceFiles.swift`).** A stateless `enum` of static functions used by the explorer, Git bar, repository panel, diffs, search and document editor. Everything runs through `WorkspaceFiles.run`, for a local path or an SSH machine from Herdr's saved profiles (`WorkspaceFileLocation`). SSH uses a shared ControlMaster socket in `/tmp/wooloo-ssh-<uid>`; local git is resolved via `xcrun --find git` to skip the `/usr/bin/git` shim. `SharedLoads` dedupes concurrent `repository()` loads for 2 s and must be invalidated after any git mutation or explicit refresh. `WorkspaceProcessLog` records every process for metrics.

**UI.** `ContentView` assembles the left sidebar (spaces, agents, session picker), tab row and terminal panes, and the right sidebar (`WorkspaceBrowserView` Files/Changes, `WorkspaceRepositoryView` history/branches/worktrees, `WorkspaceGitBar`). Editor tabs use the vendored CodeEditSourceEditor (`Vendor/`, pinned, SwiftLint plugins stripped). `HerdrConfig` / `HerdrSettingsView` edit the shared `config.toml` (validated with `herdr config check`, conflict-checked, written atomically, then `server.reload_config`); `HerdrShortcuts` implements Herdr's prefix and direct key bindings from the same file.

**Diff engine and review (`Diff*.swift`, `Review*.swift`; epic #385, `openspec/specs/change-review`).** `DiffTableView`/`DiffTableHost` render diffs with arithmetic row heights and our own line selection and copy commands; budgets are in `docs/perf/README.md` (`scripts/diff-bench.sh`). The Review Changes surface is one `.review` document per worktree (its `location` is the worktree root, `path` is `.`; only that is persisted, never the scope). `ReviewSession` reads it with plumbing commands (`diff-files`, `diff-index`, `cat-file`, `hash-object`, and `status` with `GIT_OPTIONAL_LOCKS=0`) so it never writes the index or takes its lock; `git diff` and `git status` without that do, so do not use them there. Every patch read goes through `ReviewPatchRead`, so its arguments and its decoding share one `DiffOptions`. `ReviewState` keeps the list across refreshes; `ReviewThrottle`/`ReviewPoll` pace the refreshes (a local worktree uses `WorkspaceFileWatcher` through `WorkspaceEventFilter`, an SSH one a `cksum` signature poll); viewed marks are keyed by raw-byte hashes (`ReviewViewedKeys`). Actions (`ReviewActions`, `ReviewActionRunner`) write the index only through the staging core's lock protocol (`WorkspaceFiles+GitStaging`/`+GitRestore`, never copied), and `ReviewUndo` records states, not recipes; Edit > Undo reaches it through the responder chain (`DiffNSTable` answers `undo:`/`redo:`), not the window, which caches its own manager. Notes (`ReviewNote*`, `docs/review-notes.md`) are pasted into a live agent pane, never typed; one can also be anchored to a line of the work-tree file (`anchoring: workTree`, `ReviewNoteWorkTree`; `review-notes.json` is version 2 while any exists, which an older wooloo reads as an empty inbox). Keys are `ReviewCommand.shortcut` and apply only while the diff table has the keyboard, except four that the editor also serves while its text view has the keyboard (`EditorReviewCommands`, `WorkspaceDocumentView.reviewCommands`): Next and Previous Change (⌃⌘↓/↑), Add Note… (⌥⌘N) and Mark Viewed (⌥⌘V, which marks the file viewed and goes to the next file that is not viewed, as in Review) (`docs/review-shortcuts.md`). The pure parts are Foundation-only and tested without a Mac. The map of the whole, with the reasons, is `docs/diff-review.md`; the requirements are `openspec/specs/{change-review,diff-engine,diff-reading,git-hunk-staging,review-notes}` and each issue's design is under `openspec/changes/archive/2026-12-1[89]-*`.

**The editor as an ADE (`Editor*.swift`, `WorkspaceDocumentView.swift`; epic #441, `docs/editor.md`).** The editor tells someone who supervises agents what changed in the file, walks the changes, shows what a change said before, and answers the agent. The map, with the decisions and their reasons, is `docs/editor.md` (the intended index to `docs/editor-*.md` and `docs/review-notes.md`); the requirements are `openspec/specs/{editor-chrome,editor-git-changes,editor-disk-changes,editor-change-walk,editor-hunk-peek,editor-keep-mine,editor-viewed-marks,editor-review-entry,editor-jump-history,editor-polish}` plus the file anchoring of `review-notes`, and each issue's design is under `openspec/changes/archive/2026-12-20-*`. The status bar and the "…" menu are lists of items, each in the file of its feature (`EditorStatusBar`, `EditorDocumentMenu`), and the window's closures are one defaulted value, `EditorHostActions`. The file's changes against the index and HEAD are `EditorLineChangeCoordinator` and `EditorHunk` (base `.index` or `.head`); the baseline of "changed on disk" is the text the person last saw, kept by the store (`EditorUnseenChanges`) and ended only by something they did; the viewed mark is Review's own object (`ReviewViewedBoard`, `ReviewViewedKey`); a note on a file is anchored to the saved text on disk, never to the buffer. Editor shortcuts: ⌃⌘↓/↑ walk the changes, ⌥⌘N adds a note, ⌥⌘V marks the file viewed and goes to the next file that is not viewed, as in Review (these three are `ReviewCommand`s the editor answers only while its text has the keyboard), ⌃- and ⌃⇧- go back and forward in the jump history, ⌘/ ⌘] ⌘[ comment and indent. The pure rules are Foundation-only and tested without a Mac.

**Commands.** Window state lives in `ContentWindowModel`; `ContentCommands` (built by `ContentView` per use) is the single place menu items, shortcuts, dialogs and the command palette act on Herdr, documents, search and the window, with `WoolooCommandAvailability` deciding what applies. View-local commands (editor, explorer) reach the palette through a `PaletteCommandTarget` that the visible view registers and unregisters by owner UUID. Side effects beyond the window go through `ContentCommandEffects` so tests can replace them. A new action usually needs wiring in all of these: menu (`WoolooApp`), availability, `ContentCommands`, and the palette list.

**Models vs. views.** Logic is kept in testable models beside their views: `WorkspaceDocumentStore` (per-Space editor tabs, single preview tab, save/close), `WorkspaceExplorerModel` (multi-selection, create/rename/move/trash with undo and redo), `QuickOpen` (Go to File index and fuzzy matching), `WorkspaceSearch` (project search and replace), `HerdrNotifier` (Herdr's `[ui.sound]`/`[ui.toast]` alerts), `AgentQuota` (Claude Code / Codex subscription limits from undocumented endpoints; parse every field as optional) `HostStats` (local or SSH CPU/memory sampling) and `ListeningPorts` (ports a Space's processes listen on, mapped by their `HERDR_WORKSPACE_ID`, and `PortForwards`, one `ssh -L` process per forward, stopped on quit; see `docs/listening-ports.md`).

**Crew (`Crew*.swift`, `WoolooCrew.swift`; `docs/crew.md`, design in `docs/crew-claude-nativo.md`).** wooloo's own port of herdr-crew for local herdr-core Spaces: Claude roles with JSON memory, read from and written to `.herdr/crew.toml` and `.herdr/wooloo-crew.toml`. The only bundled tool is `wooloo-crew` (its own target, `Contents/Helpers/wooloo-crew`), the roles' messaging CLI, copied by content digest to Application Support (`CrewRuntime`); never delete those copies, including the herdr-crew helper's from earlier versions, which recorded prompts still name. herdr-crew itself is no longer built or bundled; `woolooTests/Fixtures/Crew` is a frozen record of it, and crews wooloo can't edit are left to the separately installed CLI.

**Remote access (`RemoteAccess.swift`).** `RemoteAccessModel.shared` runs `cloudflared` (quick tunnel, or a named tunnel whose token lives in the Keychain and goes through `TUNNEL_TOKEN`) to publish this Mac's SSH for remote clients, such as the companion Android app. A quick tunnel normally counts as running only once Cloudflare's authoritative nameserver answers for its hostname, so no resolver caches a miss; after 45 s without an answer, or with Show QR Now, it counts as running before that, with a line beside the QR code until the nameserver answers. `RemoteAccessLink` builds the `add-host` link shown as a QR code; the Android app parses the same format, so change both together. The app delegate stops the tunnel on quit.

**Updates (`AppUpdater.swift`).** Sparkle 2 updates the app from GitHub releases: the feed is the `appcast.xml` asset of the latest release, and both it and the archive must be signed with the EdDSA key in `wooloo/Info.plist` (merged with the generated Info.plist). Only Release builds start the updater (`WOOLOO_UPDATES` compilation condition), never while hosting tests or with `WOOLOO_DISABLE_UPDATES` set. Pushing a `vX.Y.Z` tag that matches `MARKETING_VERSION`, on a commit of `main`, runs `.github/workflows/release.yml`: the full verification of that commit beside a build job without write access or the signing key, then, only if both passed, a job that signs with `scripts/release-appcast.sh` and publishes; see CONTRIBUTING.md, "Releases". `CURRENT_PROJECT_VERSION` follows `MARKETING_VERSION`, since Sparkle compares the build number. Builds sign ad hoc; only the publish job re-signs the release with wooloo's self-signed certificate (`scripts/sign-release.sh`, pinned in `scripts/release-signing-certificate.pem`) so macOS keeps folder, Keychain and notification grants across updates; never replace that certificate (CONTRIBUTING.md, "Code signing"). Dynamic frameworks such as Sparkle load through the `@executable_path/../Frameworks` rpath, which tests do not exercise: Xcode puts its products on the framework path.

**Hangs.** `HangWatchdog` pings the main thread from a background thread; after 3 s without an answer it runs `/usr/bin/sample` on the app into `~/Library/Logs/wooloo/Hangs` (mode 0600, UTC names, last 20 kept, at most one per minute), not while hosting tests, under a debugger or with `WOOLOO_DISABLE_HANG_WATCHDOG` set. Releases attach `wooloo-X.Y.Z.dSYM.zip` to symbolicate crash (`~/Library/Logs/DiagnosticReports/wooloo-*.ips`) and hang reports.

**Instrumentation env vars** (read by the app): `WOOLOO_DISABLE_UPDATES`, `WOOLOO_DISABLE_HANG_WATCHDOG`, `WOOLOO_SESSION_STORAGE_ROOT`, `WOOLOO_METRICS_FILE`, `WOOLOO_METRICS_DIGESTS`, `WOOLOO_SURFACE_TRACE`, `WOOLOO_WINDOW_SIZE`, and `WOOLOO_TYPING_PROBE*`, which works only in builds with the `WOOLOO_PROBES` compilation condition (set by `scripts/terminal-e2e.sh`). Trace files are created with mode 0600. Signposts use subsystem `dev.wooloo.terminal`.

## Working here

- Other agents may edit this working tree concurrently: stage only files you changed.
- Requires Xcode 26 (a vendored package needs Swift 6.2) and Herdr 0.9+.
- Keep process, file and SSH work off the main thread; pass command arguments as arrays and quote anything sent to a remote shell with `WorkspaceFiles.quote`.
- Test Git worktree operations in a disposable repo under `/private/tmp`; normal removal must reject dirty worktrees.
- For terminal rendering or surface changes, run `scripts/terminal-bench.sh` and `scripts/terminal-e2e.sh` in addition to unit tests.
- Deferred work is tracked in `TODO.md`; design notes are in `docs/` (`herdr-connection.md`, `git-and-files-research.md`).
