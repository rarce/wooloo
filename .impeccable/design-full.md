---
name: wooloo
description: A native macOS home for your coding agents, drawn in the terminal's own theme.
colors:
  accent: "#89B4FA"
  content-background: "#1E1E2E"
  panel: "#181825"
  surface-0: "#313244"
  surface-1: "#45475A"
  overlay-0: "#6C7086"
  text: "#CDD6F4"
  subtext: "#A6ADC8"
  dim-text: "#80859E"
  state-working: "#F9E2AF"
  state-blocked: "#F38BA8"
  state-done: "#94E2D5"
  state-idle: "#A6E3A1"
  warning: "#FAB387"
  keyword: "#CBA6F7"
typography:
  title:
    fontFamily: "SF Pro, -apple-system, system-ui"
    fontSize: "18px"
    fontWeight: 600
  heading:
    fontFamily: "SF Pro, -apple-system, system-ui"
    fontSize: "15px"
    fontWeight: 600
  emphasis:
    fontFamily: "SF Pro, -apple-system, system-ui"
    fontSize: "14px"
    fontWeight: 500
  body:
    fontFamily: "SF Pro, -apple-system, system-ui"
    fontSize: "13px"
    fontWeight: 400
  secondary:
    fontFamily: "SF Pro, -apple-system, system-ui"
    fontSize: "12px"
    fontWeight: 400
  label:
    fontFamily: "SF Pro, -apple-system, system-ui"
    fontSize: "12px"
    fontWeight: 600
    letterSpacing: "0.7px"
  caption:
    fontFamily: "SF Pro, -apple-system, system-ui"
    fontSize: "11px"
    fontWeight: 400
  code:
    fontFamily: "FiraCode Nerd Font Mono, SF Mono, ui-monospace"
    fontSize: "12px"
    fontWeight: 400
rounded:
  hairline: "2px"
  row: "4px"
  control: "5px"
  floating: "8px"
spacing:
  xxs: "3px"
  xs: "4px"
  sm: "6px"
  md: "8px"
  lg: "10px"
  xl: "12px"
  xxl: "24px"
components:
  sidebar-row:
    textColor: "{colors.text}"
    typography: "{typography.body}"
    rounded: "{rounded.row}"
    padding: "0 8px"
    height: "27px"
  palette-row-selected:
    backgroundColor: "{colors.surface-0}"
    textColor: "{colors.text}"
    rounded: "{rounded.control}"
  section-label:
    textColor: "{colors.subtext}"
    typography: "{typography.label}"
    padding: "3px 8px"
  field:
    backgroundColor: "{colors.surface-0}"
    textColor: "{colors.text}"
    rounded: "{rounded.control}"
  button-prominent:
    backgroundColor: "{colors.accent}"
    textColor: "{colors.panel}"
    rounded: "{rounded.control}"
  floating-panel:
    backgroundColor: "{colors.panel}"
    textColor: "{colors.text}"
    rounded: "{rounded.floating}"
---

# Design System: wooloo

## Overview

**Creative North Star: "The Terminal's Frame"**

