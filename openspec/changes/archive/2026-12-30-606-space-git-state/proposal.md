## Why

Issue #606. The list of Spaces can be up to date while the branch under Explorer is not. They are two separate reads: Herdr
looks every 1.5 s, and Explorer reads Git by itself, once per window, only while wooloo is the active app, and every refresh
cancels the read of the branch before it. The branch of the Space shown before can also stay under the name of the new one.

## What Changes

- One Git state for each worktree in the whole app: branch, upstream, ↑↓, remotes, branches and worktrees. The Git bar, the
  Branches and Worktrees panels and the ↑↓ of the Space on screen read it, in every window.
- Its reads are never cancelled: a refresh asked for meanwhile is one more read after it, and reads are paced.
- It keeps updating while the window can be seen and another app is active, and stops while the window is minimized or covered.
- Another Space never shows the branch of the one before. When a read fails or takes long, the last branch stays, dimmed,
  with its time; after a failure also with the reason and Try Again.
- Herdr's branch and ↑↓ start a read when they change, and bring the Space's folder after a `cd`.
- A dead SSH line ends in about 20 s.

The branch's name in each row of the Space list is left for later.

## Impact

- New: `SpaceGitState.swift`, `SpaceGitViews.swift`, `docs/space-git-state.md`; `docs/proposals/space-state.md` comes to `main`.
- `WorkspaceGitBar`, `WorkspaceRepositoryView`, `WorkspaceExplorerModel` (`gitReloadToken` goes), `WorkspaceBrowserView`,
  `HerdrDestinations`, `HerdrConnection`, `HerdrAgentView`, `WorkspaceFiles+Git`, `WorkspaceFiles+Transport`.
- Documents, Review, selection and filters keep their own state.
