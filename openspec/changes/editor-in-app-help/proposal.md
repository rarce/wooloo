## Why

Nothing in the app explains the editor's rules of "changed on disk", Keep Mine and viewed marks, or the keys that go
with them (issue #482, N17 of the final critique of epic #441). `docs/editor.md` explains them to whoever develops
wooloo; someone who supervises agents with it has to guess why a file says "Changed on disk", what Keep Mine does to
their edits, when a mark is lost, and which key walks the changes. Judged as an ADE's: the person must be able to
understand, without leaving the app, what an agent did to the file and what their next key does.

## What Changes

- **A Help menu item, "Editor and Review Help"** (also in the command palette, "Help: Editor and Review Help"), opens
  a short sheet in the window with four topics: *Changed on disk*, *Keep Mine*, *Viewed marks* and *Keys*. Each is a few
  sentences in the words the app uses ("Changed on disk · 12:03", "View Changes", "Keep Mine", "Mark Viewed").
- **The notices point to it.** The banner of a file that changed under unsaved edits (Compare, Discard Mine and
  Reload, Keep Mine) gets an icon-only Help button (`questionmark.circle`, "Help" for VoiceOver, tooltip "Editor and Review Help") beside its close
  button, outside the group of actions, so it never adds a row to the banner that already stacks at narrow widths; it opens the sheet at its topic; the status bar's "Changed on disk", the
  "Unsaved · will overwrite the disk version" message and the viewed item name the Help item in their tooltips. The status
  bar gets no new control: a layout that is already narrow does not grow.
- **The text cannot go stale on keys.** It is a pure, Foundation-only model (`EditorHelp`): topics whose text holds
  tokens (`{review_mark_viewed_next}`), never typed keys. The sheet fills a token with the key of that command
  (`WoolooCommandItem.shortcutLabel`, which is `EditorCommand.shortcut` or `ReviewCommand.shortcut`), so changing a key
  changes the help. A test fails on any key-like string written in the text, on a token that names no command, and when
  one of the keys of the issue (⌥⌘V, ⌃⌘↓/↑, ⌥⌘P, ⌃⌘⌫, ⌥⌘N) is not told.
- Not changed: `docs/editor.md` stays the developers' map; the help does not copy it, and links nowhere outside the app.

## Capabilities

### Modified Capabilities

- `editor-polish`: adds the requirement that the app explains these rules and keys in its Help menu and from the
  notices.

## Impact

`ContentCommands`/`WoolooApp`/`CommandPalette` (one command), `ContentWindowModel` (one flag), `ContentView` (the sheet),
`WorkspaceDocumentView` (the banner's button, three tooltips), a new `EditorHelp.swift` (pure) and `EditorHelpView.swift`
(SwiftUI). No change to the store, Review or the keys.
