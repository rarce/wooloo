## Context

All six findings are places where a spec or a title says one thing and the code another. This change makes the code do what the spec says and, where the spec is wrong, fixes the spec. Nothing here changes what an action writes, what is read from git, or the rows' geometry.

## Decisions

### 1. The formatter is the default, not a per-host argument (F7)

`DiffRowInputs.headers` is `HunkHeaderFormatter()`. Hosts build `DiffRowInputs(...)` in five places (the review, a file or commit tab, Compare with Disk, the Settings preview, the tests); a default is the only way a sixth cannot forget it, and no host wants git's raw line. `RawDiffHunkHeader` stays, for a test or a caller that asks for the raw text by name.

The row carries the title only (`DiffRow.hunk(String)`), so the tooltip is looked up from the hunk the row's id names: `hunk.header`, git's line exactly as printed. A hunk that is also in the index (the All scope) adds a second line: "Partly staged" (N13) or "Also staged". The accessibility label is unchanged: it already reads ranges and counts, and falls back to "Hunk, <title>" only when it has no hunk.

Snapshots that show a hunk header (`diff-unified`, `diff-split`, `compare-disk-*`) change; they run locally only and are re-recorded on a Mac (N17).

### 2. Seven commands: five work, one goes (N6)

| Command | Decision | Availability | Effect |
|---|---|---|---|
| Expand All Files | works | some file of the diff is folded | unfolds every file, as a click on each header would |
| Collapse All Files | works | some file of the diff is not folded | folds every file |
| Copy Lines, Old Side, New Side, Patch | work | `DiffTableController.availability(of:)` says so for the current selection | `DiffTableController.copy(kind)`, the call ⌘C and the context menu end in |
| Commit… | **removed** | n/a | n/a |

Folding is owned by `DiffTableHost.Coordinator` (the table reports a toggle; `ReviewSession.collapsed` mirrors it). The commands therefore go through the controller like context expansion does (`DiffExpansionControl`): a pair of closures the coordinator fills in, so the review does not keep a second copy of the folding state. Folding all files asks for no patch (a folded file is never asked for) and unfolding asks only for the files near the viewport, as scrolling does, so Expand All on 50 files starts no burst.

Commit… has no target. The review has no commit surface, the Git bar's commit flow belongs to the window and takes the window's selection and the Space's repository, and a menu item in the Review menu that opens it would run it against a state the review does not control. Listing a command that does nothing is the defect; the honest fix is to not list it. `ReviewCommand.commit` is deleted with its title and group entry; Review menu, palette and the "Every review command is declared" requirement lose it.

Copy availability reads the table's selection when the menu is validated, as the context menu does; no new state.

### 3. Branch without a base (N11)

`ReviewSession.branchBase: ReviewBranchBase?` is nil until a read resolves it. It is resolved in the read of a Branch scope (already done there) and, for the other scopes, once per `initial` or `manual` read, because the base can only change with a branch or a config change the person made. Resolving costs one or two `git` calls (a batch for `origin/HEAD` and `init.defaultBranch`, then one that checks which candidates exist), once per open and once per manual refresh, not per refresh the review makes itself. **It never holds up the list**: the read is applied first (`state.apply`, rows, patches), and the base is looked at afterwards, under the generation token the review had then, so the picker's Branch state may follow a moment later; a scope change or another diff in between drops the answer. A Branch read that finds the base gone sets it itself, with the fallback.

- `branchNote` is the reason when `branchBase` is `.unavailable`, else nil.
- The picker's Branch tag is `.disabled(branchNote != nil)` and the picker has the reason as its help. Whether a segmented `Picker` greys one segment is not something Linux can show, so `select(.branch)` also refuses (reason into the message strip, scope unchanged), whatever the control lets through; the menu command and the palette entry are unavailable with no base.
- A base that was there and is gone while Branch is shown (the branch was deleted): the failed read sets `branchBase`, returns the review to Unstaged and shows the reason, instead of `error`'s full-screen "Could not read changes". Other failures of a Branch read keep the error screen: they are not about the base.
- The initial scope choice (Unstaged, Staged, then Branch) already skips a Branch read that fails.

### 4. The result of an action, in the strip (N3)

Two kinds of message live in the strip, with different lives:

- `actionMessage` (existing): refusals and failures. It stays until the next action, as today (N16 is not this change).
- `resultMessage` (new): `ReviewResultMessage { id, text, canUndo }` (in `ReviewAnnouncement.swift`, Foundation-only). Set where the announcement is spoken (`finish` for a stage, unstage, discard, stage all viewed; the undo and redo steps for "Undid…"/"Redid…", with no button), with the same text, so the strip and VoiceOver say the same thing and the strip's "⌘Z to undo" is the one the announcement has.

Rules, each a test:

- Setting a result clears `actionMessage`; setting `actionMessage` clears the result: one message at a time, the newest.
- A result expires after `resultLifetime` (default 6 s), **except where that would take its Undo away from someone reaching for it (WCAG 2.2.1)**: it does not expire while the pointer is over the strip or its button has the keyboard (the view reports it as `isStripHeld`; the result is then "due" and goes 1.5 s after the pointer or the keyboard leaves (`resultGrace`), unless it is held again, VoiceOver is on, or a newer message has replaced it), and while VoiceOver is running (`isVoiceOverEnabled`, injectable) it stays until the next message or action, whatever the time. A timer task per message holds its `id`; a newer message, or an earlier clear, makes it a no-op. Tests set a short lifetime and await it.
- A new action, an undo or redo step starting, and a scope change clear it.
- The Undo button (only when `canUndo`) calls the **review's own** `undoManager.undo()` directly, the step ⌘Z takes, and is disabled while `undoManager.canUndo` is false (an action runs). It does not go through the responder chain, so it works when the table does not have the keyboard (a note field, the find bar, the file list), where ⌘Z would go to that field. The manager's own rule is kept: a step that no longer applies (the file changed after the discard) is refused with the reason ⌘Z gives ("Not undone: …"), which replaces the result in the strip. The button gives the keyboard back to the table, as the header buttons do, so ⌘Z, Redo and the keys keep working.
- Nothing about VoiceOver changes: `announce` is called where it is today.

The strip announces nothing by itself (it is `accessibilityIdentifier`d text, and `announce` already speaks it), so a result is not read twice.

### 5. Two names (N13, N14)

The tooltip of a partly staged hunk is "Partly staged" (the title already says it). The command is "Wrap Lines": it flips the one global setting, as the View menu's does, and the Review menu entry sits in the Reading group next to the other global-looking options. The palette lists it under "Review", the View command under its own group.

## Risks

- A segmented picker may not grey a single segment on macOS: the guard in `select`, the unavailable menu command and the help text make that cosmetic (Mac check 4.2).
- The default formatter changes every host at once: a hunk the formatter cannot read (counts that do not add up, a truncated patch) still shows git's raw header (spec, "Counts that cannot be right").
- Folding all files on a very large review rebuilds the rows once (a refresh of the coordinator), the cost of one header click.
