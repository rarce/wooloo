## Context

`ContentCommands.openReview(root:revealing:)` already opens, or shows, the review tab of a worktree and asks its session to reveal a file and line (the editor's ⌥-click uses it). `openReviewChanges()` and `chooseReviewWorktree()` are the menu's two ways in, with `WoolooCommandAvailability.canOpenReview` deciding whether they apply. What is missing is a way in from where a person is already looking at changes, and a key.

## Decisions

### 1. Where the button goes

- **Header of the Changes tab.** The explorer's header row has, on Files, the "Modified only" filter and the refresh button. On the Changes tab the filter has no meaning and its slot (it is kept in the layout but hidden today) is free, so **Review** takes that slot there: a text-and-icon button ("Review" with the `doc.text.magnifyingglass` symbol), small and plain like its neighbours. Files keeps its filter, so the header does not change width between tabs.
- **`WorkspaceGitBar`.** The bar is shown on Files and Changes whenever the worktree has Git. Its status row holds the worktree menu, the branch and the sync control; on Changes, the commit editor sits above it. The button goes **in the commit editor's row**, to the left of the Commit control, because that row is the one a person reads as "I have changes, what now": Review, then Commit. The bar takes `onOpenReview` and the change count it already receives.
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
- Unlike the other review keys it is **not** "keyed": it fires wherever the window is, because it opens the review from a terminal or an editor, which is its purpose. `ReviewCommand.needsTableKeyboard` therefore applies only to the commands that need a review view (`requirement == .reviewView`), and the palette restores no focus for it.
- Tests: the key is in the shortcut table; no other command of the menu, the palette, the editor or the explorer has it (a test over everything, not per group); it is not a Herdr default; the explorer's monitor lets it through.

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

`ReviewSession.select(_:)` is the existing public call; it resets the read, drops the one under way (the generation counter) and queues a new one, so choosing a scope while the first read is in flight is safe. Nothing in `ReviewSurfaceView.swift` changes: this change only calls `select` and `requestReveal`.

### 6. What is not here

No change to the review's own surface, to `ReviewSession` or to the keyboard's keys (#416 owns those). The Review menu and palette entries exist already; this adds their key and the two buttons.

## Risks

- **The header is narrow (244 pt by default).** "EXPLORER", the machine icon, Review and Refresh fit; if the machine icon and a long label do not, Review shows its icon only (the label stays as its accessibility label). Checked on the Mac.
- **A review already open at All or Branch** keeps its scope for a file in it, so the reveal always finds it; a Branch scope that does not hold an uncommitted file does not, and the reveal waits as the ⌥-click's does. Rare and harmless.
- **`needsTableKeyboard`** changes meaning slightly (it was "has a key and is not Find"); only `ContentCommands.perform` and a test read it.
