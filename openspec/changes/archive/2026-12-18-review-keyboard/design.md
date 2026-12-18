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
- **⌘'/⌥⌘' → ⌃⌘→/←.** Menu keys with ⌥⌘ are matched on `charactersIgnoringModifiers`, so ⌥⌘N and ⌥⌘V are the same keys on every Latin layout, and they stay. The problem of `'` is its position and the dead keys around it: on the Spanish ISO layout `'` sits beside 0, `´` and `` ` `` are dead keys on their own keys, and on other layouts `'` needs ⇧ or ⌥; a key that is dead may produce no character for the menu to match. The epic itself says to avoid layout dependent punctuation, and I cannot test the Spanish keyboard from here, so the table does not depend on it; arrows are the same on every layout. `⌘[`/`⌘]` fail the same way (⌥ on Spanish).
- **⌥⌘Z → ⌘⌫.** ⌥⌘Z sits next to ⌘Z (undo, which is also how a discard is taken back) and ⇧⌘Z (redo): a slip of one modifier discards instead of undoing. ⌘⌫ is the key people use for "throw away" in Finder and in the explorer here; with the table not focused it does nothing in the review.
- **⌥⌘V, ⌥⌘N, ⌘Y, ⇧⌘Y kept.** Checked against every key in the app: none of them is a menu, palette, editor or Herdr key; ⌥⌘N is the explorer's New Folder, which is only handled while the tree has focus and the review keys only while the table has it (section 2). No Herdr default direct binding uses ⌘ or ⌥ keys, and a binding a person configures with one of these chords is refused by `HerdrShortcutRecording` because it reads the menu's keys (`HerdrMenuShortcuts`), so the terminal keeps the keys it is told about.

**Move Space (⌃⌥⌘↑/↓)** is one modifier away from the review's ⌃⌘ arrows and stays available everywhere, as the user chose that binding; a slip of ⌥ moves a Space instead of selecting a change (reversible, Space order only). Accepted knowingly; Mac check 6.2 tries both.

The table lives in `ReviewCommand.shortcut`; `WoolooCommandItem` and the menu take it from there, and `ReviewCommandTests` compares it with the table above so that a change is a change of this document.

### 2. Key routing and availability are different questions

**Routing (a key pressed).** A key is matched by the menu before any view sees it, so a keyed item must be disabled everywhere the same key means something else; AppKit and SwiftUI do not consume the key of a disabled item, and the event goes on to the first responder (a terminal, the editor, a text field). A menu key therefore fires only while the review "has the keyboard": `session.tableHasKeyboard` is true when the diff table or a non-text control of the review is the first responder **and** its window is the key window. `DiffNSTable` reports `becomeFirstResponder`/`resignFirstResponder` to its controller, which sets the flag; the flag is also cleared on `NSWindow.didResignKey` and when the table leaves its window (`viewDidMoveToWindow`, `removeFromSuperview`), so a stale `true` cannot keep the keys on. The flag invalidates the command target so the menu is rebuilt.

**Availability in the palette (a command chosen).** Opening the palette moves the first responder to its text field, so a live check would show every keyed command as unavailable. The palette already lists the commands that apply *at the moment it opens* (`present` is given `WoolooCommandItem.all.filter { isAvailable(availability) }` before the keyboard moves) and remembers the responder it took the keyboard from (`previousResponder`). This change makes that explicit instead of relying on timing:
- `WoolooCommandAvailability` has `reviewKeyboard`, the flag above at the moment it is built; the palette keeps the availability it was opened with (`CommandPaletteModel.openedWith`).
- `runCommandPaletteSelection` dismisses the palette (restoring the responder), re-checks the command against the availability the palette was opened with, performs it, and then calls `controller.focus()` so the table has the keyboard again whatever the command did (a stage that refreshes the list, a find that opened its bar closes it only on ⎋).
- Opened from a terminal or an editor the snapshot has `reviewKeyboard == false`, so the keyed commands are not listed and not runnable.
- While the palette is open, typed ⌘Y/⌘⌫ reach the palette's field, not the review: the live flag is false.

Other rules:
- The find bar, the note composer of #393 and the scope or worktree pickers are not the table: their keys (⌘Y, ⌘⌫, ⌥↓, ⌃⌘←) keep their text meanings.
- ⌘F and Open at Line are different: ⌘F needs only the review as the focused document (it moves the keyboard into the bar), Open at Line is a key of the table itself (`handleKey`, as ↑↓ are), not a menu item.
- The explorer's monitor (`WorkspaceBrowserView.swift:94`) returns the event unchanged unless `treeFocused` and an `ExplorerFileCommand` matches; with the table focused `treeFocused` is false, so it cannot take a review key. With the tree focused the review's keyed commands are unavailable, so ⌥⌘N and ⌘⌫ reach the monitor. Test 1.6 drives the monitor's decision function with both states.

