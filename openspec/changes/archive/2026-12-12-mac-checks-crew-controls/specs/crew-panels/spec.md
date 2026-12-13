## ADDED Requirements

### Requirement: Accessible Crew startup cancellation
While Crew is starting, wooloo SHALL expose the progress status and an independent Cancel button to accessibility clients.

#### Scenario: Cancel while the helper is running
- **WHEN** the user activates Cancel during a Crew start
- **THEN** wooloo cancels the running start and reports its stopped state in the Crew sidebar.