wooloo's chrome is the terminal's palette carried outward. Every sidebar, tab row, explorer and dialog takes its colors from the active Herdr theme (`[theme]` in Herdr's `config.toml`, resolved by `WoolooTheme`/`ThemeStore`), so the window reads as one surface with the agents' terminals at its center. The frame exists to locate, compare and steer what runs inside it; it never competes with terminal output for attention.

The system is dense, flat and native. Text sits at 13pt with a compact row rhythm, sections are announced by small tracked labels, and color is spent almost entirely on state: which agent is working, blocked or done, which file is modified, which line was added. Controls stay quiet until touched, and macOS conventions (menus, titlebar, standard sheets, SF Symbols) carry the rest. Anything that would feel at home in Electron chrome, a neon "AI" product or a cluttered IDE toolbar is out of place here.

All hex values below are the default theme, Catppuccin Mocha. They are role tokens, not fixed colors: under any of the 17 bundled themes (Catppuccin, Tokyo Night, Dracula, Nord, Gruvbox, One, Solarized, Kanagawa, Rosé Pine, Vesper, Terminal, and their light pairs) each role takes that theme's value.

**Key Characteristics:**
- One theme for chrome, editor and terminals, chosen in Herdr's config and following macOS appearance when `auto_switch` is on.
- Dense rows on a single derived type scale (base 13pt).
- Color reserved for selection, agent state and version-control status.
- Flat resting surfaces; shadows only on layers that float.
- Quiet controls: text and SF Symbols at rest, a soft fill on hover or selection.

## Colors

A terminal theme's palette, mapped to roles: two dark panels, a few translucent surfaces for interaction, and a set of saturated hues that always mean something.

### Primary
- **Theme Accent** (accent): selection tint, focused controls, links, the prominent button in a sheet, hashes in history. Applied app-wide with `.tint(theme.accent)`.

### Neutral
- **Terminal Ground** (content-background): the terminal background, also the editor and main content background, so panes and documents sit on the same ground.
- **Panel Shade** (panel): sidebars, tab row and bars; one step off the terminal ground to separate frame from content without a border.
- **Raised Surface** (surface-0): selected palette and Git rows (at 85% opacity) and field backgrounds (at 60%).
- **Hover Surface** (surface-1): hover fill at 35% opacity.
- **Overlay Gray** (overlay-0): muted text, unknown agent states, editor invisibles and comments.
- **Primary Text** (text) and **Secondary Text** (subtext): labels and supporting text. Section labels use the system `.secondary` style.
- **Readable Dim** (dim-text): hints, empty states, placeholders and metadata (paths, line numbers, "Reading…"). Computed per theme by `WoolooTheme.makeDimText()`: it starts from `overlay1` and moves only as far as 4.5:1 on both the panel and the content background require, never past the text color unless that floor demands it. Applied with `.dimForeground()`, which switches to Primary Text under Increase Contrast.

### Tertiary: state hues
- **Working Amber** (state-working): an agent is working; a file is modified.
- **Blocked Rose** (state-blocked): an agent is blocked or errored; deletions and conflicts; diff removals.
- **Done Teal** (state-done): an agent finished and has not been seen yet.
- **Idle Green** (state-idle): a finished agent that has been seen (drawn as a ring); new and added files; diff additions.
- **Unsaved Peach** (warning): the dirty-document dot, warnings and the active find match.
- **Syntax Mauve** (keyword): editor keywords only.

### Named Rules
**The Color Means State Rule.** Accent and the state hues mark selection, agent state, Git status or diffs. They are never used as decoration, background tint or branding on a surface that has no state to report.

**The Theme, Never Hardcode Rule.** Every chrome color comes from the active `WoolooTheme` (`theme.text`, `theme.accent`, `theme.agentStateColor(_:)`, …). A literal hex value in a view breaks the 16 other themes. The exceptions are system-relative overlays such as `Color.primary.opacity(0.08)`, which follow the appearance by construction.

**The Readable Floor Rule.** Any text that carries information reaches 4.5:1 on the panel and the content background in every bundled theme (checked by `WoolooThemeTests`). Use `.dimForeground()` for the dimmest readable tier; the system `.tertiary` style (about 2.2:1 on the default panel) is only for separators and ornaments such as `/`, `›` and `⋯`.

**The Herdr Parity Rule.** Agent state colors and marks follow Herdr's own `status_color` and `status_icon`: a dot for working, blocked and done; a ring for idle; a faint dot for unknown. The same session should read the same in wooloo and in the Herdr TUI.

## Typography

**UI Font:** SF Pro (the macOS system font)
**Code Font:** FiraCode Nerd Font Mono (falling back to the system monospaced font)

**Character:** The system font keeps the frame native and invisible. FiraCode carries the terminal, editor, diffs, commit messages and metrics. Nerd Font glyphs are kept in the same family so prompt icons render in both terminal and editor.

### Hierarchy
Every UI size derives from one base size in `WoolooTypography` (default 13pt, user range 11–17pt). Code has its own size (default 12pt, range 10–20pt). Sizes below are at the defaults.
- **Title** (semibold, base + 5 = 18pt): page titles in settings and sheets.
- **Heading** (semibold, base + 2 = 15pt): group headings.
- **Emphasis** (medium, base + 1 = 14pt): emphasized labels and field titles.
- **Body** (regular, base = 13pt): rows, lists, tabs and controls.
- **Secondary** (regular, base − 1 = 12pt): supporting text beside a row's main label, such as an agent's summary or location.
- **Label** (semibold, 12pt, 0.7pt tracking, uppercase): section headers such as SPACES, AGENTS, EXPLORER, HOST and QUOTAS, followed by a small SF Symbol in the same color.
- **Caption** (regular, base − 2 = 11pt): metadata such as hashes, authors, dates and hints.
- **Code** (FiraCode, 12pt): terminal cells, the editor, diffs and numeric readouts (CPU, MEM).

### Named Rules
**The One Scale Rule.** Sizes come from `typography.caption … typography.title` and bar or row heights from `typography.metric(_:)`. A literal point size in a view breaks the interface text-size preference.

**The Weight Ceiling Rule.** Semibold is the heaviest weight in chrome. Hierarchy comes from size steps, tracking and secondary color.

## Layout

The window has three columns: the left sidebar (session picker, SPACES, AGENTS, then HOST and QUOTAS at the bottom), the center (a compact tab row sharing the titlebar with the traffic lights, above Herdr's split terminal panes and editor tabs), and the right sidebar (EXPLORER with Files/Changes, the Git bar, and REPOSITORY with History/Branches/worktrees). Sidebars are collapsible and resizable. The center column always belongs to content.

Density is compact. Row and bar heights are designed for 11pt text and grow with the base size: `metric(h) = h + (base − 11) × 2`. Common values are 27 for Space rows and 44 for agent rows (59 with a summary line), 26–30 for bars and 32–35 for headers. Horizontal padding inside rows is 8pt; the left sidebar is the one exception, inset 7pt outside its rows' 8pt (recorded, not to be restyled). Spacing steps follow 3 / 4 / 6 / 8 / 10 / 12 / 24pt, with 8pt by far the most common. Columns and bars are separated by hairline `Divider`s and the panel-to-ground tone change, not by gutters or cards.

Terminal panes follow Herdr's layout exactly. Split borders are draggable, and `pane_gaps` comes from Herdr's config.

## Elevation & Depth

The resting window is flat. Depth comes from tone: Panel Shade around Terminal Ground, translucent surfaces for selection and hover, and hairline dividers. When another app is frontmost, the whole window dims while live output stays readable.

### Shadow Vocabulary
- **Palette lift** (`0 6px 18px rgba(0,0,0,0.28)`): Go to File and the command palette, with an 8pt radius and a `primary` 12% hairline stroke.
- **Toast lift** (`0 3px 8px rgba(0,0,0,0.20)`): in-app agent toasts on `.regularMaterial`.
- **Drag lift** (`0 2px 3px rgba(0,0,0,0.18)`): an explorer item being dragged.
- **Sheet edge** (`3px 0 6px rgba(0,0,0,0.20)`): the edge of a document panel sliding over content.
- **Paper** (dark `0 0 16px rgba(0,0,0,0.35)`, light `0 1px 2px rgba(0,0,0,0.06)` + 12pt blur at 8%): the Markdown preview page.

### Named Rules
**The Flat By Default Rule.** Shadows belong only to layers that float above the window: palettes, toasts, drag previews and sliding panels. Sidebars, rows, bars and fields never cast one.

## Shapes

Corners are small and consistent with macOS list selection. Sidebar rows use 4pt. Palette, Git and command rows, small fields and badges use 5pt. Floating panels (palette, find bar, toasts, settings cards) use 8pt. Focus and drop outlines are 1pt accent strokes at the shape's radius (4pt on sidebar rows). Status marks are 6pt circles; a ring is a 1.25pt stroke and the faint dot is 3pt. Panes, sidebars and the tab row are square, and nothing in the chrome goes above 12pt.

## Components

### Sidebar and list rows
Quiet until touched.
- **Shape:** 4pt corners, 8pt horizontal padding, and the whole row is hit-testable. Space rows are `metric(27)` high; agent rows `metric(44)`, or `metric(59)` with a summary line.
- **Name:** Space and agent names use body at medium (500) weight.
- **Focus:** a 1pt accent outline, drawn by the row itself.
- **Rest:** text and an SF Symbol or status dot on the panel; no fill.
- **Selected:** `Color.primary` at 8% (sidebar) or Raised Surface at 85% (palette, Git and Quick Open rows, 5pt corners).
- **Hover:** Hover Surface at 35%.

### Section labels
SPACES, AGENTS, EXPLORER, REPOSITORY, HOST and QUOTAS use the uppercase Label style in secondary color, followed by an SF Symbol, with 8pt × 3pt padding. Actions for the section (add, filter, refresh) sit at the right edge as plain icon buttons. A collapsible section (HOST, QUOTAS, GITHUB, CREW STATUS) puts its disclosure chevron first, at the tiny size, so every disclosure in the window opens from the left; the right edge stays for actions.

### Tabs and segments
Terminal and document tabs in the titlebar are plain buttons with an SF Symbol and a label; a dirty document shows a 5pt Unsaved Peach dot.

Switches between views inside a section (Files/Changes/History/Branches, Issues/Pull Requests, Agents/Crew) all use `PanelTabStrip`: an SF Symbol and a label per tab, secondary text at rest, and the selected tab in semibold primary text with a 1pt accent underline. Tabs that do not fit move to an "All tabs" overflow menu; the selected one always stays visible. Don't use a segmented picker for these.

### Buttons
- **Plain** (the default, about 70 uses): icon or text buttons with no chrome, used in rows, bars and section headers.
- **Prominent** (`.borderedProminent`, accent): only for the one action that completes a sheet or dialog (Turn On, Authorize Key, Save).
- **Bordered / Link:** standard macOS styles for secondary actions in settings and dialogs.

### Fields
Search, commit and branch fields use a Raised Surface fill at 60% or `primary` at 6%, with a `primary` 14% hairline and 5pt corners. Focus is the system focus ring in the accent tint.

### Floating panels
Quick Open, the command palette, the terminal find bar and toasts use an 8pt radius, a hairline stroke and a shadow from the Palette or Toast lift. Toasts use `.regularMaterial`; palettes and the find bar use Panel Shade.

### Agent status mark (signature)
A 6pt dot in the agent's state hue, drawn before the Space or agent name. It becomes a ring (1.25pt stroke) once a finished agent has been seen, and a faint 3pt dot when the state is unknown. A Space row's bell also marks a blocked agent, so the state is not told by hue alone. Agent rows stack: the agent's name or task (body, medium; the task follows a given name in regular weight), then its state and time, program and tab in secondary text, then, while it asks, its question at full strength on up to two lines. "Needs you" is semibold in the readable error color; no other word is colored. An agent at rest has its title in subtext. The list keeps the order of the tabs, in a group per Space whose title is caption semibold in secondary color; pinned agents have a group of their own on top. A state never moves a row. The counters of waiting and finished agents are on the AGENTS header, over its three tabs, and are not drawn at zero. Crew roles and Board decisions use the same row.

### Metrics
HOST and QUOTAS show labels in caption semibold, values in the code font, and thin rounded bars filled with the accent or a quota hue.

## Do's and Don'ts

### Do:
- **Do** read every color from the active `WoolooTheme`, and check a change under a light theme (Catppuccin Latte) as well as the default dark one.
- **Do** derive sizes from `WoolooTypography` and heights from `typography.metric(_:)`.
- **Do** use stock macOS controls, menus, sheets and SF Symbols wherever they exist. Build custom rows only where density requires it.
- **Do** keep agent-state colors and marks identical to Herdr's TUI.
- **Do** show what an agent is asking at full strength: a blocked agent's detail uses Primary Text, other agents' details Secondary Text.
- **Do** keep terminal surfaces outside SwiftUI styling. Chrome changes must not add work per frame or per keystroke.

### Don't:
- **Don't** use accent or state hues as decoration, section backgrounds or brand flourishes.
- **Don't** add shadows, cards or large radii (over 8pt) to resting chrome; the window should not look like Electron or web-app chrome.
- **Don't** use gradients, glows, neon or "sparkle" purple to signal agent or AI features.
- **Don't** add icon-heavy toolbars, permanent panels or badges that carry no state; that is IDE clutter.
- **Don't** hardcode a point size or a hex color in a view.
- **Don't** use `.tertiary` for text someone needs to read.
- **Don't** use weights above semibold in the chrome.
