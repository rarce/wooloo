## 1. The text

- [ ] 1.1 `EditorHelp` (Foundation-only): `Topic` (changedOnDisk, keepMine, viewedMarks, keys), paragraphs with `{action}` tokens,
  `Names` constants, `rendered(label:)`.
- [ ] 1.2 Tests: tokens name existing commands with keys, no key-like symbols in the text, the keys of the issue are told,
  every topic is filled, the names in the text.

## 2. The sheet and the pointers

- [ ] 2.1 `editor_help` command: `WoolooCommandItem` ("Help", "Editor and Review Help"), the Help menu, availability
  (always), `ContentCommands`, palette; `ContentWindowModel.showsEditorHelp`/`editorHelpTopic`, the sheet in `ContentView`.
- [ ] 2.2 `EditorHelpView` (SwiftUI, topics, scrolls to the topic, Esc closes; xHooks, no long chains).
- [ ] 2.3 The banner's Help button (`EditorHostActions.onOpenHelp`), and the tooltips of the status bar's notice, the Keep
  Mine message and the viewed item.
- [ ] 2.4 Tests: the command is in the menu list and palette, opens the sheet at the topic; the Mac checks listed below.

## 3. Archive

- [ ] 3.1 CI green; the Mac checks: the sheet at the narrow and wide window, VoiceOver reads the topics, the banner's Help
  opens at Keep Mine, the tooltips; archive (`openspec/changes/archive/<date>-editor-in-app-help`, deltas folded) as the
  last commit.
