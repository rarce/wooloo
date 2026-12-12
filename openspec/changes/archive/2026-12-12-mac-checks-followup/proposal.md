## Why

Issues #296, #297 and #300 contain macOS-only checks that remained open after PR #308. Record which behaviors can be verified against the app and the evidence for any remaining checks.

## What Changes

- Exercise sidebar pointer and keyboard feedback on macOS.
- Exercise Settings resizing, keyboard navigation, VoiceOver and SSH state transitions.
- Exercise Crew start, cancellation, ownership, editor, board and document save routing in a disposable checkout.

- Fix files left loading in herdr-core because document access looked up the TUI connection identity.

## Capabilities

- `workspace-document-access`: Scope file loads and saves to their exact open backend, including herdr-core.

- `crew-panels`: Apply the selected text size and theme to the Crew sheets and board.

## Impact

The validation report covers wooloo, an isolated Herdr core and an isolated SSH target. All application fixtures are disposable.
