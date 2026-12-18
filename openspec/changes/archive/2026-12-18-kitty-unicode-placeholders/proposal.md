## Why

Issue #405. Claude Code shows images inline (for example browser screenshots) through the kitty graphics protocol with Unicode placeholders: a virtual placement (`a=T,U=1`) plus cells holding U+10EEEE and row/column diacritics. In herdr-core panes, libghostty-vt places the image correctly below the text, but wooloo also draws the placeholder characters as text. Fira Code has no glyph for them, so fallback glyphs cover the image. Ghostty and the Herdr app skip those cells when drawing text.

## What Changes

- `VTTerminal` reports placeholder cells (first scalar U+10EEEE) as blank cells, keeping their width and colours, so no glyph is drawn over the image.
- The virtual placement's strips keep reaching the surface as before.
- A unit test covers a placeholder image as Claude Code sends it.

## Capabilities

### New Capabilities

- `terminal-images`

## Impact

Only herdr-core panes (`Vendor/GhosttyVt/Sources/WoolooTerminalEngine/VTTerminal.swift`). Classic Herdr panes receive surfaces Herdr already composed and are unchanged. Copying text no longer includes placeholder characters from the viewport rows wooloo reads.