### 2b. What a terminal does with keys, and why none reach it from the review

Read from `TerminalPaneView.swift` and `HerdrShortcuts.swift`:

1. `HerdrTerminalTextView.keyDown` calls `handleShortcut(event)` first; it runs `HerdrShortcutMap.match(event, prefixPending:)`. A key that is the **prefix** (default ⌃⌘B) sets `shortcutPrefixPending` and is consumed; the next key is looked up in the `prefixed` bindings (`prefix+n`, `prefix+c`, …) and consumed whether or not it matches; a **direct** binding (a chord with ⌘, ⌃ or ⌥ the person configured) maps to an action and calls `onShortcut`; anything else is `.pass`, and without ⌘ it is sent to the terminal (⌘ chords go to `super.keyDown` for copy and select all).
2. `performKeyEquivalent` repeats `handleShortcut` for ⌘ chords, so a direct ⌘ binding works through the menu path too.
3. `keyDown` only reaches the terminal when it is the first responder. `performKeyEquivalent` is offered to the window's views whatever the first responder, and the main and side panels can show a terminal and a review at once. **This change makes the terminal handle a ⌘ chord there only when it is the first responder** (`window?.firstResponder === self` in `performKeyEquivalent`), so a direct binding a person configured cannot fire while the review table is focused. Today this cannot matter for the review's keys, since the defaults are all `prefix+…` and `HerdrShortcutRecording` refuses a chord the menu uses, but a hand-edited config is not validated at match time; the guard makes the answer independent of it (Mac check 6.1b verifies both ways).
4. A pending prefix is cleared when the key is consumed or on any `.pass`; with the table focused the terminal gets no events, so nothing is consumed from the review; the pending flag is also cleared on `resignFirstResponder` (added: it has no reset today, so a prefix typed just before moving focus would swallow the next terminal key; 6.1b tries it).

So the order for ⌘⌫ with the table focused is: table not offered the menu's disabled items → menu item enabled → fires; with a terminal focused: menu item disabled → terminal `keyDown`/`performKeyEquivalent` → `match` → `.pass` → sent as the terminal's own key.

### 3. Movement and the target of an action

