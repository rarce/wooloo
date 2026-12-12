## ADDED Requirements

### Requirement: Resizable Crew management sheet

The Crew management sheet SHALL offer a visible drag control that resizes the sheet without reducing its content below 700 × 480 points. The Instructions editor SHALL grow vertically with the sheet and retain the draft instructions.

#### Scenario: Resize while editing role instructions

- **WHEN** a user enters instructions in a Crew role and drags the sheet control outward
- **THEN** the sheet and Instructions editor grow together
- **AND** an inward drag is clamped to the minimum sheet dimensions
- **AND** the draft instructions stay in the editor
