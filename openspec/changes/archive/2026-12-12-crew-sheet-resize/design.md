## Context

The Instructions editor has a flexible height, but its attached sheet does not respond to a native corner drag on the tested Mac.

## Decisions

Reuse Compare's AppKit-backed resize control. Reserve space for it beside the Crew footer actions. The editor continues to take the height offered by the sheet and shares the existing draft binding.

## Risks / Trade-offs

The footer reserves a small amount of horizontal space for the control. The drag leaves the rest of the sheet in place while keeping the control above the Dock.
