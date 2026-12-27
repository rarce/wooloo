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

<!-- impeccable:design-map -->
Name: wooloo
Colors: primary: accent #89B4FA; tertiary: state-working #F9E2AF; neutral: content-background #1E1E2E; tertiary: state-blocked #F38BA8; tertiary: state-done #94E2D5; tertiary: state-idle #A6E3A1 (+9 more in the sidecar)
Fonts: SF Pro (title, heading, emphasis, body, secondary, label, caption); FiraCode Nerd Font Mono (code)
Spacing: xxs 3px, xs 4px, sm 6px, md 8px, lg 10px, xl 12px, xxl 24px
Radius: hairline 2px, row 4px, control 5px, floating 8px
North Star: "The Terminal's Frame"
Rules:
- The Color Means State Rule. Accent and the state hues mark selection, agent state, Git status or diffs.
- The Theme, Never Hardcode Rule. Every chrome color comes from the active `WoolooTheme` (`theme.text`, `theme.accent`, `theme.agentStateColor(_:)`, …).
- The Readable Floor Rule. Any text that carries information reaches 4.5:1 on the panel and the content background in every bundled theme (checked by `WoolooThemeTests`). State hues used as text take their readable variants (`vcsText`, `addedText`, `removedText`, `errorText`, …), which also hold on a selected row and a diff's tints; marks and fills keep the palette's color.
- The Herdr Parity Rule. Agent state colors and marks follow Herdr's own `status_color` and `status_icon`: a dot for working, blocked and done; a ring for idle; a faint dot for unknown.
- The One Scale Rule. Sizes come from `typography.caption … typography.title` and bar or row heights from `typography.metric(_:)`.
- The Weight Ceiling Rule. Semibold is the heaviest weight in chrome.
- The Flat By Default Rule. Shadows belong only to layers that float above the window: palettes, toasts, drag previews and sliding panels.
Elevation:
- Palette lift: 0 6px 18px rgba(0,0,0,0.28)
- Toast lift: 0 3px 8px rgba(0,0,0,0.20)
- Drag lift: 0 2px 3px rgba(0,0,0,0.18)
- Sheet edge: 3px 0 6px rgba(0,0,0,0.20)
- (+1 more)
Don't:
- Don't use accent or state hues as decoration, section backgrounds or brand flourishes.
- Don't add shadows, cards or large radii (over 8pt) to resting chrome; the window should not look like Electron or web-app chrome.
- Don't use gradients, glows, neon or "sparkle" purple to signal agent or AI features.
- Don't add icon-heavy toolbars, permanent panels or badges that carry no state; that is IDE clutter.
- Don't hardcode a point size or a hex color in a view.
- Don't use `.tertiary` for text someone needs to read.
- Don't use weights above semibold in the chrome.
Full: .impeccable/design-full.md (read a section when you need its detail)