`jump(toKind:)` only scrolls. Keyboard actions need a target, so movement becomes selection: Next Change selects the changed lines of the next hunk (any hunk after the selection's head, or after the top row when nothing is selected, crossing into the next file) and scrolls its header to the top; Previous Change the same backwards; Next File selects the next file's first changed line; Previous File, from inside a file at a change that is not its first, selects that file's own first change, and from its first change the previous file's. A selection of all changed lines of one hunk is, for the core, the hunk (same patch), so Stage on it is the hunk button's stage (`ReviewActionsKey` ids are by patch). A selection made by hand with ⇧↓ is a line action.

The document diff view (`WorkspaceDiffView` over the same `DiffTableHost`) keeps the same selection movement: ↑↓, ⇧↑↓, ⌘A and now ⌥↑⌥↓ are keys of the table, so they work there too; the keyed menu commands exist only for the review.

Commands act on the selection only; with none they are unavailable with a reason, never on "the hunk on screen", because the scroll position is not what the person pointed at.

### 4. "and Next"

The command performs through `ReviewSession.perform` (availability, the busy state, the stale rule, undo: unchanged). The session records a pending target `ReviewPendingNext {file, hunkIndex, scope, token}` before the action and resolves it later, **not** when `isActing` is released: that moment is when the list read has landed, but the touched file's patch is read again lazily afterwards (`loadPatches`, only for visible files), so at that time the file has no hunks and the target would always be the next file.

`resolvePendingNext()` runs at the end of every list read and of every `loadPatches` pass (after `state.finish`), and decides with the pure `ReviewNextTarget.resolve(pending:in:)`:
- the file is no longer in the list, or no longer has hunks (everything was staged): the first hunk of the file now at the index the file had, else of the next file in the list; when that file's patch is not loaded the file is selected at its header and the pending target is kept for that file, which the same hook completes once it has loaded;
- the file is in the list with its patch loaded: its hunk at `hunkIndex`, else the last hunk of the file when it has fewer, else the next file as above;
- the file is in the list and its patch is not loaded yet: wait.

The pending target is dropped when the person moves the selection, changes the scope, starts another action or when ten seconds pass, so a read that never lands cannot select something later by surprise. A refused or undone action drops it and keeps the selection. Mark Viewed and Go to Next File picks the next not-viewed file the same way and does nothing more at the last one. The announcement (m2) is made when the target is resolved.

**Announcements.** After an action and after an undo or redo, the review posts an accessibility announcement of its result ("Discarded hunk 2 of 5; ⌘Z to undo", "Staged 3 lines in a.txt"), built from the same `actionMessage` text the message bar shows, so VoiceOver users hear what a key did.

### 5. ⌘F

The three finds are exclusive by availability, which already holds for two: the editor's needs `hasFileDocument` (`kind == .file`; a review is `.review`), the terminal's needs `findsInTerminal && focusedDocumentID == nil`. The review's is `.review` (the registered target answers `review_find` while the review is the focused document). A test builds the three focus states and asserts exactly one of the three commands is available in each, and none when the palette or a sheet is up.

Find in Review searches the lines of the loaded patches for a plain string, case-insensitive with a toggle; the pure matcher is Foundation-only. Matches select the line (the table's own selection, so Add Note and copy work on a match). Files the person collapsed are skipped, and the bar says "Collapsed files are not searched" (counting their matches would mean reading them); expanding one includes it. Files whose patch is not loaded are loaded through the normal patch batches (`needingPatch` takes the find's paths too), one batch of `patchBatch` in flight at a time (each batch's completion asks for the next; the screen's own files go first), in list order, with a visible "n of m, searching…"; closing Find clears its paths and cancels what is pending, so it never reads on after it is closed.

### 6. Hunk and line keys carried over from #392 (task 4.2)

`DiffTableView` already moves the head by line (↑↓, ⇧ extends) and ⌘A selects the file. Expand Context (⌃⌘→) expands the gap after the selected hunk by one `DiffExpansion` step (`expand(_, .down, size:)` of the `between` gap, or the `trailing` one for the last hunk); Collapse Context (⌃⌘←) folds every reveal of the selected file (`collapse(file:)`). Each is unavailable with no selection, and Expand when the gap has nothing hidden. Added: ⌥↑/⌥↓ move by hunk and select it; the actions of 3 and 4 are the keyboard equivalents of the hunk and line buttons, so there are no separate commands for them.

### 7. Dependency on #393: Add Note

Add Note stays unavailable until #393 is in the epic; the command is declared and keyed now, and its body is the only code that waits. #393's design 7 (b918b18) gives the entry point, all `@MainActor` on `ReviewSession`:

- `canAddNote(for target: DiffTarget) -> DiffActionAvailability`: `.unavailable(DiffOptions.hunkActionsOffReason)` while whitespace is ignored, and `.unavailable(nil)` (no reason) for an empty selection, a `.file` target or revealed context.
- `beginNote(for target: DiffTarget)`: opens the composer for `.lines` or `.hunk`, and does nothing when unavailable.

⌥⌘N is `if session.canAddNote(for: .lines(selection)).isAvailable { session.beginNote(for: .lines(selection)) }`, with `selection` the table's `selection.selectedLines(in:)`; the menu item's availability is the same `canAddNote`, evaluated with the table having the keyboard (section 2). A selection of a whole hunk is passed as `.lines`, as for the other actions, unless #393 says a `.hunk` target is better; the call site is one line to change.

`session.noteActions` (a `ReviewNoteActions: DiffActions` that handles only `.addNote`) is for the table's own action surfaces (context menu, header bar, accessibility actions). Forwarding it into #392's `DiffActions` composition is #393's task 3.7 once #392 has landed, not this change's; this change adds no entry to the context menu or `DiffActionBar`, and uses nothing but `canAddNote` and `beginNote`.

Until #393 is merged, `ReviewCommand.addNote` has its key, shows in the menu and is always unavailable; the test of its availability (task 3.7) is written against the two functions above and is enabled with #393's merge.

## Risks

- A menu key can be matched before `DiffNSTable.keyDown`, so a review key must be absent from the table's `handleKey` unless it is a plain key of the table (↑↓, ⎋, ⏎, ⌘A).
- The first-responder flag is the one new piece of state; if it were stale (the table removed while first responder, the window resigning key) every keyed command would stay on. It is reset in `viewDidMoveToWindow`, `removeFromSuperview` and on `NSWindow.didResignKey`, with a test for each.
- The system side of ⌃⌘ arrows cannot be checked on this host: Mac check 6.2.
