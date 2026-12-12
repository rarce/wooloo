## Context

The earlier pass covered automated Settings and Crew behavior and several live sidebar controls. The follow-up needs independent evidence from macOS windows and from the files and terminal state behind them.

## Goals / Non-Goals

**Goals:** Verify the current checks using isolated app identities and fixtures. Record the exact result and any test limitations.

**Non-Goals:** Change production accounts, connected agents or local configuration.

## Decisions

Use a signed Debug build from the previous PR merge. Give QA its own core, worktrees and Crew helper fixtures. Use a simulated Claude process for terminal startup so a test never starts an external agent.

Keep the backend on file locations so document loads, saves and their cancellation tokens use the exact connection. Preserve the existing TUI identity. Recover the backend of older Core documents from their saved Space key.

Apply the window theme and typography to both Crew presentations at their sheet boundaries.

## Risks / Trade-offs

The native controls available to the test harness set the coverage for pointer, audio and accessibility checks. A focused test and a live UI check are recorded separately.
