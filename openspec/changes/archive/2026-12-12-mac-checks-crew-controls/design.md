## Context

The Crew sidebar has a single progress accessibility element that contains the progress label and Cancel. SwiftUI combines its children and drops the link-style button from the accessibility tree.

## Decision

Group only the indicator and its progress text. Keep Cancel as a sibling so the progress remains concise and the action retains its native button semantics.
