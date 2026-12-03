## 1. Space crew surfaces
- [x] 1.1 Implement roster, setup, plan and inspector using the local Crew contract.
- [x] 1.2 Build and exercise compiled surfaces with isolated test data and run regression checks.

## Verification

The signed macOS app was exercised against a disposable Git checkout and local Core session. Switching tabs restored the Agents filter. Set up crew opened the lead preset, Create Crew wrote the manifest, and Preview startup showed the planned create action. An atomic board update surfaced the current task and urgent decision in Crew Status. Opening the full board displayed the same data. Closing the sheet returned focus to the terminal, and collapsing Crew Status left GitHub accessible.

The packaged helper passed the two-session Core smoke test. App-hosted tests exercised setup, inspection, the preview-only entry, and the narrow roster and status panels. Both updated main-window references passed on replay. The local terminal-rendering baseline also reports a 5,480-pixel difference in unicode-scroll; an earlier run on main recorded the identical difference.
