## Context

D10 of the epic asks for every review command as a menu item with a key and a palette entry, enabled only while a review view has the keyboard, with the epic's proposed keys "to close in the table of the openspec of issue 4". The menu, the palette and `ReviewCommand` exist since #386; the keys are `nil` (`CommandPalette.all`). Today `isAvailable` in `ReviewSurfaceView` answers for scopes, refresh, split, wrap, whitespace, file/change movement (which only scrolls), mark viewed and stage all viewed, whenever the review is the focused document. Nothing else is implemented.

The user's keyboard is the Spanish ISO layout: QWERTY letters in the usual places, so letters, digits and arrows behave as on a US keyboard; punctuation does not (`[`, `]`, `\`, `` ` `` need ⌥, `'` is unshifted next to 0, `´` and `` ` `` are dead keys of their own keys).

## Decisions

### 1. The final table

Sources checked: every `KeyboardShortcut` in the repository (menu, palette, `EditorCommand`, `ExplorerFileCommand`, `DocumentFind`), Herdr's default bindings in `HerdrShortcutDefinition.supported` (all are `prefix+…`; the prefix is ⌃⌘B), the macOS system and VoiceOver shortcuts, and CodeEditSourceEditor / CodeEditTextView (`TextView+KeyDown` handles Home/End/PageUp/PageDown and the text-system defaults; it registers no menu key).

| Command | Key | Notes |
|---|---|---|
| Next / Previous Change | ⌃⌘↓ / ⌃⌘↑ | replaces ⌃⌥↓/↑, see below |
| Next / Previous File | ⌃⌘⇧↓ / ⌃⌘⇧↑ | |
| Stage and Go to Next | ⌘Y | free in the app and the editor; no system meaning |
| Unstage and Go to Next | ⇧⌘Y | |
| Discard Change | ⌘⌫ | replaces ⌥⌘Z; the explorer's Move to Trash has the same key |
| Mark Viewed and Go to Next File | ⌥⌘V | free in the app; in Finder it is Move Item Here, no clash in wooloo |
| Add Note… | ⌥⌘N | `ExplorerFileCommand.newFolder` has it, with the tree focused: exclusive by availability |
| Expand Context / Collapse Context | ⌃⌘→ / ⌃⌘← | replaces ⌘' / ⌥⌘' |
| Open File at Line | ⏎ in the table, double click | no menu key: a plain Return as a menu key would take it from every text field |
| Find in Review… | ⌘F | exclusive with the editor's and the terminal's, section 4 |
| Find Next / Previous in the bar | ⌘G / ⇧⌘G | on the bar's buttons while shown, as `DocumentFind` does |
| Line selection | ↑ ↓, ⇧↑ ⇧↓, ⌘A | exist since #389; ⌥↑ ⌥↓ added: by hunk |

**What changed from the epic's proposal, and why.**

- **⌃⌥↓/↑ and ⌃⌥⇧↓/↑ → ⌃⌘.** ⌃⌥ is VoiceOver's modifier (VO keys), so these keys would be taken by VoiceOver when it is on, and the epic wants the review usable with assistive technology; window managers such as Rectangle also bind ⌃⌥ arrows. ⌃⌘ arrows have no system or app meaning (Mission Control uses ⌃ and ⌃⌥⌘ is already Move Space in the app, one modifier away). The table of 1.5 checks the app's own keys; the system side is a Mac check (6.2).
- **F8/⇧F8/⌘F8 dropped.** A menu item carries one key and the function keys are media keys without fn; there is no second binding for the same item in SwiftUI menus. They stay out rather than become hidden duplicate items.
- **⌘'/⌥⌘' → ⌃⌘→/←.** On the Spanish layout `'` is a real unshifted key, but ⌥ on it is another character, a menu key is matched by the character the key makes, and the epic itself says to avoid layout dependent punctuation (other layouts put `'` behind ⇧ or ⌥). I cannot test the Spanish keyboard from here, so the table does not depend on it; arrows are the same on every layout. `⌘[`/`⌘]` fail the same way (⌥ on Spanish).
- **⌥⌘Z → ⌘⌫.** ⌥⌘Z sits next to ⌘Z (undo, which is also how a discard is taken back) and ⇧⌘Z (redo): a slip of one modifier discards instead of undoing. ⌘⌫ is the key people use for "throw away" in Finder and in the explorer here; with the table not focused it does nothing in the review.
- **⌥⌘V, ⌥⌘N, ⌘Y, ⇧⌘Y kept.** Checked against every key in the app: none of them is a menu, palette, editor or Herdr key; ⌥⌘N is the explorer's New Folder, which is only handled while the tree has focus and the review keys only while the table has it (section 2). No Herdr default direct binding uses ⌘ or ⌥ keys, and a binding a person configures with one of these chords is refused by `HerdrShortcutRecording` because it reads the menu's keys (`HerdrMenuShortcuts`), so the terminal keeps the keys it is told about.

The table lives in `ReviewCommand.shortcut`; `WoolooCommandItem` and the menu take it from there, and `ReviewCommandTests` compares it with the table above so that a change is a change of this document.

### 2. Availability: a review "has the keyboard"

A key is matched by the menu before any view sees it, so a keyed item must be disabled everywhere the same key means something else; AppKit and SwiftUI do not consume the key of a disabled item, and the event goes on to the first responder (a terminal, the editor, a text field). Hence:

