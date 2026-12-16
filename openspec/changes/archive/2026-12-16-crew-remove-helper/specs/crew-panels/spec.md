## MODIFIED Requirements

### Requirement: Read-only crews
Wooloo SHALL say why it can't edit or start a crew it does not support.
#### Scenario: A crew wooloo can't edit
- **WHEN** the manifest has roles of another agent than Claude, a tree topology, or memory that is not JSON
- **THEN** the sheet names those roles, that topology or that memory as the reason, shows the definition read only, offers no way to start it, and points to the herdr-crew command-line tool, installed separately.

## ADDED Requirements

### Requirement: One Crew engine
Wooloo SHALL read, edit, plan and start crews with its own engine only, and SHALL NOT bundle or run the herdr-crew helper.
#### Scenario: Bring a crew up
- **WHEN** the user chooses Bring Crew Up… for a crew wooloo can edit
- **THEN** wooloo shows the same startup plan as Start Crew…, and for a Space without a crew it shows its setup assistant, never a terminal running herdr-crew.
#### Scenario: Copies from earlier versions
- **WHEN** Application Support holds helper copies an earlier version installed
- **THEN** wooloo leaves them in place.
