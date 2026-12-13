## Why

A native macOS UI check for issue #300 found that the Crew start indicator combines the visible Cancel button with its status text. The accessibility tree exposes progress and omits the button.

## What Changes

- Keep the progress indicator and related text grouped while exposing Cancel as an independent button.

## Capabilities

### Modified Capabilities

- `crew-panels`

## Impact

The Crew sidebar exposes the existing cancellation action to assistive technologies.
