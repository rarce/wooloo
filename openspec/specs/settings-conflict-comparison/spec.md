# settings-conflict-comparison Specification

## Purpose
Keep the Settings write-conflict comparison readable when a diff needs more room.

## Requirements

### Requirement: Resizable settings conflict comparison

The Settings conflict comparison SHALL provide a visible control that the user can drag to resize the sheet in both dimensions. The comparison SHALL enforce a content minimum of at least 700 × 420 points at the default scale, with the same typography scaling as the rest of the sheet.

#### Scenario: Resize an open comparison

- **WHEN** the user opens Compare from a settings write conflict and drags the resize control outward
- **THEN** the comparison grows with the drag on both axes
- **AND** dragging inward stops shrinking the comparison at the typography-scaled minimum

### Requirement: The comparison is drawn by the diff engine
The Settings write-conflict comparison SHALL show "File now → Your version" through the diff engine's table, read-only, in unified or split mode, and SHALL keep the resize guarantees of the existing requirement.
#### Scenario: Reading the comparison
- **WHEN** Compare is opened from a settings write conflict
- **THEN** the comparison shows the changed lines with their numbers and colours, offers no stage, discard or note action, and lets lines be selected and copied.
#### Scenario: Resizing
- **WHEN** the sheet is resized with the grip, in either direction
- **THEN** the table follows the sheet in both dimensions, wrapped rows re-flow, the sheet never goes below the typography-scaled minimum of at least 700 × 420 points, and the row that was at the top stays at the top.
#### Scenario: Larger text
- **WHEN** the interface text size is larger
- **THEN** the table's cell size follows it and the minimum size scales as before.
#### Scenario: No differences or a failure
- **WHEN** the comparison has no differences, or failed to build
- **THEN** the sheet shows the same message as before, not an empty table.

Checks. CI: `ViewSnapshotTests` gets a `settings-compare` snapshot (new) and `compare-disk-*` re-recorded; `DiffTableViewTests` for the read-only actions. Mac: open a settings conflict, resize with the grip, change the text size, and copy a line.
