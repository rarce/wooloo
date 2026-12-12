# workspace-document-access Specification

## Purpose
Keep document access scoped to the connection that owns the Space while preserving unsaved buffers across reconnects.
## Requirements
### Requirement: Documents use their owning backend
wooloo SHALL load and save Workspace documents only while their owning connection is open, using the exact backend identity.

#### Scenario: Open a Core document
- **WHEN** an enabled herdr-core connection opens a file in one of its Spaces
- **THEN** its editor can read the file and save its changes.

#### Scenario: Recover a saved Core document
- **WHEN** a document saved before file locations recorded their backend is restored into its Core Space
- **THEN** the document uses that Core connection, and an identically named TUI session does not grant access.
