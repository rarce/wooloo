## Context

The comparison is an attached sheet inside Settings. The sheet can ignore native window-edge drags even when its style mask includes the resizable style.

## Goals / Non-Goals

- Give the comparison an on-screen drag control for both axes.
- Use the comparison's existing typography-scaled minimum.
- Leave the comparison and conflict resolution actions in place.

## Decisions

The grip measures the drag in screen coordinates so the anchor stays stable when the sheet moves during resizing. It resizes the sheet's content within its window limits.

## Risks / Trade-offs

A footer reserves room for the grip so it stays reachable without covering the diff scrollbar.
