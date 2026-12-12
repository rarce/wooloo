## Why

The Compare sheet opened from a Settings write conflict stops responding to window-edge drags on macOS. Larger diffs are difficult to read in the resulting fixed area.

## What Changes

- Add a resize control to the bottom corner of the Compare sheet.
- Keep the comparison content at or above 700 × 420 points, scaled with the app's typography.

## Capabilities

### New Capabilities

- `settings-conflict-comparison`: Resizing the comparison of the file on disk and the user's edits.

### Modified Capabilities

None.

## Impact

The control is confined to the Settings conflict comparison.