- `ReviewSurfaceView` registers the commands only while the review is the focused document (as now), **and** the keyed ones answer true only while `session.tableHasKeyboard` is true: the diff table or a non-text control of the review is the first responder. `DiffNSTable` reports `becomeFirstResponder` and `resignFirstResponder` to its controller, which sets the session flag; the flag invalidates the command target so the menu is rebuilt (`PaletteCommandTarget` publishes on registration changes, and the session calls it).
- The find bar, the note composer of #393 and the scope or worktree pickers are not the table: their keys (⌘Y, ⌘⌫, ⌥↓, ⌃⌘←) keep their text meanings.
- ⌘F and Open at Line are different: ⌘F needs only the review as the focused document (it moves the keyboard into the bar), Open at Line is a key of the table itself (`handleKey`, as ↑↓ are), not a menu item.
- The explorer's monitor (`WorkspaceBrowserView.swift:94`) returns the event unchanged unless `treeFocused` and an `ExplorerFileCommand` matches; with the table focused `treeFocused` is false, so it cannot take a review key. With the tree focused the review's keyed commands are unavailable, so ⌥⌘N and ⌘⌫ reach the monitor. Test 1.6 drives the monitor's decision function with both states.
- Terminals: a review is never focused while a terminal is, so every review key is disabled and Herdr's direct bindings and the terminal's own keys behave exactly as now. No Herdr default is a review key.

### 3. Movement and the target of an action

`jump(toKind:)` only scrolls. Keyboard actions need a target, so movement becomes selection: Next Change selects the changed lines of the next hunk (any hunk after the selection's head, or after the top row when nothing is selected, crossing into the next file) and scrolls its header to the top; Previous Change the same backwards; Next/Previous File select the file's first changed line. A selection of all changed lines of one hunk is, for the core, the hunk (same patch), so Stage on it is the hunk button's stage (`ReviewActionsKey` ids are by patch). A selection made by hand with ⇧↓ is a line action.

Commands act on the selection only; with none they are unavailable with a reason, never on "the hunk on screen", because the scroll position is not what the person pointed at.

### 4. "and Next"

The command performs through `ReviewSession.perform` (availability, the busy state, the stale rule, undo: unchanged). The session remembers `(file key, hunk index)` before the action; when the refresh the action started has landed (the same moment `isActing` is released), `ReviewNextTarget.target(after:in:)`, a pure function over the new `ReviewState`, picks the hunk now at that index of that file, else the first hunk of the next file in the list, else nothing, and the table selects it. A refused or undone action keeps the selection. Mark Viewed and Go to Next File picks the next not-viewed file the same way and does nothing more at the last one.

### 5. ⌘F

The three finds are exclusive by availability, which already holds for two: the editor's needs `hasFileDocument` (`kind == .file`; a review is `.review`), the terminal's needs `findsInTerminal && focusedDocumentID == nil`. The review's is `.review` (the registered target answers `review_find` while the review is the focused document). A test builds the three focus states and asserts exactly one of the three commands is available in each, and none when the palette or a sheet is up.

Find in Review searches the lines of the loaded patches (not-loaded files are loaded lazily as the search reaches them, in list order, with a visible count "n of m, searching…") for a plain string, case-insensitive with a toggle; the pure matcher is Foundation-only. Matches select the line (the table's own selection, so Add Note and copy work on a match).

### 6. Hunk and line keys carried over from #392 (task 4.2)

`DiffTableView` already moves the head by line (↑↓, ⇧ extends) and ⌘A selects the file. Added: ⌥↑/⌥↓ move by hunk and select it; the actions of 3 and 4 are the keyboard equivalents of the hunk and line buttons, so there are no separate commands for them.

### 7. Dependency on #393: Add Note

Add Note stays unavailable until #393 is in the epic; the command is declared and keyed now, and its body is the only code that waits. #393's design 7 (b918b18) gives the entry point, all `@MainActor` on `ReviewSession`:

- `canAddNote(for target: DiffTarget) -> DiffActionAvailability`: `.unavailable(DiffOptions.hunkActionsOffReason)` while whitespace is ignored, and `.unavailable(nil)` (no reason) for an empty selection, a `.file` target or revealed context.
- `beginNote(for target: DiffTarget)`: opens the composer for `.lines` or `.hunk`, and does nothing when unavailable.

⌥⌘N is `if session.canAddNote(for: .lines(selection)).isAvailable { session.beginNote(for: .lines(selection)) }`, with `selection` the table's `selection.selectedLines(in:)`; the menu item's availability is the same `canAddNote`, evaluated with the table having the keyboard (section 2). A selection of a whole hunk is passed as `.lines`, as for the other actions, unless #393 says a `.hunk` target is better; the call site is one line to change.

`session.noteActions` (a `ReviewNoteActions: DiffActions` that handles only `.addNote`) is for the table's own action surfaces (context menu, header bar, accessibility actions). Forwarding it into #392's `DiffActions` composition is #393's task 3.7 once #392 has landed, not this change's; this change adds no entry to the context menu or `DiffActionBar`, and uses nothing but `canAddNote` and `beginNote`.

Until #393 is merged, `ReviewCommand.addNote` has its key, shows in the menu and is always unavailable; the test of its availability (task 3.7) is written against the two functions above and is enabled with #393's merge.

## Risks

- A menu key can be matched before `DiffNSTable.keyDown`, so a review key must be absent from the table's `handleKey` unless it is a plain key of the table (↑↓, ⎋, ⏎, ⌘A).
- The first-responder flag is the one new piece of state; if it were stale (the table removed while first responder) every keyed command would stay on. The table resets it in `viewDidMoveToWindow` and `removeFromSuperview`, and a test removes it.
- The system side of ⌃⌘ arrows cannot be checked on this host: Mac check 6.2.
