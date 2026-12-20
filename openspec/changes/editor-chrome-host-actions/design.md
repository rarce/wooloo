## Context

`WorkspaceDocumentView` holds the editor's whole chrome as private members over many `@State` and `@AppStorage` values: `statusBar` and `statusContents(compact:)` (drawn three times for `ViewThatFits`), `documentMenu`, `syntaxPicker`, `indentationMenu` and `indentationControls`. `ContentView.editorView(at:focused:)` passes nine closures (two more have defaults) through the memberwise initializer.

The epic adds to these places: a "Ver cambios" item, a hunk count, a "3 notas" item (status bar), "Mark as viewed", "Go to previous change" (menu), and new host actions (open Review with the tray, history, etc.). Two developers do it in parallel.

## Decisions

### 1. Items are methods on the view, composed in one list

An "item" is a `@ViewBuilder` method of `EditorStatusBar` (or `EditorDocumentMenu`) that returns what the existing code had inline, including its own `if`. The list is the body of the `HStack` (or the `Menu`) that calls them in order. Each item lives in an extension in the file that owns it; adding one is a new method and one line in the list.

Why not a `[Item]` of closures returning `AnyView`: the views would no longer be the same structure (type erasure changes identity and animation), and "no visible change" could not be argued from the code alone. A `@ViewBuilder` method returns the same conditional content as the inline `if` it replaces, so each `HStack` has the same children in the same order, and the spacing, `ViewThatFits` measurements and VoiceOver order are those of today.

The status bar has two lists:

- **Leading items**, on the left and **outside** `ViewThatFits`: the document's status text and the save progress. This is where later issues add their messages (a change on disk, "Change n of m", the notes, "Will overwrite…", the Markdown mode). Nothing in this list can be dropped by `ViewThatFits`, so a message that warns the person of something stays visible at any width; an item defines its own compaction by truncating, never by hiding.
- **Trailing items**, on the right, in the three renderings that stay as they are: `ViewThatFits { items(compact: false); items(compact: true); ScrollView { items(compact: true) } }`. The two orders are written out in full, not derived from one another, because they differ: the syntax picker follows the file facts when there is room (wide: cursor, file facts, syntax, indentation and wrapping) and goes last when compact (cursor, the options menu, syntax), where the facts are not shown.

### 2. A context value instead of making members internal

`EditorStatusBar` and `EditorDocumentMenu` are separate `View`s, so they cannot read `WorkspaceDocumentView`'s private state. `EditorChromeContext` carries what they read:

- `document: Binding<WorkspaceDocument>` (the syntax picker writes `syntaxOverride` and `isPreview`), `cursorPositions`, `showsSource`, `showsTextControls`, `detectedSyntax`, `highlightsSyntax`, `documentStatus`;
- the models the editor owns, `structure: EditorStructureModel` (the symbols) and `lineChanges: EditorLineChangeCoordinator`, as references and not as copies of what they hold, so that a later item that needs more of one does not edit this struct;
- the settings as bindings (`wrapsLines`, `indentUsesTabs`, `storedIndentWidth`, `showsInlineGitBlame`, `syntaxAssociationsJSON`) plus the clamped `indentWidth`;
- the actions the items call: `openGoToLine`, `navigateToSymbol`, `openInDefaultApp`, `defaultAppName`.

`WorkspaceDocumentView` builds it in one computed property. The Go to Line popover stays in `WorkspaceDocumentView` (its `@FocusState` and input are its own) and is attached to the status bar at the call site, so it is anchored to the same view as before.

`typography` and `theme` are read by the new views from the environment, as the old code did.

### 3. `EditorHostActions`

One struct with a field per closure, all defaulted (as the loose parameters were), so tests and previews build `WorkspaceDocumentView(document:)` and set only what they check. `ContentView` builds it once in `editorView(at:focused:)`. `onReviewChange` and `onOpenInReview` stay optional closures: their `nil` means "no review opens here", which the editor reads. `onOpenInDefaultApp` and `defaultAppName` keep their defaults.

The closures that captured values at construction (`[document = ...]`, `[sourceID = ...]`) keep capturing them.

### 4. What does not move

The toolbar (`documentToolbar`, `toolbarRow`, breadcrumbs, `saveButton`) stays: #442 asks for the status bar and the "…" menu, and the toolbar has no pending additions. The find bar, banners and editor stay.

## Risks

- A refactor of SwiftUI chrome cannot be shown unchanged by a unit test. The guard is the structure of decision 1, the existing `editor-*` and `main-window-editor` snapshots (checked on a Mac, collected in #455), and the editor and document tests in CI.
- The two files that construct `WorkspaceDocumentView` in tests (`onSave: {}`) change to the new initializer; no assertion changes.
