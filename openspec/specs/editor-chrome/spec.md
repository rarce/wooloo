# editor-chrome Specification

## Purpose
How the editor's status bar, document menu and host actions are composed, so that an item or an action is added in one place of its own.

## Requirements

### Requirement: The editor's chrome is composed from items in files of their own
The editor's status bar and the "…" menu of its document header SHALL each be composed from a list of items, each item defined in the file of the feature that owns it, so that adding an item does not edit another item's code. The status bar SHALL have two lists: the **leading items**, on the left and outside any width-dependent hiding, so that none of them is dropped for lack of room, and the **trailing items**, on the right, which compact as the width shrinks and keep their place when they have: the leading items take their short forms, and the document status truncates, to make room for them, and no item is ever cut in the middle of a glyph. The closures the window passes to the editor SHALL be one value, `EditorHostActions`, with a default for every field, so that adding an action adds one field and callers that do not use it do not change.

The items, in order, are:
- Status bar, leading: the document status text (which truncates), the save progress, the message that saving will overwrite a newer version on disk ("Unsaved · will overwrite the disk version from 12:03", shown only while the tab keeps its edits over it; short form "Overwrites disk · 12:03"), the notice that the file changed on disk ("Changed on disk · 12:03", shown only while its tab has a baseline; short form "Changed · 12:03"), the waiting notes of the file's worktree ("3 notes", shown only when there are some, truncating like the status text; while unsaved edits hide notes in the margin it adds an icon, with "Save to see the notes on their lines" as its help and accessibility label), and the cursor's place among the uncommitted changes ("Change 2 of 5", "4 uncommitted changes", "No changes", "Not tracked"; nothing until the file's Git state is known), the viewed state of a file that can be marked ("Mark Viewed" or "Viewed", shown only for a file Review lists, in a repository), and, last, for a Markdown file shown as its preview with changes, the hint "4 changes · not visible in the preview · Split", one button that switches to Split (the changes count of the Preview mode, where the changes item does not appear). The counts and the hint take a short form at a narrow width ("2/5", "4 ± hidden") instead of being hidden, and the document status truncates before they do; the viewed item has the counts' priority and takes its icon alone. A message that warns the person comes before the counts and keeps its place at a narrow width: it takes its short form after the counts have taken theirs, and is never hidden.
- Status bar, trailing, with room: the cursor position (with the selection and cursor counts), the file facts (encoding and line endings), the syntax picker, the indentation menu and the wrap button.
- Status bar, trailing, compact: the cursor position, the options menu (encoding and line endings, selection counts, wrap, indentation) and the syntax picker.
- "…" menu: the location, the path actions (the path, Copy Path, and for a file on this Mac Reveal in Finder and Open in the default application), Review File and Review Change at Cursor after a divider (where a review can open), the commit, and Inline Git Blame. The file's symbols are not listed: the Outline, Go to Symbol and the breadcrumbs are the ways to them.

Splitting the chrome this way SHALL NOT change what is shown: the same items in the same order, the same compaction as the width shrinks, and the same accessibility labels, identifiers, help texts and shortcuts.
#### Scenario: The status bar keeps its items and compaction
- **WHEN** a source file is open in an editor of 900 pt, then of 360 pt
- **THEN** the status bar shows the document status, then the cursor position, the file facts, the syntax picker, the indentation menu and the wrap button when there is room, and the compact position, the options menu and the syntax picker when there is not.
#### Scenario: The leading items come first and do not compact away
- **WHEN** the status bar is drawn at any width
- **THEN** the document status and the save progress are the first items of the leading list, before the trailing items, and are not part of what the width-dependent layout chooses between; the overwrite message and the changed-on-disk notice, then the waiting-notes item, with its icon when notes are hidden (the icon is its short form, so it does not push the trailing items out), the changes item, the viewed item and the Markdown preview's hint follow them there and are not either.
#### Scenario: The trailing items at the minimum width
- **WHEN** the editor of a file with changes that is not viewed is at the minimum window width
- **THEN** the compact position, the options menu and the syntax picker are all shown whole at the right edge, the changes item and the viewed item are in their short forms, and the document status truncates; nothing is clipped.
#### Scenario: A leading count at a narrow width
- **WHEN** the editor of a file with changes is 360 pt wide
- **THEN** the changes item (and the notes item) are still shown, in their short forms, and it is the document status that truncates first; a changed-on-disk notice and the overwrite message are still shown too, in their short forms after the counts', and is not what is cut; the viewed item is its icon.
#### Scenario: The Markdown hint at a narrow width
- **WHEN** a Markdown file with four changes is shown as its preview in an editor of 360 pt
- **THEN** the hint is shown as "4 ± hidden", still a button that switches to Split, with the same layout priority as the counts, and it is the document status that truncates first.
#### Scenario: The menu keeps its items and lists no symbols
- **WHEN** the person opens the "…" menu of a saved local file in a Git repository
- **THEN** it lists the location, the path, Copy Path, Reveal in Finder, Open in the default application, Review File and Review Change at Cursor after a divider, the commit if any, and Inline Git Blame, in that order, and no symbols.
#### Scenario: An action is added as a field
- **WHEN** a feature needs a new action from the window
- **THEN** it adds one field to `EditorHostActions`, defaulted so that existing callers and tests do not change, and an action that opens Review defaults to nil.
