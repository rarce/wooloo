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
