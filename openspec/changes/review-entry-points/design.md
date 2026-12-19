## Context

`ContentCommands.openReview(root:revealing:)` already opens, or shows, the review tab of a worktree and asks its session to reveal a file and line (the editor's ⌥-click uses it). `openReviewChanges()` and `chooseReviewWorktree()` are the menu's two ways in, with `WoolooCommandAvailability.canOpenReview` deciding whether they apply. What is missing is a way in from where a person is already looking at changes, and a key.

## Decisions

### 1. Where the button goes

- **Header of the Changes tab.** The explorer's header row has, on Files, the "Modified only" filter and the refresh button. On the Changes tab the filter has no meaning and its slot (it is kept in the layout but hidden today) is free, so **Review** takes that slot there: a text-and-icon button ("Review" with the `doc.text.magnifyingglass` symbol), small and plain like its neighbours. Files keeps its filter, so the header does not change width between tabs.
- **`WorkspaceGitBar`.** The bar is shown on Files and Changes whenever the worktree has Git, so the button goes **in its status row** (the worktree menu, the branch and the sync control), where it is visible on both tabs; the Changes header has its own. The row is narrow: the button is a `ViewThatFits` of "Review" with its symbol and the symbol alone, the label staying as its accessibility label. The bar takes `onOpenReview` and `changeCount`, which the browser passes from its listing on either tab (the listing holds the changes whichever tab is shown; the Changes tab's own count is the same number), so one rule decides both buttons.
- Both call one closure, `onOpenReview(root)`, which ContentView wires to `commands.openReview(root:)` for **that view's worktree** (`location.root`), not to the focused pane's: the button belongs to the list it is in.

### 2. Availability, with its reason (pure)

`ReviewEntry.availability(hasGit:, changeCount:, canOpen:) -> Availability` (Foundation-only, `ReviewEntry.swift`) is `.available` or `.unavailable(reason)`:

| State | Reason (the button's help and accessibility hint) |
|---|---|
| the Space cannot take file actions now (`canOpen` false) | "Review is not available in this window right now" |
| no repository | "Not a Git repository" |
| no changes | "No changes to review" |

The order is as listed: the first that applies wins. "No changes" means the Changes list is empty; the review's own scopes (Staged, Branch) can hold more than the list, but the entry is about what is changing now, and the menu command, which has no such condition, stays for the rest. The header button and the Git bar's both read this one function, so they cannot disagree, and a test covers each reason.

### 3. The key: ⇧⌘R

Open Review Changes gets **⇧⌘R**. The candidates and why:

- ⌘R is Refresh Files; ⌥⌘R is "Reveal in Finder" in the explorer; ⇧⌘R is used by no menu, palette command, explorer or editor key, by none of Herdr's default direct bindings (its `r` is `prefix+shift+r`, Reload Config, which needs the prefix), by CodeEdit's editor, or by macOS in the Spanish layout (⇧⌘R is Safari's Reader and nothing system-wide). `r` is a letter, so it sits in the same place on every layout.
- Unlike the other review keys it is **not** "keyed": it fires wherever the window is, because it opens the review from a terminal or an editor, which is its purpose. `ReviewCommand.needsTableKeyboard` therefore becomes `shortcut != nil && self != .find && requirement == .reviewView`: still "has a key and is not Find" for every command it was true for, and false for the two opening commands. Find and the key-free commands stay as they are, so `ReviewCommandTests.testOnlyFindDoesNotNeedTheTablesKeyboard` is unchanged. The palette restores no focus for the open command.
- **A terminal that has the keyboard** does not take it, unless the person bound ⇧⌘R in Herdr's own config: a terminal handles a ⌘ chord only when it is the first responder and only if Herdr binds it (`TerminalShortcutRoutingTests`), so with no such binding the menu gets the key and opens the review. With one, the person's own binding wins in the terminal, as it does for every other key of the menu.
- Tests: the key is in the shortcut table; no other command of the menu, the palette, the editor or the explorer has it (a test over everything, not per group); it is not a Herdr default; the explorer's monitor lets it through; the terminal's routing for the unbound case (the chord is not handled, so it reaches the menu) and the bound one (the terminal takes it).

Open Review Changes and Review Worktree… keep their menu group ("Opening") and, with the key, the palette lists the shortcut.

### 4. Opening a file from Changes

| Gesture in Changes | Today | After |
|---|---|---|
| single click | preview diff tab | **unchanged** |
| Space (open preview) | preview diff tab | **unchanged** |
| double click, ⏎ (Open) | a diff tab, kept | **the review, revealed at the file** |
| context menu "Open Changes" | a diff tab | "Open in Review" (⏎) first, then **"Open Diff in Tab"** (the old behaviour) |

A double click is "I want to work on this", which is what the review is for; a single click is "what is this?", which the preview tab answers faster and replaces by the next click. So the per-file tab stays one click and one menu item away, as the issue asks. The open file ("Open", opens the document itself) is unchanged.

`ContentCommands.openReview(root:revealingChange:)` opens the review of `root` and reveals the change's file: the header of the file (`requestReveal(path:line: 0)`: no hunk starts at line 0 of a modified file, so the session scrolls to the file's header, and the pending reveal waits for the patch when it is not loaded, as the editor's does). The one imprecision: a deleted file's hunk starts at line 0 (`@@ -1,3 +0,0 @@`), so the session scrolls to its hunk header, one row below the file header; accepted.

### 5. The scope that holds the file

The review's default scope is Unstaged, and a file whose changes are all staged is not in it: `requestReveal` would wait for a file that never arrives. `ReviewEntry.scope(for change:, current:) -> ReviewScope?` (pure) returns the scope to switch to, or nil to keep the current one:

- the file has only staged changes (`stageState == .all`) and the review is on Unstaged → **Staged**;
- the file has unstaged changes (`.none` or `.partial`, an untracked file included) and the review is on Staged → **Unstaged**;
- All and Branch hold both, so they stay.

`ReviewSession.select(_:)` is the existing public call; it resets the read, drops the one under way (the generation counter) and queues a new one, so choosing a scope while the first read is in flight is safe. **A scope switch is the person's own, with its costs:** it clears the folds, the selection, a pending "and Next" and the Find results of that review, as picking the scope in the picker does. That is why the entry switches only when the file is not in the scope the review is on, and never otherwise.

**Opening into a review that is not open yet** reads once in the right scope, not twice: the entry sets the scope before the session's first read (a path for a session not yet opened that only sets `scope`), and the first read is then the one of that scope. A test counts the listings (one effective listing in Staged), checks that the viewed marks are loaded and that the reveal lands. If the session's first read cannot be steered without touching its start-up, `select` is used and the first read, dropped by the generation counter, is the only waste.

### 5b. A reveal does not outlive its listing

`requestReveal` stores the target and `applyPendingReveal` keeps it until the path shows up. Today that is right for the editor's ⌥-click, where the file is certainly there. For an entry that *guessed* a scope (a race with an agent that unstages the file, a stale explorer) it is wrong: minutes later, when the file appears, the review would jump to it and the person lose their place. So a reveal has a lifetime:

- **(a)** `resetForScope()` clears `pendingReveal`, since a reveal belongs to the scope it was asked in. The entry calls `select` *before* `requestReveal`, so its own reveal survives. The one reset that is not the person's, a new tab's first read falling through to the first scope that has changes, keeps the reveal (`resetForScope(keepingReveal: true)`), or opening into a tab with nothing unstaged would lose it.
- **(b)** A reveal is **dropped after the first complete listing of the current generation that does not contain its path**: a successful read of the scope, after `state.apply`, whose entries lack the path. A listing that has it keeps the reveal until the patch is loaded, as now. The rule is pure (`ReviewEntry.settleReveal(path:listed:) -> keep | drop`) and tested on Linux. **A path-limited `refresh(paths:)` is not a complete listing for settling**: only a read of the whole scope settles.
- **(b2)** **When the entry does not switch scope**, the review may be open and already listed, so no read would follow the reveal and a wrong guess would stay pending. The entry then also asks for one ordinary read, `session.refresh(manual: false)`, and the settle applies after it. When it does switch scope, `select` already queues the read.
- **(b3)** **Only a read that started after the request settles it.** A complete read already running when the entry asks may have listed the scope before the file changed, and would drop a correct reveal with a false "no changes". Reads carry a start sequence, `requestReveal` records the latest one, and `settleReveal` acts only on a read with a later sequence; the next read lists the file and the reveal lands. A test holds a read (`readHook`), asks, and releases it.
- **(c)** The refusal says so, in the status line the session already has (`actionMessage`, shown under the header): "a.txt has no changes in Staged". A reveal that is dropped silently is a click that did nothing.

**Every caller of `requestReveal`** gets the lifetime and the message: the editor's ⌥-click (a file the editor shows may be staged-only and the review on Unstaged: it now says so instead of waiting) and the notes tray. The tray reveals a note that is *located* in the diff of the current scope, so its path is listed and the message never fires there; the notes tests assert it.

**Ownership.** `ReviewSurfaceView.swift` otherwise belongs to #416. #415 owns exactly four pieces of it: `requestReveal`, `applyPendingReveal` and the line of `resetForScope` (with its `keepingReveal` parameter); the call that settles the reveal after a read; and, if the entry needs it, the not-opened-yet path for `select` that only sets `scope` (design 5). Nothing else in that file changes.

Tests (CI, a live session on a sandbox repository): a path absent after the read drops the reveal, and no later scroll happens when the file appears; a person's scope change cancels a pending reveal; the staged-only happy path still lands on its file.

### 6. What is not here

No change to the review's own surface, to the rest of `ReviewSession` or to the keyboard's keys (#416 owns those); the pieces of `ReviewSurfaceView.swift` named in 5b are the exception. The Review menu and palette entries exist already; this adds their key and the buttons.

## Risks

- **The header and the status row are narrow (244 pt by default).** "EXPLORER", the machine icon, Review and Refresh fit; the Git bar's row holds the worktree menu, the branch and Sync as well, so its Review button falls back to its symbol (`ViewThatFits`) with the label as its accessibility label. Checked on the Mac.
- **A review already open at Branch** keeps its scope; a Branch scope that does not hold an uncommitted file does not list it, and the reveal is dropped with its message (5b), not left waiting.
- **`needsTableKeyboard`** gains a clause but not a meaning: it is true for the same commands as before; only `ContentCommands.perform` and a test read it.
