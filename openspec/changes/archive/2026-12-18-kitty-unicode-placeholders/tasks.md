## 1. Engine

- [x] 1.1 `VTTerminal.readRow()`: report cells whose first scalar is U+10EEEE as blank, keeping width and background

## 2. Tests

- [x] 2.1 `CoreTerminalInputTests`: a PNG placed with `a=T,U=1` and placeholder cells reaches the surface as images at the cells' place, and the cells are blank
- [x] 2.2 Build and run the unit tests; run `scripts/core-terminal-bench.sh`

The Mac check (a Claude Code screenshot in a herdr-core pane looks as in the Herdr app) stays open on #405 (`needs-mac`).
