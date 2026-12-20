## 1. Foundation only

- [x] 1.1 `EditorKeptEdits` (over-version, kept-at, changed-at) and `EditorKeepMine`: the message and its short form, the accessibility label, from a clock time formatter.

## 2. The store

- [x] 2.1 `WorkspaceDocument.kept` and `diskChangedAt`; a `didSet` on `diskState` drops `kept` when the state is not `.changed(version: kept.overVersion)`.
- [x] 2.2 Every place that sets `.changed(version:)` goes through one function that sets `diskChangedAt` from the store's clock when the version is new.
- [x] 2.3 `keepEdits`: a dirty tab records `kept` and keeps its version and state; a clean one reloads.

## 3. The view

- [x] 3.1 `diskNotice` hides the changed banner while `kept != nil`.
- [x] 3.2 The status bar item in its own file (message, short form, Compare, help, one accessibility element, priority above the notice); `EditorChromeContext` gets the Compare action; `EditorStatusBar` lists it first among the leading warnings.
- [x] 3.3 `docs/editor-disk-changes.md` says what Keep Mine does now.
- [ ] 3.4 Archive the change, merging its deltas (the editor-chrome block that is in specs by then, keeping the other items).

## 4. Tests (CI, macOS; the pure ones Foundation only)

- [x] 4.1 The message, its short form and the accessibility label.
- [x] 4.2 Keep Mine, then save: the overwrite question is asked, nothing is written until Overwrite.
- [x] 4.3 Keep Mine, then the file written again: the kept version is forgotten, the banner's condition is back, and the save asks about the newer version.
- [x] 4.4 Keep Mine, then all edits undone: the file is read again and nothing is kept.
- [x] 4.5 Overwrite writes only the version it asked about.
- [x] 4.6 `changedAt` is when the change was detected for a dirty tab, and does not move while the same version is on disk.
- [x] 4.7 Keep Mine on a tab without edits reloads; a save and a reload forget the kept version.

## 5. Checks on a Mac (collected in #455)

- [ ] 5.1 The whole flow with an agent writing, locally and over SSH: edit, the agent writes, Keep Mine, ⌘S asks, the agent writes again, the banner returns.
- [ ] 5.2 The message at a narrow width and with VoiceOver, with the changed-on-disk notice also present.
