# Product

<!-- impeccable:product-schema 1 -->

## Platform

macos

The product is a native macOS app (SwiftUI, macOS 14+). Impeccable's platform values (`web`, `ios`, `android`, `adaptive`) have no macOS entry, so this records the truth instead: design the app to macOS conventions, not web or iOS ones. The website in `site/` (wooloo.dev: home, blog, the Android companion page) is a separate `web` surface of the same product.

## Users

Developers who run several coding agents at once (Claude Code, Codex and other agent CLIs) inside Herdr sessions, on this Mac or on SSH machines. They live in terminals but use the mouse alongside the keyboard, and want some of an IDE's convenience (files, diffs, Git, an editor) without leaving an environment built around their agents. Their recurring job: start agents, notice when one finishes or needs input, review what it changed, and commit or steer the next step.

## Product Purpose

wooloo is a native Mac front end for [Herdr](https://herdr.dev/), the server that runs and organizes coding agent sessions. Herdr owns the processes, layout and terminal state; wooloo renders those sessions natively and sends input back. Success is that a developer can follow and steer many agents across Spaces, tabs and machines from one window, and review and commit their work there, without giving up the Herdr TUI or a fast terminal.

## Positioning

A native Herdr client: an agent development environment (ADE), not an IDE with agents bolted on. Because Herdr keeps owning the sessions, the same sessions stay usable from the Herdr TUI, other wooloo windows and wooloo mobile; wooloo never becomes the place where agent state lives. Herdr's model (Spaces, tabs, split panes, agents) is the product's structure, and wooloo's additions (explorer, editor, diffs, Git, ports, quotas) serve reviewing and steering agent work.

## Operating Context

- Long sessions with several agents running in parallel in split panes across Spaces; alerts (sounds, toasts, notifications, unread marks) bring attention back to the pane that needs it.
- Local Herdr sessions and SSH machines saved in Herdr; one window chooses one connection. Sessions are also reachable from the Herdr TUI and from the companion Android app (wooloo mobile) over SSH or a Cloudflare Tunnel.
- **Wooloo · This Mac** stores the theme, shortcuts and notification settings in the local Herdr configuration. Changes apply to every wooloo window on this Mac, including windows connected over SSH. The theme spans the interface, editor and terminals.
- Optional herdr-core (the server behind the official Herdr app) sessions and Claude Code crews ("Manage Crew…", "Crew Board…") in local Spaces.

## Capabilities and Constraints

- Terminal: live surfaces over Herdr's binary client endpoint drawn with Core Text at Herdr's frame rate; typing, paste, mouse reporting, split resizing, selection, links, OSC 52 copy.
- Files and editor: Zed-style explorer, Go to File (⌘P), command palette (⇧⌘P), editor tabs on CodeEditSourceEditor, Markdown/Mermaid, notebook, image and PDF previews, search and replace across a Space.
- Git: Changes tree with staging, branch bar, commit editor, unified/split diffs, history, branches, worktrees.
- **Herdr · the selected host** edits terminal defaults, worktree settings, server settings and Advanced TOML for the selected local or SSH account. Preferences keeps the account, host, config path and session fixed while open. Saving validates the config and checks for external edits. Sessions using that path share the saved file, but wooloo requests a reload only for the displayed session.
- Terminal and typing latency is a hard constraint: surfaces bypass SwiftUI, and terminal or rendering changes are measured against the perf baselines in `docs/perf/`.
- Status: early preview (0.x), not notarized; signed with wooloo's own certificate; updates through Sparkle from GitHub releases.
- Terminology: Space, tab, pane, agent, session, Crew; "this Mac" vs "the selected host".

## Brand Commitments

- The name is always lowercase: **wooloo** (and **wooloo mobile**).
- wooloo is independent: never imply affiliation with or endorsement by Herdr, Anthropic or OpenAI.
- Feel native to macOS: menus, titlebar, shortcuts and system controls follow platform conventions over custom chrome.
- Plain, exact voice: copy says what happens and its limits (privacy, security, unofficial features, unsupported cases) without marketing gloss.
- Terminal speed comes first: a visual change that costs terminal or typing latency is not acceptable.
- App icon: `wooloo/Assets.xcassets/AppIcon.appiconset`.

## Evidence on Hand

- Demo recording: `docs/images/demo.gif`, `docs/images/demo.mp4`, poster `docs/images/demo-poster.jpg` (a real Codex session).
- App screenshots: `docs/images/main-window.png` and feature shots in `docs/images/`; website captures in `site/assets/home/` (with `capture-notes.txt`); Android screenshots in `site/mobile/`.
- Social previews: `docs/images/social-preview.png`, `site/assets/home/social-preview.jpg`.
- Blog posts in `site/blog/` (ADE vs IDE, herdr-core vs Herdr TUI).
- No testimonials, customer logos, user counts or benchmarks for marketing use; do not invent them. The app has no telemetry (the website uses Google Analytics).

## Product Principles

1. Herdr owns the state; wooloo renders and sends input. Never design a feature that makes wooloo the only place something can be seen or done.
2. Agents first: every surface should help notice, review or steer agent work; IDE features earn their place by serving that.
3. Native and fast over novel: macOS conventions and terminal latency outrank visual expression.
4. Say exactly what happens: limits, risks and unofficial behavior are stated plainly where the user decides.
5. Local and SSH behave alike: a feature that works on this Mac should work, or say clearly why not, on a remote host.
