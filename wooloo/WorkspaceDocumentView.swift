import SwiftUI
import CodeEditSourceEditor
import CodeEditTextView
import CodeEditLanguages
import MarkdownView

enum WorkspaceDocumentKind: String, Codable {
    case file
    case change
    /// A file's diff within a past commit.
    case commit
    /// A Space's changes reviewed together (epic #385). Nothing opens one yet; the kind is here so an
    /// older session file's reader can skip it instead of failing, see `WorkspaceSessionSnapshot`.
    case review

    var icon: String {
        switch self {
        case .file: return "doc.text"
        case .change: return "arrow.left.arrow.right"
        case .commit: return "clock.arrow.circlepath"
        case .review: return "checklist"
        }
    }
}

/// Syntax highlighting stops for a document with a line longer than `maximumLineLength`, as other
/// editors skip tokenizing long lines (VS Code at 20,000 characters): the editor lays out a line
/// whole, so each batch of highlights re-typeset all of a minified file's one line, and a 1 MB
/// line kept the app busy for a minute after opening it.
enum EditorSyntaxLimit {
    static let maximumLineLength = 20_000

    /// Whether some line of `text` has more than `limit` UTF-8 bytes, which bounds its characters:
    /// a scan for newlines, cheap enough to run whenever the editor is drawn.
    static func hasLongLine(_ text: String, limit: Int = maximumLineLength) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            guard bytes.count > limit, let base = bytes.baseAddress else { return false }
            var start = 0
            while start < bytes.count {
                guard let newline = memchr(base + start, 0x0A, bytes.count - start) else {
                    return bytes.count - start > limit
                }
                let end = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(newline))
                if end - start > limit { return true }
                start = end + 1
            }
            return false
        }
    }
}

/// Whether document editors wrap lines to their width (View > Wrap Lines), for the whole app. The
/// app's defaults are the only place it is kept: views read it with `@AppStorage`, which redraws
/// them when it changes, so open editors rewrap at once.
enum EditorLineWrapping {
    static let storageKey = "EditorWrapLines"

    static func toggle(in defaults: UserDefaults = .standard) {
        defaults.set(!defaults.bool(forKey: storageKey), forKey: storageKey)
    }
}

/// Where to put the cursor when a document opens, e.g. at a search match.
struct WorkspaceDocumentReveal: Equatable {
    let line: Int
    /// UTF-16 range within the line to select.
    let range: NSRange?
    /// An editor navigation target, independent of the LF line numbers used by Git search.
    let absoluteRange: NSRange?
    let token = UUID()

    init(line: Int, range: NSRange?, absoluteRange: NSRange? = nil) {
        self.line = line
        self.range = range
        self.absoluteRange = absoluteRange
    }
}

/// An open file against its file on disk, which something else may write or delete.
enum WorkspaceDiskState: Equatable {
    case current
    /// The file on disk is now this version, while the tab has unsaved edits (or its reload failed).
    case changed(version: String)
    case deleted

    /// The version of `.changed`, nil otherwise.
    var changedVersion: String? {
        if case .changed(let version) = self { version } else { nil }
    }
}

struct WorkspaceDocument: Identifiable {
    /// Stable backup identity, including across Save As and changes to a draft's display number.
    var backupID = UUID()
    var cursorPositions = [CursorPosition(line: 1, column: 1)]
    var scrollPosition = CGPoint.zero
    /// Where the editor was scrolled, as text; a new editor goes back to it rather than to
    /// `scrollPosition` when there is one.
    var scrollAnchor: EditorScrollAnchor?
    /// nil uses automatic detection and file associations.
    var syntaxOverride: String?

    /// One change, so one update of the document store.
    mutating func recordScroll(_ position: CGPoint, anchor: EditorScrollAnchor?) {
        scrollPosition = position
        scrollAnchor = anchor
    }

    /// The Space whose tab row shows this document; see `WorkspaceDocumentStore.showSpace`.
    var space: String?
    let location: WorkspaceFileLocation
    let path: String
    let kind: WorkspaceDocumentKind
    /// The root of the Review this file was opened from, for a file of the repository outside that Review's folder (#489): the
    /// tab's location is then the repository's top level, not the Review's root, and `EditorWorktree` answers with this root,
    /// so the file's viewed mark, notes and Open in Review are the Review's. It never changes while the tab is open:
    /// it is part of `id`, so the same file opened from another Review is another tab. Given when the tab is created
    /// (`WorkspaceDocumentStore.open`, the session's snapshot).
    private(set) var reviewRoot: String?
    /// Full hash for `.commit` documents.
    var commit: String?
    /// Pre-rename path for `.commit` documents.
    var originalPath: String?
    var text = "" {
        didSet {
            guard kind == .file, text != oldValue else { return }
            textRevision &+= 1
            metadata = EditorDocumentMetadata(text)
        }
    }
    /// Changes whenever a file's text does, so an undo step can tell in constant time that the
    /// text is still the one it left.
    private(set) var textRevision = 0
    private(set) var metadata = EditorDocumentMetadata()
    var savedText = ""
    var version: String?
    /// PDFKit state lives with the tab so switching tabs preserves its position and zoom.
    var pdf: PDFPreviewModel?
    var image: ImagePreviewModel?
    /// Identifies the latest load, including a close/reopen of a tab with the same ID.
    var loadRequest = UUID()
    var isLoading = true
    var isSaving = false
    /// True when the file could not be opened as UTF-8 text because it is binary.
    var isBinary = false
    var error: String?
    var errorSource = WorkspaceDocumentErrorSource.load
    /// The banner about `error` was closed. The error stays, so a failed reload is not retried.
    var isErrorDismissed = false
    /// Set when the last read found the file over the byte limit.
    var oversizedFile: WorkspaceOversizedFile?
    /// A `.change` or `.commit` document whose diff was over the read limit: the placeholder it shows in place of
    /// the diff ("Too large to show (2 MB)"), as the review does.
    var diffPlaceholder: String?
    /// Set by the walk of ⌥⌘V: the tab goes to its first change once the gutter has read the changes, until this time.
    var revealsFirstChangeUntil: Date?
    var reveal: WorkspaceDocumentReveal? {
        didSet { if reveal != nil, markdownMode == .preview { markdownMode = .source } }
    }
    /// Markdown and notebooks open as rendered previews; a search reveal shows the source.
    var markdownMode: MarkdownDisplayMode = .preview
    var supportsPreview: Bool { MarkdownDisplayMode.supports(path) || NotebookDocument.supports(path) }
    /// A `.change` document's patches; more than one when the file has staged and unstaged changes.
    var diffPatches: [WorkspaceDiffScope: String] = [:]
    var diffScope: WorkspaceDiffScope = .all
    /// Opened with a single click in the explorer: the next such file replaces it, until it is
    /// kept open by a double click or an edit.
    var isPreview = false
    /// Set to give the editor the keyboard once it is shown, as Go to File does.
    var focusRequest: UUID?
    /// A new file not yet on disk, shown as "Untitled-N" until it is saved somewhere; its
    /// `path` is empty and `location` is where saving it starts.
    var untitledNumber: Int?
    /// Whether the file on disk still matches `version`; see `WorkspaceDocumentStore.checkDisk`.
    var diskState = WorkspaceDiskState.current {
        // Kept edits hold only over the version they were kept over: a reload, a save or another change drops them.
        didSet {
            if let kept, !EditorKeepMine.holds(kept, diskVersion: diskState.changedVersion) { self.kept = nil }
        }
    }
    /// When the version on disk was detected, for a tab whose file changed under its edits (#451).
    var diskChangedAt: Date?
    /// The edits Keep Mine kept over a newer version on disk, until that stops being the disk's (#451).
    var kept: EditorKeptEdits?
    /// What changed on disk since the person last looked (#444); nil when nothing is unseen.
    var unseen: UnseenChange?
    /// Set when saving would overwrite a newer file on disk, to ask first.
    var asksToOverwrite = false
    /// The version on disk that the question asked about: Overwrite replaces only that one, so a
    /// change that arrives while the question is shown is never overwritten unseen.
    var overwriteVersion: String?
    /// Changes when the store replaces `text` with what is on disk, for a shown editor, which
    /// only reads its text binding when it is created, to take the new text.
    var diskReload: UUID?
    /// How the file was indented when it was loaded, and whether the person chose an indentation for it since (#454). Neither
    /// is saved: a session restores the text, and the next load detects again.
    var detectedIndent: EditorIndentStyle?
    /// What the person chose for this document in the indentation menu: it wins over the detection and the setting.
    var chosenIndent: EditorIndentStyle?
    var indentDetected = false
    /// When Find was refused in a diff tab and told the person where to search (#454); the notice goes away after five seconds.
    var findNoticeAt: Date?

    var isUntitled: Bool { untitledNumber != nil }
    var isDeletedOnDisk: Bool { diskState == .deleted }
    /// Whether Save has something to write: edits, or a file deleted on disk to recreate.
    var canSave: Bool { isEditable && (isDirty || isUntitled || isDeletedOnDisk) }
    /// The header offers Save only while there is something to write, or it is being written.
    var showsSave: Bool { canSave || isSaving }
    /// What a text file's status bar says of its contents against the file on disk.
    var saveStatus: String {
        if isSaving { return "Saving…" }
        if isDirty || isUntitled { return "Unsaved" }
        return isDeletedOnDisk ? "Deleted on disk" : "Saved"
    }
    var isPDF: Bool { kind == .file && !isUntitled && WorkspacePDF.supports(path) }
    var isImage: Bool { kind == .file && !isUntitled && WorkspaceImage.supports(path) }
    var isReadOnly: Bool { isPDF || isImage || isBinary }
    var isEditable: Bool { kind == .file && !isReadOnly }
    var icon: String {
        if isImage { return "photo" }
        if isPDF { return "doc.richtext" }
        return kind == .file && !isUntitled ? WorkspaceExplorer.fileIcon(path) : kind.icon
    }
    var id: String {
        if isUntitled { return "\(space ?? "")|\(location.identity)|untitled|\(backupID.uuidString)" }
        let base = "\(space ?? "")|\(location.identity)|\(kind.rawValue)|\(commit ?? "")|\(path)"
        return reviewRoot.map { base + "|review:" + $0 } ?? base
    }
    var isDirty: Bool { isEditable && text != savedText }
    /// The patch a diff document shows.
    var patch: String { diffPatches[diffScope] ?? text }
    var diffSource: DiffSource {
        DiffSource(location: location, path: path, originalPath: originalPath, commit: commit,
                   scope: kind == .change ? diffScope : .all)
    }
    /// The path shown for the document: an untitled one has none yet.
    var displayPath: String { isUntitled ? title : path }
    var title: String {
        if let untitledNumber { return "Untitled-\(untitledNumber)" }
        if kind == .review { return "Review: " + ((location.root as NSString).lastPathComponent) }
        let name = (path as NSString).lastPathComponent
        return commit.map { "\(name) @ \($0.prefix(7))" } ?? name
    }

    /// Distinguish paths first, then the file/diff or destination for an identical path.
    func tabTitle(among documents: [WorkspaceDocument]) -> String {
        let peers = documents.filter { $0.id != id && $0.title == title }
        guard !peers.isEmpty, !isUntitled else { return title }
        var details: [String] = []
        let otherPaths = peers.filter { $0.path != path }
        if !otherPaths.isEmpty {
            let components = path.split(separator: "/").map(String.init)
            for count in 2...max(2, components.count) {
                let suffix = components.suffix(count).joined(separator: "/")
                if otherPaths.allSatisfy({ $0.path.split(separator: "/").suffix(count).joined(separator: "/") != suffix }) {
                    let folder = components.dropLast().suffix(count - 1).joined(separator: "/")
                    details.append(folder.isEmpty ? "." : folder)
                    break
                }
            }
        }
        let samePath = peers.filter { $0.path == path }
        if samePath.contains(where: { $0.kind != kind }) { details.append(kind.rawValue) }
        if samePath.contains(where: { $0.location != location }) {
            details.append("\(location.machineLabel) · \(location.session) · \(location.workspaceLabel) · \(location.root)")
        }
        if samePath.contains(where: { $0.reviewRoot != reviewRoot }) {
            // A tab with no root belongs to the Review of its own location's root, which is the top level for a Review's file.
            details.append("Review of \(((reviewRoot ?? location.root) as NSString).lastPathComponent)")
        }
        return details.isEmpty ? title : "\(title) — \(details.joined(separator: " · "))"
    }

}

struct WorkspaceDocumentView: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    @Binding var document: WorkspaceDocument
    var actions = EditorHostActions()
    /// Where the document's Markdown or notebook preview is scrolled, kept by the document store.
    var previewScroll: PreviewScrollMemory?
    /// Receives the command palette's editor commands while this document is shown.
    var commandTarget: EditorCommandTarget?
    /// Receives Go to File's symbol search (⇧⌘O) while this document is focused.
    var symbolTarget: EditorSymbolTarget?
    /// Receives Review's Add Note… (⌥⌘N, the menu, the palette) while this document is focused, so it notes the
    /// editor's selection (#448).
    var reviewTarget: ReviewCommandTarget?
    /// Whether this document's panel has focus. With split panels several documents show at
    /// once; only the focused one takes the editor commands and ⌘S, ⌘F and ⌘G.
    var isFocused = true
    @State private var commandToken = UUID()
    private var cursorPositions: [CursorPosition] {
        get { document.cursorPositions }
        nonmutating set { document.cursorPositions = newValue }
    }
    @StateObject private var structure = EditorStructureModel()
    @State var showsOutline = false
    @State private var sessionCoordinator = EditorSessionCoordinator()
    @State private var revealCoordinator = EditorRevealCoordinator()
    @State private var lineChangeCoordinator = EditorLineChangeCoordinator()
    /// What ⌥⌘V is waiting for (#481 N11).
    @State private var nextFile = EditorNextFileWait()
    /// Counts the deadlines of a first-change wish that have passed.
    @State private var firstChangeDeadlineTick = 0
    /// The find notice that ran out of time or was ended with Esc (#492): the task that waits only says which, and the
    /// `onChange` clears it with the binding as it is then.
    @State private var endedFindNotice: Date?
    /// The window the find notice is in, for the key monitor that must hear only that one (#492).
    @State private var noticeWindow = EditorWindowBox()
    @State private var blameCoordinator = EditorGitBlameCoordinator()
    @State private var multiCursorCoordinator = EditorMultiCursorCoordinator()
    @State private var noteMenuCoordinator = EditorNotesMenuCoordinator()
    @State private var noteMarksCoordinator = EditorNoteMarksCoordinator()
    /// Tints the lines a reload changed (#444), and paces what VoiceOver is told of it.
    @State private var unseenTint = EditorUnseenTintCoordinator()
    /// The rings of the hunks not seen yet in the gutter, and when a caret may start to count as seeing them (#481 N10).
    @State private var unseenRingsCoordinator = EditorUnseenRingsCoordinator()
    @State private var unseenGate = EditorUnseenSeenGate()
    @State private var changeAnnouncer = EditorChangeAnnouncer()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Whether the editor's text view has the keyboard: what makes a key (⌥⌘N) the editor's (#448; #445 reuses it).
    @State private var keyboard = EditorKeyboardFocus()
    /// The peek at a change and the click on the gutter's strip that opens it (#446).
    @State private var peekCoordinator = EditorHunkPeekCoordinator()
    /// A revert made the buffer dirty and it has not been saved or brought back since: the status says how to save (#446).
    @State private var revertedUnsaved = false
    /// The notes popover of the status bar is open (#481 N12); Send Notes to Agent… opens it.
    @State private var showsNotesPopover = false
    /// The changes of a file shown as its preview, where no source editor reads them (#452).
    @State private var previewHunks: [EditorHunk] = []
    @State private var previewChanges: [GutterView.LineChange] = []
    @State private var previewTracking = EditorGitTracking.unknown
    /// Bumped when the file's changes are published, so the "…" menu and the status bar read the entries of Review again.
    @State private var changesVersion = 0
    @StateObject private var notes = EditorNoteModel()
    /// The viewed state of the file, with the marks Review shares (#450).
    @StateObject private var viewed = EditorViewedModel()
    /// Bumped when the repository may have changed, to reload the editor’s Git information.
    @State private var gitBasesVersion = 0
    @State private var gitDirectoryWatcher: GitDirectoryWatcher?
    /// Not private so snapshot tests can open the find bar with a query.
    @StateObject var find = DocumentFindModel()
    @State private var previewFocus: MarkdownFindFocus?
    @FocusState private var previewHasKeyboardFocus: Bool
    @State private var notebookFocusRequest = 0
    @State private var previewActions = MarkdownPreviewActions()
    @State private var notebookSearchText: [String] = []
    /// Set by Replace so the next match is selected once the edited text comes back.
    @State private var revealsAfterEdit = false
    @AppStorage(DiffDisplayMode.storageKey) private var diffMode = DiffDisplayMode.unified
    @State private var diffEffectiveMode: DiffDisplayMode?
    @AppStorage(NotebookDiffMode.storageKey) private var notebookDiffMode = NotebookDiffMode.cells
    @Environment(\.undoManager) private var undoManager
    @State private var notebookEditError: String?
    @AppStorage(MarkdownPreviewStyle.storageKey) private var previewStyle = MarkdownPreviewStyle.theme
    @AppStorage(EditorLineWrapping.storageKey) private var wrapsLines = false
    @AppStorage(EditorGitBlame.storageKey) private var showsInlineGitBlame = true
    @AppStorage("EditorIndentUsesTabs") private var indentUsesTabs = false
    @AppStorage("EditorIndentWidth") private var storedIndentWidth = 4
    @State private var showsGoToLine = false
    @State private var goToLineInput = ""
    @FocusState private var goToLineHasFocus: Bool
    @State private var confirmsDiscard = false
    /// The status bar's own question of the same kind (Keep Mine's Reload…), kept here so a re-laid-out bar keeps it.
    @State private var asksToDiscardKeptEdits = false
    private var indentWidth: Int { min(max(storedIndentWidth, 1), 8) }
    /// This document's indentation: what the person chose for it, else what was detected in the file, else the setting (#454).
    private var documentStyle: EditorIndentStyle? { document.chosenIndent ?? document.detectedIndent }
    private var effectiveUsesTabs: Bool { documentStyle?.usesTabs ?? indentUsesTabs }
    private var effectiveIndentWidth: Int { documentStyle?.width.map { min(max($0, 1), 8) } ?? indentWidth }

    /// A choice in the indentation menu belongs to this document and changes no setting.
    private var indentUsesTabsBinding: Binding<Bool> {
        Binding(get: { effectiveUsesTabs }, set: { chooseIndent(usesTabs: $0, width: effectiveIndentWidth) })
    }

    private var indentWidthBinding: Binding<Int> {
        Binding(get: { effectiveIndentWidth }, set: { chooseIndent(usesTabs: effectiveUsesTabs, width: $0) })
    }

    private func chooseIndent(usesTabs: Bool, width: Int) {
        document.chosenIndent = EditorIndentStyle(usesTabs: usesTabs, width: width)
    }

    /// "Use as Default for Other Files": the setting that the documents with neither a detection nor a choice follow.
    private func makeIndentDefault() {
        indentUsesTabs = effectiveUsesTabs
        storedIndentWidth = effectiveIndentWidth
    }

    /// Reads the file's indentation when it is first shown loaded, and again when it is reloaded from disk, never while the
    /// person types or after they chose one.
    private func detectIndentation(reloaded: Bool = false) {
        guard document.kind == .file, !document.isLoading, document.version != nil, document.chosenIndent == nil,
              reloaded || !document.indentDetected else { return }
        document.detectedIndent = EditorIndentDetection.detect(document.text)
        document.indentDetected = true
    }

    /// The comment syntax of the language shown; nil when it has none.
    private var commentMarks: EditorLineComment.Marks? {
        let language = syntax.language
        if !language.lineCommentString.isEmpty { return .line(language.lineCommentString) }
        if !language.rangeCommentStrings.0.isEmpty, !language.rangeCommentStrings.1.isEmpty {
            return .range(language.rangeCommentStrings.0, language.rangeCommentStrings.1)
        }
        return nil
    }

    private func updateCommentMarks() {
        multiCursorCoordinator.lineCommentMarks = commentMarks
        commandTarget?.invalidate()
    }
    /// Editable and with text to work on.
    private var showsTextControls: Bool { document.isEditable && !document.failedToOpen }
    private var showsSource: Bool {
        showsTextControls && !document.isLoading &&
        (!document.supportsPreview || document.markdownMode != .preview)
    }

    @AppStorage(SyntaxAssociation.storageKey) private var syntaxAssociationsJSON = "[]"
    @State private var diffDetectedSyntax: EditorSyntax?
    /// The diff whose notebook could not be read as cells, so it shows the JSON patch.
    @State private var notebookCellsUnavailable: DiffSource?
    @State private var diffDetectedSource: DiffSource?
    @State private var diffDetectedAssociations: [SyntaxAssociation] = []

    private var syntaxAssociations: [SyntaxAssociation] { SyntaxAssociation.decode(syntaxAssociationsJSON) }
    private var detectedSyntax: EditorSyntax {
        if document.kind != .file, diffDetectedSource == document.diffSource,
           diffDetectedAssociations == syntaxAssociations, let diffDetectedSyntax { return diffDetectedSyntax }
        return EditorSyntax.resolve(path: document.path, text: document.text, associations: syntaxAssociations)
    }
    private var syntax: EditorSyntax {
        EditorSyntax.named(document.syntaxOverride) ?? detectedSyntax
    }

    private var editorTheme: EditorTheme { theme.sourceEditorTheme }

    /// A Markdown preview searches its rendered text; the source and split views search the source.
    private var findTarget: DocumentFindModel.Target {
        document.supportsPreview && document.markdownMode == .preview ? .preview : .source
    }

    /// The editor's column, with no hooks: they are grouped below, so that no one modifier chain grows long enough
    /// that the compiler cannot type-check it (#449: #442, #445, #448 and #449 together did not).
    private var documentColumn: some View {
        VStack(spacing: 0) {
            documentToolbar
            Divider()
            if document.kind == .file && !document.isLoading, let notice = diskNotice {
                diskBanner(notice)
                Divider()
            }
            // The warnings that were status bar items (#479): a strip carries its full text and actions at any width.
            if document.kind == .file && !document.isLoading {
                if EditorKeepMine.shows(kept: document.kept, isDirty: document.isDirty), let kept = document.kept {
                    EditorKeptEditsStrip(title: document.title, changedAt: kept.changedAt, compare: actions.onCompareDisk,
                                         reload: actions.onReload, confirmsDiscard: $asksToDiscardKeptEdits,
                                         help: { actions.onOpenHelp(.keepMine) })
                    Divider()
                }
                if let unseen = document.unseen {
                    EditorChangedOnDiskStrip(unseen: unseen, viewChanges: actions.onViewChanges, dismiss: actions.onDismissChange,
                                             help: { actions.onOpenHelp(.changedOnDisk) })
                    Divider()
                }
            }
            if let message = document.errorBannerMessage {
                errorBanner(message)
                Divider()
            }
            // The window's, drawn by the editor that has the focus: the tab the walk opens is focused, so what it says as it
            // leaves a tab shows there, and not over another pane or window.
            if let status = actions.walkStatus {
                EditorWalkStatusBar(status: status, isFocused: isFocused, size: typography.secondary, background: theme.barBackground)
            }
            if document.findNoticeAt != nil, document.kind != .file {
                findNotice
                Divider()
            }
            if showsTextControls && find.isVisible {
                DocumentFindBar(model: find, allowsReplace: findTarget == .source,
                                onReplace: replaceCurrentMatch, onReplaceAll: replaceAllMatches,
                                onSelectAll: selectAllMatches, onClose: closeFind)
                Divider()
            }

            if document.isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if document.isBinary && document.kind == .file && !document.isUntitled {
                binaryFileView
            } else if document.failedToOpen {
                loadFailureView
            } else if document.kind == .file {
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        if showsOutline && geometry.size.width >= 560 {
                            outlinePanel.frame(width: 210)
                            Divider()
                        }
                        fileContents
                    }
                    .overlay(alignment: .leading) {
                        if showsOutline && geometry.size.width < 560 {
                            outlinePanel
                                .frame(width: min(240, max(120, geometry.size.width - 24)))
                                .background(theme.contentBackground)
                                .shadow(color: .black.opacity(0.2), radius: 6, x: 3)
                        }
                    }
                }
            } else if showsNotebookCells && document.diffPlaceholder == nil {
                NotebookDiffView(text: document.patch, source: document.diffSource,
                                 onFallback: { notebookCellsUnavailable = $0 ? document.diffSource : nil }) { jsonDiff }
            } else {
                jsonDiff
            }
            Divider()
            statusBar

        }
        .background(theme.contentBackground)
        .background {
            if isFocused && document.kind == .file && !document.isImage && !document.isBinary { findShortcuts }
        }
    }

    var body: some View {
        // One group of hooks per feature, each a function of its own applied once here. A feature that adds modifiers
        // (the unseen change, the viewed mark, the kept edits) adds its own group, and does not extend one chain: a
        // long chain of `.onChange`/`.task`/`.sheet` is what the compiler cannot type-check in reasonable time.
        polishHooks(reviewEntryHooks(peekHooks(viewedHooks(notesHooks(findHooks(documentColumn))))))
        .onAppear { connectNoteMenu(); connectNoteMarks(); connectViewed(); if isFocused { registerTargets() } }
        .onDisappear { unregisterTargets() }
        .onChange(of: isFocused) { _, focused in
            if focused { registerTargets() } else { unregisterTargets() }
        }
    }

    /// Changes when Find's match count settles on something to say; empty while the bar is closed or has no query.
    private var findAnnouncementKey: String {
        let isSearching = find.isVisible && !find.options.query.isEmpty
        return isSearching ? find.matchStatus : ""
    }

    /// The editor's polish (#454): the comment syntax and the detected indentation follow the file and its language, the
    /// blame's text size follows the typography, a Find notice goes with the focus, and Find's match count is announced.
    private func polishHooks<Content: View>(_ content: Content) -> some View {
        content
        .onAppear { updateCommentMarks(); detectIndentation(); blameCoordinator.fontSize = typography.caption }
        .onChange(of: document.isLoading) { _, _ in detectIndentation() }
        // A question about edits that are no longer kept must not reopen by itself when they are kept again.
        .onChange(of: document.kept == nil) { _, gone in if gone { asksToDiscardKeptEdits = false } }
        .onChange(of: document.diskReload) { _, _ in detectIndentation(reloaded: true) }
        .onChange(of: syntax.id) { _, _ in updateCommentMarks() }
        .onChange(of: typography.caption) { _, size in blameCoordinator.fontSize = size; blameCoordinator.refresh() }
        .onChange(of: isFocused) { _, focused in if !focused { document.findNoticeAt = nil } }
        // The count is announced once it settles, not at every keystroke (#454).
        .task(id: findAnnouncementKey) {
            guard let text = EditorFindAnnouncement.text(forStatus: find.isVisible ? find.matchStatus : "") else { return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            EditorAnnouncement.post(text)
        }
    }

    /// What follows the document's text, the structure and the find bar.
    private func findHooks<Content: View>(_ content: Content) -> some View {
        content
        .onAppear { updateStructure() }
        .onChange(of: document.text) { _, _ in updateStructure() }
        .onChange(of: syntax.id) { _, _ in updateStructure() }
        .onChange(of: find.isVisible) { _, _ in updateFind(anchor: cursorPositions.first?.range.location) }
        .onChange(of: find.options) { _, _ in
            updateFind(anchor: cursorPositions.first?.range.location)
            if find.current != nil { find.reveal() }
        }
        .onChange(of: document.markdownMode) { _, _ in updateFind(anchor: 0) }
        .onChange(of: document.text) { _, _ in
            updateFind(anchor: nil)
            if revealsAfterEdit {
                revealsAfterEdit = false
                find.reveal()
            }
        }
        .onChange(of: find.current) { _, _ in syncEditorMatches() }
        .onChange(of: cursorPositions.first?.range) { _, range in
            if let range { find.follow(selection: range) }
        }
        .onAppear {
            let coordinator = multiCursorCoordinator
            find.selection = { coordinator.newestSelection }
        }
        .onChange(of: find.revealRequest) { _, _ in revealFindMatch() }
    }

    /// The entries to Review and the Markdown preview's hint (#452): the repository's changes are read again here and not in
    /// `gitHooks`, because the preview has no source editor and counts its changes too.
    private func reviewEntryHooks<Content: View>(_ content: Content) -> some View {
        content
        .onReceive(NotificationCenter.default.publisher(for: WorkspaceFiles.repositoryDidChange)
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
            .receive(on: DispatchQueue.main)) { notification in
                if notification.name != WorkspaceFiles.repositoryDidChange || notification.object == nil
                    || notification.object as? String == document.location.identity {
                    gitBasesVersion += 1
                }
            }
        // Watches the repository's index and HEAD for the source editor and the Markdown preview alike: a file opened
        // directly in Preview has no source editor to own the watcher, and its hint must hear a commit made in a terminal.
        .task(id: document.location.identity) { await watchGitDirectory() }
        .task(id: "\(gitLoadID)|\(document.textRevision)|\(countsPreviewChanges)") { await loadPreviewHunks() }
        .onChange(of: document.markdownMode) { _, _ in commandTarget?.invalidate() }
    }

    /// The change peek's: the revert's hint goes with the unsaved state it explained (saved, reloaded or undone back) (#446).
    private func peekHooks<Content: View>(_ content: Content) -> some View {
        content
        .onChange(of: document.isDirty) { _, dirty in if !dirty { revertedUnsaved = false } }
    }

    /// Where the file is, the margin's marks, the composer and the problem alert of the notes (#448, #449).
    private func notesHooks<Content: View>(_ content: Content) -> some View {
        content
        // Where the file is, for the availability of Add Note… and the count of waiting notes.
        .task(id: "\(document.location.identity)|\(document.path)|\(document.kind == .file && !document.isUntitled)") {
            notes.reset()
            guard document.kind == .file, !document.isUntitled else { return }
            await notes.resolve(path: document.path, using: actions)
        }
        .onChange(of: noteSource) { _, _ in if isFocused { reviewTarget?.invalidate(); commandTarget?.invalidate() } }
        // The margin's marks: what they are computed from, and what they are.
        .onChange(of: notes.resolved) { _, _ in updateNoteMarks() }
        .onChange(of: noteContext) { _, _ in updateNoteMarks() }
        .onChange(of: document.savedText) { _, _ in updateNoteMarks() }
        .onChange(of: document.isDirty) { _, _ in updateNoteMarks() }
        .onChange(of: notes.marks) { _, marks in noteMarksCoordinator.marks = marks }
        .sheet(item: $notes.draft) { draft in
            ReviewNoteComposer(draft: draft, place: notes.place(of: draft), error: notes.composerError,
                               addTitle: notes.mode.confirmTitle, onAdd: { notes.confirm(text: $0) },
                               onCancel: { notes.cancel() })
        }
        .alert("Can't Add a Note", isPresented: noteProblemShown) {
            Button("OK", role: .cancel) {}
        } message: { Text(notes.problem ?? "") }
    }

    /// Which file the viewed mark is of, and what it is read from (#450).
    private func viewedHooks<Content: View>(_ content: Content) -> some View {
        content
        .onChange(of: notes.resolved) { _, _ in updateViewed() }
        // The viewed key is of the file on disk: a new version of it, or a change of what the buffer holds, asks again.
        .onChange(of: document.version) { _, _ in updateViewed() }
        .onChange(of: document.isDirty) { _, _ in updateViewed(); if isFocused { reviewTarget?.invalidate() } }
        // The command's availability is read as a snapshot: it follows the item (a key arriving, a mark, a dirty buffer).
        .onChange(of: viewed.item) { _, _ in if isFocused { reviewTarget?.invalidate() } }
        // A commit, a stage or an unstage moves the HEAD blob and what Review lists. `gitBasesVersion` is the document view's
        // counter that the watcher, `repositoryDidChange` and activation bump (in `reviewEntryHooks`, so also in the Markdown
        // preview, which has no source editor); when it moves, so does this.
        .onChange(of: gitBasesVersion) { _, _ in updateViewed() }
        // What ⌥⌘V's wait for the next file depends on (#481 N11): the caret, the file, the text and the tab. Any of them
        // moving drops the open that is waiting; a second press then starts a new walk.
        .onChange(of: cursorPositions.first?.range) { _, _ in nextFile.invalidate() }
        .onChange(of: document.path) { _, _ in nextFile.invalidate() }
        .onChange(of: document.textRevision) { _, _ in nextFile.invalidate() }
        .onChange(of: document.revealsFirstChangeUntil) { _, _ in goToFirstChangeIfAsked() }
        // The deadline ends the wait for the changes even if no change arrives: the tab does not keep it for a later one.
        // The binding goes by id; what is not safe after the sleep is a value copied before it. The task copies none: it only
        // bumps a counter, and the change of the counter runs the check with the document as it is then.
        .task(id: document.revealsFirstChangeUntil) {
            guard let until = document.revealsFirstChangeUntil else { return }
            do { try await Task.sleep(for: .seconds(max(until.timeIntervalSinceNow, 0) + 0.05)) } catch { return }
            firstChangeDeadlineTick &+= 1
        }
        .onChange(of: firstChangeDeadlineTick) { _, _ in goToFirstChangeIfAsked() }
        .onDisappear { nextFile.invalidate() }
    }

    private var noteProblemShown: Binding<Bool> {
        Binding(get: { notes.problem != nil }, set: { if !$0 { notes.dismissProblem() } })
    }

    /// This view with its tab as it is now, for what the window asks later of a registered closure
    /// (`EditorHostActions.liveDocument`).
    private var live: Self {
        guard let binding = actions.liveDocument?() else { return self }
        var view = self
        view._document = binding
        return view
    }

    private func registerTargets() {
        commandTarget?.register(commandToken, available: { live.editorCommandApplies($0) }) { live.run($0) }
        // The review commands the editor serves while it has the keyboard, in one registration: a target holds one
        // owner, one availability and one handler, so a feature adds a row to `reviewCommands`, not a second register.
        reviewTarget?.restoreFocus = nil
        if let reviewTarget {
            EditorReviewCommands.register(on: reviewTarget, owner: commandToken) { live.reviewCommands }
        }
        // Read when Go to File opens, so the symbols and lines are those of the text then.
        let (structure, document) = (structure, $document)
        symbolTarget?.register(commandToken, symbols: {
            let metadata = document.wrappedValue.metadata
            return QuickOpenSymbol.flatten(structure.symbols) { metadata.position(at: $0).line }
        }, navigate: { navigateToSymbol($0) })
    }

    private func unregisterTargets() {
        commandTarget?.unregister(commandToken)
        symbolTarget?.unregister(commandToken)
        reviewTarget?.unregister(commandToken)
    }

    /// The table behind the editor's one registration on the review target. Only while the editor's text view has
    /// the keyboard (`keyboard.hasKeyboard`), so a key never reaches two commands (the explorer has its own ⌥⌘N).
    private var reviewCommands: EditorReviewCommands {
        let walks = { EditorChangeWalk.appliesToKeys(hasKeyboard: keyboard.hasKeyboard, changes: lineChangeCoordinator.changes.count) }
        return EditorReviewCommands(rows: [
            .addNote: .init(isAvailable: { noteAvailability.appliesToKeys(hasKeyboard: keyboard.hasKeyboard) },
                            perform: { beginNote() }, title: { noteAvailability.commandTitle }),
            // Send Notes to Agent… (#481 N12): the same send as the tray's, from the notes item's popover.
            .sendNotes: .init(isAvailable: { canSendNotes }, perform: { showsNotesPopover = canSendNotes }),
            // Next and Previous Change (#445): the file has changes to walk.
            .nextChange: .init(isAvailable: walks, perform: { walkChanges(forward: true) }),
            .previousChange: .init(isAvailable: walks, perform: { walkChanges(forward: false) }),
            // Only the editor that has the keyboard serves it, which also settles split panes. As in Review it marks the file
            // (never unmarks) and goes on to the next one that is not viewed (#450, #481 N11).
            .markViewedAndNextFile: .init(
                isAvailable: { EditorViewedItem.commandApplies(viewed.item, hasKeyboard: keyboard.hasKeyboard) },
                perform: { markViewedAndGoToNext() })])
    }

    // MARK: Notes for the agent (#448)

    /// What Add Note… needs to know of this editor.
    private var noteSource: EditorNoteSource { noteSource(of: document) }

    /// The same of a document as it was handed over, which is not read through this view's binding: it is a
    /// copy taken before the await, and the tab may be gone or have changed by the time a save ends.
    private func noteSource(of document: WorkspaceDocument) -> EditorNoteSource {
        EditorNoteSource(isTextFile: document.kind == .file, showsSource: showsSource,
                         isUntitled: document.isUntitled, isDirty: document.isDirty,
                         isEmpty: (document.isDirty ? document.text : document.savedText).isEmpty,
                         placement: notes.placement)
    }

    private var noteAvailability: EditorNoteAvailability { EditorNoteAvailability.of(noteSource) }

    /// The count's button: Review on this file's worktree with its tray; nil until the worktree is known.
    private var openNotes: (() -> Void)? {
        guard let open = actions.onOpenNotes, let root = notes.resolved?.root else { return nil }
        return { open(root) }
    }

    /// Review's session of the file's worktree for the popover's send; nil until the worktree is known or where no review opens.
    private var noteSession: (() -> ReviewSession?)? {
        guard let provide = actions.reviewSession, let root = notes.resolved?.root else { return nil }
        return { provide(root) }
    }

    /// Send Notes to Agent…: the popover of the notes item, when the file's worktree has notes waiting.
    private var canSendNotes: Bool {
        keyboard.hasKeyboard && noteSession != nil && (notes.inbox(context: noteContext)?.notes.isEmpty == false)
    }

    private var noteContext: String? { noteContext(of: document) }

    private func noteContext(of document: WorkspaceDocument) -> String? {
        document.location.machine?.contextID(session: document.location.session)
    }

    /// ⌥⌘N, the menu, the palette and the context menu: a note on the selected lines of the file as it is on disk.
    /// `selection` is where the context menu was opened, read from the text view; the keys and the palette use the cursor.
    private func beginNote(selection chosen: NSRange? = nil) {
        guard noteAvailability.isAvailable, let selection = chosen ?? cursorPositions.first?.range else { return }
        guard noteAvailability.savesFirst else { return makeNote(selection: selection, of: document) }
        saveThenNote(selection: selection)
    }

    /// Save and Add Note… (#481 N13): saves with the editor's own save, says so, and makes the note on the same lines only
    /// if that wrote exactly this buffer; a save that asks first or fails opens no composer.
    private func saveThenNote(selection: NSRange) {
        let before = document.text
        // The closure gets the document as the save left it, looked up by its id: the binding goes by id too, but `before`
        // and the view's own values are copies from before the save, so nothing else of the tab is read after it.
        let started = actions.onSaveThen { saved in
            EditorAnnouncement.post("Saved")
            guard EditorNoteSave.proceeds(before: before, savedText: saved.savedText, isDirty: saved.isDirty) else {
                return notes.report(EditorNoteSave.textChanged)
            }
            makeNote(selection: selection, of: saved)
        }
        // A save that was refused, or stopped to ask about a newer file on disk, writes nothing and runs no closure.
        if !started { notes.report(EditorNoteSave.notSaved) }
    }

    private func makeNote(selection: NSRange, of document: WorkspaceDocument) {
        let request = EditorNoteModel.Request(path: document.path, savedText: document.savedText, selection: selection,
                                              version: document.version, source: noteSource(of: document),
                                              context: noteContext(of: document), label: document.location.workspaceLabel)
        let (model, host) = (notes, actions)
        Task { @MainActor in await model.begin(request, using: host) }
    }

    // MARK: Viewed (#450)

    /// ⌥⌘V (#481 N11): marks this file viewed, then opens the next file of the worktree that is not viewed, from the
    /// worktree's one Review session. With no Review tab of the worktree on screen the list is read once first, off the
    /// main thread. A second press during that wait is ignored, and the open is dropped if the person moved the caret, the
    /// file or the tab meanwhile (`EditorNextFileWait`); the mark stays. Nothing here reads `document` after the wait.
    private func markViewedAndGoToNext() {
        guard let resolved = notes.resolved, let session = actions.reviewSession?(resolved.root),
              let open = actions.onOpenNextFile else {
            // No review opens from here: the key still marks.
            viewed.mark()
            return
        }
        guard let epoch = nextFile.begin() else { return }
        viewed.mark()
        let (root, path) = (resolved.root, resolved.path)
        let shown = actions.reviewIsShown?(root) ?? false
        let (wait, status) = (nextFile, actions.walkStatus)
        // What the walk says goes to the status line and to VoiceOver, never to the notes' model: its problem is a modal
        // alert titled "Can't Add a Note".
        let walk = EditorNextFileWalk(read: { await session.readForEditor() }, state: { session.state },
                                      isViewed: { session.isViewed($0) }, readFailed: { session.error != nil },
                                      repositoryKnown: { session.repository != nil },
                                      announce: { EditorAnnouncement.post($0) },
                                      say: { if let status { status.show($0) } else { EditorAnnouncement.post($0) } },
                                      open: { open(root, $0) })
        Task { @MainActor in
            await walk.run(after: path, readFirst: !shown, stillCurrent: { wait.finish(epoch) })
        }
    }

    /// A tab opened by ⌥⌘V goes to its first change once the gutter has read the changes, within the tab's deadline.
    private func goToFirstChangeIfAsked() {
        let decision = EditorFirstChange.decide(until: document.revealsFirstChangeUntil, now: Date(),
                                                hasChanges: showsSource && !lineChangeCoordinator.changes.isEmpty)
        switch decision {
        case .none, .wait: return
        case .drop: document.revealsFirstChangeUntil = nil
        case .go:
            document.revealsFirstChangeUntil = nil
            let lineCount = document.metadata.lineStarts.count
            guard let stop = EditorChangeStop.stops(from: lineChangeCoordinator.changes, lineCount: lineCount).first,
                  let range = document.metadata.contentRange(ofLine: stop.landing(lineCount: lineCount) + 1,
                                                             in: document.text as NSString) else { return }
            document.reveal = WorkspaceDocumentReveal(line: stop.landing(lineCount: lineCount) + 1, range: nil,
                                                      absoluteRange: NSRange(location: range.location, length: 0))
            document.focusRequest = UUID()
        }
    }

    private func connectViewed() {
        // Viewed, here or in Review, is the person having seen what changed on disk.
        viewed.onBecameViewed = { [onDismiss = actions.onDismissChange] in onDismiss() }
        updateViewed()
    }

    private func updateViewed() {
        guard document.kind == .file, !document.isUntitled else { return viewed.forget() }
        viewed.update(location: document.location, resolved: notes.resolved, version: document.version, isDirty: document.isDirty,
                      repository: gitBasesVersion)
    }

    /// The margin's marks: the buffer's text comes from the change bars' diff, and a press shows the notes.
    private func connectNoteMarks() {
        lineChangeCoordinator.onText = { [notes] text in notes.setBuffer(text) }
        noteMarksCoordinator.onPress = { mark, view in showNoteMark(mark, from: view) }
        noteMarksCoordinator.marks = notes.marks
        updateNoteMarks()
    }

    private func updateNoteMarks() {
        notes.setInbox(notes.inbox(context: noteContext))
        notes.setDocument(path: notes.resolved?.path, saved: document.savedText, dirty: document.isDirty)
    }

    /// The notes on a marked line, with the way to the tray.
    private func showNoteMark(_ mark: EditorNoteMark, from view: NSView) {
        guard let inbox = notes.inbox(context: noteContext) else { return }
        let summary = EditorNoteMarks.summary(of: inbox.notes.filter { mark.noteIDs.contains($0.id) })
        let open = openNotes
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: EditorNoteMarkPopover(
            texts: summary.texts, more: summary.more, openInTray: { [weak popover] in
                popover?.close()
                open?()
            }))
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxX)
    }

    /// The editor's right-click item reads the command as it is when the menu opens.
    private func connectNoteMenu() {
        noteMenuCoordinator.availability = { noteAvailability }
        // The menu and the palette read what applies as a snapshot: tell them when the keyboard moves.
        keyboard.onChange = { _ in reviewTarget?.invalidate(); commandTarget?.invalidate() }
        // And when the file's changes appear or go (#445).
        // `onChange` has one owner, this one: another feature that reacts to the text uses its own hook (`onText`).
        lineChangeCoordinator.onChange = {
            reviewTarget?.invalidate(); commandTarget?.invalidate(); changesVersion += 1
            goToFirstChangeIfAsked()
        }
        noteMenuCoordinator.perform = { beginNote(selection: $0) }
        noteMenuCoordinator.entries = { reviewMenuEntries }
        peekCoordinator.changes = { lineChangeCoordinator.changes }
        peekCoordinator.onClick = { peek(change: $0, takesFocus: false) }
        peekCoordinator.onClose = { document.focusRequest = UUID() }
    }

    /// An editor command from the command palette.
    private func run(_ command: EditorCommand) {
        guard document.kind == .file, !document.isImage, !document.isBinary else { return }
        if document.isPDF {
            guard let pdf = document.pdf, !pdf.isLocked else { return }
            switch command {
            case .find: pdf.openFind()
            case .findNext: pdf.showsFind ? pdf.moveMatch(1) : pdf.openFind()
            case .findPrevious: pdf.showsFind ? pdf.moveMatch(-1) : pdf.openFind()
            default: break
            }
            return
        }
        switch command {
        case .save:
            if document.canSave && !document.isSaving { actions.onSave() }
        case .find: openFind(replace: false)
        case .findAndReplace: openFind(replace: true)
        case .findNext: find.isVisible ? find.move(1) : openFind(replace: false)
        case .findPrevious: find.isVisible ? find.move(-1) : openFind(replace: false)
        case .goToLine:
            if showsSource { openGoToLine() }
        case .selectNextOccurrence, .selectPreviousOccurrence, .selectAllOccurrences, .addCursorAbove,
             .addCursorBelow:
            multiCursorCoordinator.perform(command)
        case .undoSelection, .redoSelection:
            stepSelectionHistory(command)
        case .showChange:
            showChange()
        case .revertChange:
            revertChange()
        case .reviewFile:
            reviewFile()
        case .reviewChange:
            reviewChange()
        case .goBack:
            actions.onGoBack()
        case .goForward:
            actions.onGoForward()
        case .toggleOutline:
            if showsOutlineButton { showsOutline.toggle() }
        case .toggleBlame:
            showsInlineGitBlame.toggle()
        case .toggleLineComment, .indentLines, .outdentLines:
            multiCursorCoordinator.perform(command)
        }
    }

    /// ⌘F, ⌥⌘F, ⌘G and ⇧⌘G, handled here so they reach the document rather than the terminal.
    private var findShortcuts: some View {
        Group {
            Button("Find") { run(.find) }
                .keyboardShortcut("f", modifiers: .command)
            if !document.isPDF {
                Button("Find and Replace") { openFind(replace: true) }
                    .keyboardShortcut("f", modifiers: [.command, .option])
            }
            Button("Find Next") { run(.findNext) }
                .keyboardShortcut("g", modifiers: .command)
            Button("Find Previous") { run(.findPrevious) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
        }
        .opacity(0)
        .allowsHitTesting(false)
        // Keys only: the menu bar's Find items are what VoiceOver should find.
        .accessibilityHidden(true)
    }

    private func updateStructure() {
        structure.update(source: document.isEditable ? document.text : "",
                         languageID: document.isEditable ? syntax.id : "plaintext")
    }

    /// Validates that a local document's path resolves to a regular file inside its Space.
    nonisolated static func validatedLocalFilePath(for document: WorkspaceDocument) -> String? {
        guard document.location.isLocal, !document.isUntitled else { return nil }
        return try? WorkspaceFiles.localFileURL(document.path, root: document.location.root).path
    }

    nonisolated static func defaultApplicationName(for path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        let name = FileManager.default.displayName(atPath: appURL.path)
        return name.isEmpty ? appURL.deletingPathExtension().lastPathComponent : name
    }

    private func openInDefaultApp() {
        guard let validatedPath = Self.validatedLocalFilePath(for: document) else { return }
        actions.onOpenInDefaultApp(validatedPath)
    }

    private var binaryFileView: some View {
        let defaultApp = Self.validatedLocalFilePath(for: document).flatMap(actions.defaultAppName)
        return VStack(spacing: 12) {
            Image(systemName: document.icon)
                .font(.system(size: typography.metric(28), weight: .light))
                .foregroundStyle(.secondary)
            Text("This binary file cannot be displayed in wooloo.")
                .font(.system(size: typography.emphasis, weight: .medium))
                .foregroundStyle(.primary)
            if document.location.isLocal {
                if let defaultApp {
                    Text("Open \(document.title) in \(defaultApp) to view or edit it.")
                        .font(.system(size: typography.body))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    Text("No default application is registered for \(document.title).")
                        .font(.system(size: typography.body))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                HStack(spacing: 8) {
                    localFileButtons(defaultApp: defaultApp, prominent: true, identifier: "binary")
                }
                .padding(.top, 4)
            } else {
                Text("This file is on \(document.location.machineLabel) and cannot be opened in a local application.")
                    .font(.system(size: typography.body))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                // The way out of a file that only exists over SSH: its path, to use in a terminal there (#454).
                Button("Copy Path", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(document.location.absolutePath(document.path), forType: .string)
                }
                .buttonStyle(.bordered)
                .padding(.top, 4)
                .accessibilityIdentifier("binary-copy-path")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Open in the default application and Reveal in Finder, for a file on this Mac.
    @ViewBuilder
    private func localFileButtons(defaultApp: String?, prominent: Bool, identifier: String) -> some View {
        if let defaultApp {
            let open = Button("Open in \(defaultApp)", systemImage: "arrow.up.forward.app") { openInDefaultApp() }
                .accessibilityIdentifier("\(identifier)-open-default-app")
            if prominent { open.buttonStyle(.borderedProminent) } else { open.buttonStyle(.bordered) }
        }
        Button("Reveal in Finder", systemImage: "folder") {
            AppActions.reveal(document.location.absolutePath(document.path))
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("\(identifier)-reveal-in-finder")
    }

    private var loadFailureView: some View {
        let defaultApp = Self.validatedLocalFilePath(for: document).flatMap(actions.defaultAppName)
        // Another application is the way out of a file too large; anything else is worth retrying.
        let opensFiles = document.kind == .file && document.location.isLocal
        let opensElsewhere = opensFiles && document.oversizedFile != nil && defaultApp != nil
        let buttons = Group {
            if opensFiles {
                localFileButtons(defaultApp: defaultApp, prominent: opensElsewhere, identifier: "failed")
            }
            let retry = Button("Try Again", systemImage: "arrow.clockwise", action: actions.onReload)
                .accessibilityIdentifier("failed-try-again")
            if opensElsewhere { retry.buttonStyle(.bordered) } else { retry.buttonStyle(.borderedProminent) }
        }
        return VStack(spacing: 12) {
            Image(systemName: document.icon)
                .font(.system(size: typography.metric(28), weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(document.loadFailureHeadline)
                .font(.system(size: typography.emphasis, weight: .medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
            if let detail = document.loadFailureDetail {
                Text(detail)
                    .font(.system(size: typography.body))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }.fixedSize()
                VStack(spacing: 8) { buttons }
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var fileContents: some View {
        VStack(spacing: 0) {
            if document.isPDF, let pdf = document.pdf {
                PDFPreviewView(model: pdf, focusRequest: document.focusRequest,
                               onFocus: { document.focusRequest = nil })
            } else if document.isImage, let image = document.image {
                ImagePreviewView(model: image, focusRequest: document.focusRequest,
                                 onFocus: { document.focusRequest = nil })
            } else if document.supportsPreview {
                switch document.markdownMode {
                case .source: editor
                case .preview: documentPreview
                case .split: HSplitView { editor; documentPreview }
                }
            } else {
                editor
            }
        }
    }

    private var structureChain: [SourceSymbol] {
        guard !document.supportsPreview || document.markdownMode != .preview else { return [] }
        return EditorStructure.chain(at: cursorPositions.first?.range.location ?? 0,
                              in: structure.symbols, documentLength: document.metadata.utf16Length)
    }

    /// Both layouts belong to this document, including in a split panel.
    private var documentToolbar: some View {
        ViewThatFits(in: .horizontal) {
            toolbarRow(compact: false)
            toolbarRow(compact: true)
            HStack(spacing: 8) {
                structureBar.frame(minWidth: showsOutlineButton ? 24 : 0, maxWidth: .infinity)
                Menu {
                    if document.showsSave { saveButton }
                    toolbarControls(compact: true)
                    if !document.isLoading && (showsTextControls || document.isPDF) {
                        Button("Find in Document") { run(.find) }
                    }
                } label: {
                    Label("Tools", systemImage: "slider.horizontal.3")
                }
                .fixedSize()
                EditorDocumentMenu(context: chrome)
            }
        }
        .font(.system(size: typography.secondary))
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 33)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Document tools")
    }

    private func toolbarRow(compact: Bool) -> some View {
        HStack(spacing: 8) {
            // The ideal width is fixed, so a long path truncates instead of collapsing the controls.
            structureBar
                .frame(minWidth: showsOutlineButton ? (compact ? 24 : 80) : 0,
                       idealWidth: showsOutlineButton ? (compact ? 24 : 120) : 0, maxWidth: .infinity)
                .layoutPriority(-1)
            // Keeps its place while there is nothing to write, next to the flexible breadcrumbs,
            // so no other item moves, and the layout does not change, when it appears.
            if document.isEditable {
                saveButton
                    .opacity(document.showsSave ? 1 : 0)
                    .accessibilityHidden(!document.showsSave)
            }
            if compact {
                toolbarControls(compact: true)
                    .pickerStyle(.menu)
            } else {
                toolbarControls(compact: false)
                    .pickerStyle(.segmented)
            }
            if !document.isLoading && (showsTextControls || document.isPDF) {
                Button { run(.find) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Find in Document")
                    .help("Find in document (⌘F)")
            }
            EditorDocumentMenu(context: chrome)
        }
    }

    @ViewBuilder
    private func toolbarControls(compact: Bool) -> some View {
        if showsTextControls && document.supportsPreview {
            Picker("View", selection: $document.markdownMode) {
                ForEach(MarkdownDisplayMode.allCases) { mode in
                    Label(mode.rawValue, systemImage: mode.icon).tag(mode)
                }
            }
            .labelsHidden()
            .frame(width: compact ? nil : 210)
            .help("Show the source, the rendered preview, or both")
            if document.markdownMode != .source {
                Toggle(isOn: Binding(get: { previewStyle == .document },
                                     set: { previewStyle = $0 ? .document : .theme })) {
                    Image(systemName: previewStyle == .document ? "doc.richtext.fill" : "doc.richtext")
                        .foregroundStyle(previewStyle == .document ? theme.accent : .secondary)
                }
                .toggleStyle(.button)
                .help("Show the preview as a white document page instead of in the theme's colors")
                .accessibilityLabel("Document Page Style")
                .accessibilityValue(previewStyle == .document ? "On" : "Off")
            }
        }
        if document.diffPatches.count > 1 {
            Picker("Changes", selection: $document.diffScope) {
                ForEach(WorkspaceDiffScope.allCases) { scope in
                    Text(scope.rawValue).tag(scope)
                }
            }
            .labelsHidden()
            .frame(width: compact ? nil : 210)
            .help("Show all changes since the last commit, only staged changes, or only unstaged changes")
        }
        if document.kind != .file && NotebookDocument.supports(document.path) {
            Picker("Notebook changes", selection: $notebookDiffMode) {
                ForEach(NotebookDiffMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .labelsHidden()
            .frame(width: compact ? nil : 120)
            .help("Show the notebook's changes cell by cell, or as changes to its JSON")
        }
        if document.kind != .file && (!showsNotebookCells || notebookCellsUnavailable == document.diffSource) {
            Picker("View", selection: $diffMode) {
                ForEach(DiffDisplayMode.allCases) { mode in
                    Label(mode.rawValue, systemImage: mode.icon).tag(mode)
                }
            }
            .labelsHidden()
            .frame(width: compact ? nil : 160)
            .help("Show changes in one column or old and new side by side")
            DiffNarrowHint(preferred: diffMode, effective: diffEffectiveMode)
        }
        if document.isReadOnly {
            Button("Reload", action: actions.onReload)
                .disabled(document.isLoading)
                .help("Reload the preview from its local or SSH Space")
        }
    }

    private var saveButton: some View {
        Button(document.isUntitled ? "Save As…" : "Save") { actions.onSave() }
            .keyboardShortcut(isFocused ? KeyboardShortcut("s", modifiers: .command) : nil)
            .disabled(document.isLoading || document.isSaving || !document.canSave)
    }

    private var showsOutlineButton: Bool { document.isEditable && !document.isLoading }

    private var structureBar: some View {
        HStack(spacing: 6) {
            if showsOutlineButton {
                Button {
                    showsOutline.toggle()
                } label: {
                    Image(systemName: "list.bullet.indent")
                        .foregroundStyle(showsOutline ? theme.accent : .secondary)
                }
                .accessibilityLabel(showsOutline ? "Hide Outline" : "Show Outline")
                .help("Show or hide the file outline")
            }
            breadcrumbs
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .font(.system(size: typography.secondary))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Breadcrumbs")
    }

    /// Folder, file and symbols. As room runs out the folder truncates, then goes, and then the
    /// symbols scroll, showing the innermost; the file name is the last to give way.
    private var breadcrumbs: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                if let folder = document.breadcrumbFolder {
                    folderName(folder).fixedSize()
                    breadcrumbSeparator
                }
                fileName.fixedSize()
                symbolCrumbs.fixedSize()
            }
            HStack(spacing: 6) {
                if let folder = document.breadcrumbFolder {
                    folderName(folder).frame(minWidth: typography.metric(32), idealWidth: typography.metric(32),
                                             alignment: .leading)
                    breadcrumbSeparator
                }
                fileName.fixedSize()
                symbolCrumbs.fixedSize()
            }
            HStack(spacing: 6) {
                fileName.layoutPriority(1)
                ScrollView(.horizontal, showsIndicators: false) { symbolCrumbs }
                    .defaultScrollAnchor(.trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func folderName(_ folder: String) -> some View {
        Text(folder).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(folder)
    }

    private var fileName: some View {
        Text(document.title).lineLimit(1).truncationMode(.middle).help(document.displayPath)
    }

    private var breadcrumbSeparator: some View {
        Image(systemName: "chevron.right").font(.system(size: typography.tiny))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    private var symbolCrumbs: some View {
        HStack(spacing: 6) {
            ForEach(structureChain) { symbol in
                breadcrumbSeparator
                Menu {
                    Button("Go to \(symbol.name)") { navigateToSymbol(symbol) }
                    if !symbol.children.isEmpty {
                        Divider()
                        ForEach(symbol.children) { child in
                            Button(child.name) { navigateToSymbol(child) }
                        }
                    }
                } label: {
                    Text(symbol.name).lineLimit(1).fixedSize()
                }
                .help("Navigate within \(symbol.name)")
                .accessibilityIdentifier("editor.breadcrumb.\(symbol.name)")
            }
        }
    }

    private var outlinePanel: some View {
        let selectedID = structureChain.last?.id
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Outline").fontWeight(.medium)
                Spacer()
                if structure.isIndexing { ProgressView().controlSize(.mini) }
                Button { showsOutline = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close Outline")
            }
            .padding(10)
            Divider()
            if !EditorStructure.supported.contains(syntax.id) {
                Text("Outline is not available for \(syntax.name).")
                    .foregroundStyle(.secondary).padding(12)
            } else if structure.symbols.isEmpty && !structure.isIndexing {
                Text("No symbols in this file.")
                    .foregroundStyle(.secondary).padding(12)
            } else {
                ScrollView {
                    ForEach(structure.symbols) { symbol in
                        EditorOutlineRow(symbol: symbol, activePath: Set(structureChain.map(\.id)),
                                         selectedID: selectedID, onNavigate: navigateToSymbol)
                    }
                    .padding(8)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: typography.secondary))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.contentBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("File Outline")
    }

    private func navigateToSymbol(_ symbol: SourceSymbol) {
        let range = symbol.selectionRange
        guard NSMaxRange(range) <= document.metadata.utf16Length else { return }
        actions.onJump()
        if document.markdownMode == .preview { document.markdownMode = .source }
        // Existing reveal handling updates the primary selection and focuses the source editor.
        document.reveal = WorkspaceDocumentReveal(line: document.metadata.position(at: range.location).line,
                                                  range: nil, absoluteRange: range)
        document.focusRequest = UUID()
    }

    /// What the status bar and the "…" menu (`EditorStatusBar`, `EditorDocumentMenu`) read and call.
    private var chrome: EditorChromeContext {
        EditorChromeContext(
            document: $document, cursorPositions: cursorPositions, showsSource: showsSource,
            showsTextControls: showsTextControls, documentStatus: documentStatus, detectedSyntax: detectedSyntax,
            highlightsSyntax: highlightsSyntax, structure: structure, lineChanges: lineChangeCoordinator,
            wrapsLines: $wrapsLines,
            indentUsesTabs: indentUsesTabsBinding, storedIndentWidth: indentWidthBinding,
            indentWidth: effectiveIndentWidth,
            showsInlineGitBlame: $showsInlineGitBlame, syntaxAssociationsJSON: $syntaxAssociationsJSON,
            openGoToLine: { openGoToLine() }, navigateToSymbol: { navigateToSymbol($0) },
            walkChanges: { walkChanges(forward: $0) },
            openInDefaultApp: { openInDefaultApp() }, defaultAppName: actions.defaultAppName,
            notes: notes.inbox(context: noteContext),
            openNotes: openNotes, notesHint: notes.notesHint, noteSession: noteSession,
            showsNotesPopover: $showsNotesPopover,
            viewed: viewed,
            review: reviewEntries, reviewFile: { reviewFile() }, reviewChange: { reviewChange() },
            markdownPreviewChanges: previewChangeCount, showMarkdownSplit: { document.markdownMode = .split },
            makeIndentDefault: { makeIndentDefault() })
    }

    private var statusBar: some View {
        EditorStatusBar(context: chrome)
        .popover(isPresented: $showsGoToLine) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Go to Line").font(.system(size: typography.heading, weight: .semibold))
                TextField("Line number", text: $goToLineInput)
                    .textFieldStyle(.roundedBorder)
                    .focused($goToLineHasFocus)
                    .onSubmit { goToLine() }
                // The field opens filled with the current line, so a placeholder would not show.
                Text(verbatim: "Lines 1–\(document.metadata.lineStarts.count)")
                    .font(.system(size: typography.caption))
                    .foregroundStyle(.secondary)
                Button("Go") { goToLine() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(Int(goToLineInput).map { $0 < 1 || $0 > document.metadata.lineStarts.count } ?? true)
            }
            .padding(14).frame(width: 220)
            // Opened with ⌘L the keyboard is in the editor, where typing would change the file.
            .onAppear { DispatchQueue.main.async { goToLineHasFocus = true } }
        }
    }

    private var documentStatus: String {
        if document.kind != .file { return document.kind == .commit ? "Commit diff" : document.kind == .review ? "Review" : "Git diff" }
        if document.failedToOpen { return "Not opened" }
        if document.isImage { return "\(document.image?.contents.format ?? "Image") · Read only" }
        if document.isPDF { return "PDF · Read only" }
        if document.isBinary { return "Binary · Read only" }
        if document.isLoading { return "Loading…" }
        // A failed save, a conflict with the disk and a deleted file keep their words over the revert's hint (#446).
        let hasConflict = (document.error != nil && !document.isErrorDismissed) || document.asksToOverwrite || document.diskState != .current
        return EditorHunkPeek.status(document.saveStatus, afterRevert: revertedUnsaved && document.isDirty, isPrioritised: hasConflict)
    }

    /// The Go to Line popover, with the cursor's line there to type over.
    private func openGoToLine() {
        goToLineInput = String(document.metadata.position(at: cursorPositions.first?.range.location ?? 0).line)
        showsGoToLine = true
    }

    /// Next and Previous Change, and the status bar's item (#445): the cursor goes to the first line of the next or previous
    /// uncommitted change of the gutter, wrapping around, and the move is announced.
    func walkChanges(forward: Bool) {
        guard showsSource else { return }
        let lineCount = document.metadata.lineStarts.count
        let stops = EditorChangeStop.stops(from: lineChangeCoordinator.changes, lineCount: lineCount)
        let line = document.metadata.position(at: cursorPositions.first?.range.location ?? 0).line - 1
        guard let index = (forward ? EditorChangeWalk.next : EditorChangeWalk.previous)(line, stops, lineCount) else { return }
        let stop = stops[index]
        // A deletion at the end of the text lands on the last line.
        let target = stop.landing(lineCount: lineCount) + 1
        guard let range = document.metadata.contentRange(ofLine: target, in: document.text as NSString) else { return }
        actions.onWalk(target)
        document.reveal = WorkspaceDocumentReveal(line: target, range: nil,
                                                  absoluteRange: NSRange(location: range.location, length: 0))
        document.focusRequest = UUID()
        EditorAnnouncement.post(EditorChangeWalk.announcement(index: index, of: stops.count, stop: stop, lineCount: lineCount))
    }

    // MARK: Review from the editor (#452)

    /// Opens Review at a line of this file in a scope: the worktree helper's root and path for this file, so it works for a
    /// file on an SSH machine and for a Space that is a subfolder of its repository. nil while the worktree is not known
    /// and where no review opens.
    private var reviewHere: ((Int, ReviewScope) -> Void)? {
        guard let open = actions.onReviewChange, let worktree = notes.resolved else { return nil }
        return { open(worktree, $0, $1) }
    }

    /// The changes of the file for Review: the source editor's, or the preview's count where there is no source editor.
    private var reviewHunks: [EditorHunk] { showsSource ? lineChangeCoordinator.hunks : previewHunks }

    /// What the two entries do now; nil where no review can open from this window (the entries are then absent).
    private var reviewEntries: EditorReviewEntries? {
        _ = changesVersion
        guard actions.onReviewChange != nil, document.kind == .file, !document.isUntitled else { return nil }
        // `placement` stays unknown until the worktree lookup has finished, so "Not in a Git repository" is only said once true.
        let resolution: EditorReviewEntry.Resolution = switch notes.placement {
        case .unknown: .pending
        case .worktree: .resolved
        case .outsideGit: .none
        }
        let states = EditorReviewEntry.availability(isFile: true, resolution: resolution,
                                                    tracking: showsSource ? lineChangeCoordinator.tracking : previewTracking,
                                                    changes: reviewHunks.count, isDirty: document.isDirty, showsSource: showsSource)
        return EditorReviewEntries(file: states.file, change: states.change)
    }

    /// How many changes the Markdown preview's hint says, counted as the changes item counts them (places, not hunks), so
    /// the number is the one that shows when the person switches to Split.
    private var previewChangeCount: Int {
        EditorChangeStop.stops(from: previewChanges, lineCount: document.metadata.lineStarts.count).count
    }

    /// The editor's context menu entries to Review, read when the menu opens.
    private var reviewMenuEntries: [EditorMenuEntry] {
        guard let review = reviewEntries else { return [] }
        return [EditorMenuEntry(title: "Review File", state: review.file, perform: { reviewFile() }),
                EditorMenuEntry(title: "Review Change at Cursor", state: review.change, perform: { reviewChange() })]
    }

    /// Whether a command that the editor decides applies now (the palette asks through the registered target).
    private func editorCommandApplies(_ command: EditorCommand) -> Bool {
        switch command {
        // The keys (⌥⌘P, ⌃⌘⌫, #481) are the editor's only while its text view has the keyboard, like Go Back above.
        case .showChange: return keyboard.hasKeyboard && !lineChangeCoordinator.changes.isEmpty
        case .revertChange: return keyboard.hasKeyboard && canRevertChange
        case .reviewFile: return reviewEntries?.file.isAvailable == true
        case .reviewChange: return reviewEntries?.change.isAvailable == true
        // Only while the text view has the keyboard: with a terminal focused ⌃− is its C-_, and a menu item that does not
        // apply does not take the key (#453).
        case .goBack: return keyboard.hasKeyboard && actions.canGoBack()
        case .goForward: return keyboard.hasKeyboard && actions.canGoForward()
        // The text commands apply while the text view has the keyboard; Comment also needs a language with comments.
        case .toggleLineComment: return keyboard.hasKeyboard && showsSource && commentMarks != nil
        case .indentLines, .outdentLines: return keyboard.hasKeyboard && showsSource
        default: return true
        }
    }

    private func reviewFile() {
        guard reviewEntries?.file.isAvailable == true, let open = reviewHere else { return }
        let target = EditorReviewEntry.file(hunks: reviewHunks)
        open(target.line, target.scope)
    }

    private func reviewChange() {
        guard reviewEntries?.change.isAvailable == true, let open = reviewHere else { return }
        let line = document.metadata.position(at: cursorPositions.first?.range.location ?? 0).line - 1
        guard let target = EditorReviewEntry.change(atCursor: line, hunks: reviewHunks) else { return }
        open(target.line, target.scope)
    }

    /// A file shown as a preview whose changes the status bar and Review File need.
    /// Review File needs the changes of any previewed file (a notebook too), so they are read for it; but nothing is read
    /// unless a review can open from here, since neither the hint nor the entry would be shown.
    private var countsPreviewChanges: Bool {
        guard document.kind == .file, !document.isUntitled, document.markdownMode == .preview, !document.isLoading,
              document.version != nil else { return false }
        return MarkdownDisplayMode.supports(document.path) || (document.supportsPreview && actions.onReviewChange != nil)
    }

    /// Reads the file's Git bases and diffs the text against them off the main thread, as the source editor does.
    private func loadPreviewHunks() async {
        guard countsPreviewChanges else {
            if !previewHunks.isEmpty { previewHunks = [] }
            if !previewChanges.isEmpty { previewChanges = [] }
            if previewTracking != .unknown { previewTracking = .unknown }
            return
        }
        let (path, location, text) = (document.path, document.location, document.text)
        guard let bases = await WorkspaceFiles.blocking(at: location, priority: .utility, {
            Optional(WorkspaceFiles.gitBases(path, at: location))
        }), !Task.isCancelled else { return }
        let found = await withCheckedContinuation { (continuation: CheckedContinuation<(changes: [GutterView.LineChange], hunks: [EditorHunk]), Never>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: EditorLineChanges.analyse(text: text, head: bases.head, index: bases.index))
            }
        }
        guard !Task.isCancelled else { return }
        (previewChanges, previewHunks) = (found.changes, found.hunks)
        previewTracking = bases.index == nil ? .untracked : .tracked
    }

    // MARK: The peek at a change (#446)

    /// The peek at the change the cursor is in, else the next one, else the first: the palette's Show Change.
    private func showChange() {
        guard showsSource, !lineChangeCoordinator.changes.isEmpty else { return }
        let line = document.metadata.position(at: cursorPositions.first?.range.location ?? 0).line - 1
        lineChangeCoordinator.currentHunks { hunks, text in
            let hunk = EditorHunkPeek.hunk(atCursor: line, in: hunks)
                ?? hunks.first { $0.newLine > line } ?? hunks.first
            guard let hunk else { return }
            openPeek(on: hunk, in: hunks, text: text, takesFocus: true)
        }
    }

    /// A click on a gutter bar or a ruler marker: the peek of the hunk for that change, in the buffer as it is now.
    private func peek(change: GutterView.LineChange, takesFocus: Bool) {
        guard showsSource else { return }
        lineChangeCoordinator.currentHunks { hunks, text in
            guard let hunk = EditorHunk.hunk(touching: change.line, count: change.kind == .deleted ? 0 : change.count, in: hunks)
            else { return }
            openPeek(on: hunk, in: hunks, text: text, takesFocus: takesFocus)
        }
    }

    /// Builds the peek's content for `hunk` of `text` and shows it. The generation is checked again at Revert, since an edit
    /// closes the peek but the check is what keeps a late callback from writing into a changed buffer.
    private func openPeek(on hunk: EditorHunk, in hunks: [EditorHunk], text: String, takesFocus: Bool) {
        guard let bases = lineChangeCoordinator.bases else { return }
        let base = (hunk.isStaged ? bases.head : bases.index) ?? ""
        let old = EditorHunkPeek.oldLines(of: hunk, base: base)
        let new = EditorLineChanges.lines(of: text).map(String.init)
        let newLines = hunk.newCount > 0 ? Array(new[min(hunk.newLine, new.count)..<min(hunk.newLine + hunk.newCount, new.count)]) : []
        let generation = lineChangeCoordinator.generation
        let availability = noteAvailability
        let canRevert = !hunk.isStaged && document.isEditable
        peekCoordinator.theme = theme
        peekCoordinator.typography = typography
        peekCoordinator.show(
            EditorHunkPeekContent(
                title: EditorHunkPeek.title(of: hunk), kind: EditorHunkPeek.kind(of: hunk), baseName: EditorHunkPeek.baseName(of: hunk),
                oldLines: old.map(EditorHunkPeek.visible),
                isWhitespaceOnly: EditorHunkPeek.isWhitespaceOnly(old: old, new: newLines),
                canRevert: canRevert, offersNote: !hunk.isStaged, noteTitle: availability.commandTitle,
                noteEnabled: availability.isAvailable, noteReason: availability.reason, canReview: reviewHere != nil,
                revert: { revert(hunk, base: base, text: text, generation: generation) },
                addNote: { addNote(for: hunk) },
                openInReview: { reviewHere?(hunk.newLine + 1, hunk.isStaged ? .staged : .unstaged) },
                close: {}),
            at: hunk, takesFocus: takesFocus)
    }

    /// The 0-based line the caret is on.
    private var caretLine: Int { document.metadata.position(at: cursorPositions.first?.range.location ?? 0).line - 1 }

    /// Whether the caret is in an unstaged change of an editable source: what Revert Change reverts, and nothing else.
    private var canRevertChange: Bool {
        showsSource && document.isEditable && EditorHunkPeek.revertible(atCursor: caretLine, in: lineChangeCoordinator.hunks) != nil
    }

    /// Revert Change (⌃⌘⌫, #481): the peek's Revert on the change the caret is in, with no peek. The hunks are the ones
    /// of the buffer as it is now, and the revert is refused, as the peek's is, if the text moved meanwhile.
    private func revertChange() {
        guard showsSource, document.isEditable, let bases = lineChangeCoordinator.bases else { return }
        let line = caretLine
        lineChangeCoordinator.currentHunks { hunks, text in
            guard let hunk = EditorHunkPeek.revertible(atCursor: line, in: hunks) else { return }
            revert(hunk, base: bases.index ?? "", text: text, generation: lineChangeCoordinator.generation)
        }
    }

    /// Puts the hunk's old lines back as a buffer edit: ⌘Z undoes it and nothing is written to disk.
    private func revert(_ hunk: EditorHunk, base: String, text: String, generation: Int) {
        peekCoordinator.close(restoringFocus: true)
        // The text view's own string, which is what the edit is applied to (the document's copy may lag it).
        guard lineChangeCoordinator.generation == generation, revealCoordinator.text == text,
              let edit = EditorHunkPeek.revertEdit(text: text, base: base, hunk: hunk) else {
            // Refused: the buffer is not the one the peek showed. Say so rather than do nothing.
            NSSound.beep()
            EditorAnnouncement.post("The text changed; open the change again")
            return
        }
        guard revealCoordinator.replace([(edit.range, edit.replacement)]) else { return }
        revertedUnsaved = true
    }

    private func addNote(for hunk: EditorHunk) {
        peekCoordinator.close()
        guard let range = document.metadata.contentRange(ofLine: min(hunk.newLine, max(document.metadata.lineStarts.count - 1, 0)) + 1,
                                                         in: document.text as NSString) else { return }
        let last = hunk.newCount > 1 ? document.metadata.contentRange(ofLine: hunk.newLine + hunk.newCount, in: document.text as NSString) : nil
        let end = last.map { $0.location + $0.length } ?? range.location + range.length
        beginNote(selection: NSRange(location: range.location, length: end - range.location))
    }

    private func goToLine() {
        guard let line = Int(goToLineInput),
              let target = document.metadata.contentRange(ofLine: line, in: document.text as NSString) else { return }
        actions.onJump()
        document.reveal = WorkspaceDocumentReveal(line: line, range: nil,
                                                 absoluteRange: NSRange(location: target.location, length: 0))
        document.focusRequest = UUID()
        showsGoToLine = false
    }

    private var editor: some View {
        HStack(spacing: 0) {
            sourceEditor
            EditorGitOverview(coordinator: lineChangeCoordinator, onReview: reviewHere,
                              onPeek: { change, takesFocus in peek(change: change, takesFocus: takesFocus) })
                .frame(width: 10)
        }
    }

    /// Highlighting is off while a line is longer than `EditorSyntaxLimit.maximumLineLength`.
    private var highlightsSyntax: Bool { !EditorSyntaxLimit.hasLongLine(document.text) }

    /// The editor itself, with the view's own hooks: the other features' hooks are groups of their own below.
    private var editorCore: some View {
        let plainText = !highlightsSyntax
        return CodeEditSourceEditor(
            $document.text,
            language: syntax.language,
            theme: editorTheme,
            font: typography.codeFont,
            tabWidth: effectiveIndentWidth,
            indentOption: effectiveUsesTabs ? .tab : .spaces(count: effectiveIndentWidth),
            lineHeight: 1.15,
            wrapLines: wrapsLines,
            cursorPositions: $document.cursorPositions,
            highlightProviders: plainText ? [] : syntax.isConfiguration ? [ConfigurationHighlightProvider()] : [TreeSitterClient()],
            highlightingID: plainText ? "plain" : syntax.isConfiguration ? "configuration" : nil,
            bracketPairHighlight: EditorBracketHighlight.value(selectionCount: cursorPositions.count, accent: NSColor(theme.accent)),
            coordinators: [revealCoordinator, lineChangeCoordinator, blameCoordinator, multiCursorCoordinator,
                           sessionCoordinator, structure, noteMenuCoordinator, noteMarksCoordinator, unseenTint, unseenRingsCoordinator, keyboard,
                           peekCoordinator]
        )
        .onAppear {
            sessionCoordinator.restore(document.reveal == nil ? document.scrollPosition : nil,
                                       anchor: document.scrollAnchor, onScroll: actions.onScroll)
        }
        .onAppear { applyReveal() }
        .onChange(of: document.reveal) { _, _ in applyReveal() }
        .onAppear { applyFocusRequest() }
        .onChange(of: document.focusRequest) { _, _ in applyFocusRequest() }
        .onChange(of: document.diskReload) { _, _ in revealCoordinator.showText(document.text) }
    }

    private var sourceEditor: some View {
        // One group of hooks per feature, as in `body`: a feature adds its own, and does not extend `editorCore`'s chain.
        gitHooks(unseenRingHooks(unseenHooks(editorCore)))
            .frame(minWidth: 200)
    }

    /// A reload's hunks are ready: tint them once (a tab that was not shown does it when it is), and tell VoiceOver (#444).
    private func unseenHooks<Content: View>(_ content: Content) -> some View {
        content
        .onAppear { showUnseenTint(announce: false) }
        .onChange(of: document.unseen?.tint) { _, tint in if tint != nil { showUnseenTint(announce: true) } }
        .onChange(of: isFocused) { _, focused in if focused { showUnseenTint(announce: false) } }
    }

    /// The gutter's rings for hunks not seen yet, and the caret that sees them (#481 N10).
    private func unseenRingHooks<Content: View>(_ content: Content) -> some View {
        let rings = currentUnseenRings
        let carets = cursorPositions.map(\.range)
        return content
        .onAppear {
            unseenGate.shown(with: carets, at: Date())
            applyUnseenRings(to: rings)
        }
        .onChange(of: rings) { _, next in applyUnseenRings(to: next) }
        .onChange(of: carets) { _, next in markUnseenSeen(by: next) }
        // The selection that comes with a text replacement or a new reload is the reload's, not the person's.
        .onChange(of: document.textRevision) { _, _ in unseenGate.textReplaced(at: Date()) }
        .onChange(of: document.unseen?.generation) { _, _ in unseenGate.textReplaced(at: Date()) }
    }

    /// The rings now: none while the buffer has unsaved edits or without a baseline.
    private var currentUnseenRings: [EditorUnseenRing] {
        guard showsSource, let unseen = document.unseen else { return [] }
        return EditorUnseenMarks.rings(for: unseen.marks, seen: unseen.seen, noteLines: Set(notes.marks.map(\.line)),
                                       lineCount: document.metadata.lineStarts.count, isDirty: document.isDirty)
    }

    private func applyUnseenRings(to rings: [EditorUnseenRing]) {
        unseenRingsCoordinator.rings = rings
    }

    /// A selection change that puts a caret in an unseen hunk ends that hunk's ring. It does not touch the baseline.
    private func markUnseenSeen(by ranges: [NSRange]) {
        guard !document.isDirty, let unseen = document.unseen, !unseen.marks.isEmpty,
              unseenGate.admits(ranges, at: Date(), marksGeneration: unseen.marksGeneration,
                                currentGeneration: unseen.generation) else { return }
        // A caret that is not resolved is no place: it would be line 1.
        let lines = ranges.filter { $0.location != NSNotFound }.map { document.metadata.position(at: $0.location).line - 1 }
        let hit = EditorUnseenMarks.hunks(at: lines, in: unseen.marks).subtracting(unseen.seen)
        guard !hit.isEmpty else { return }
        document.unseen?.seen.formUnion(hit)
    }

    /// Git's state for the editor: the bases of the changes, the blame and the watch of the repository.
    private func gitHooks<Content: View>(_ content: Content) -> some View {
        content
        .onAppear { updateLineChangeColors() }
        .onChange(of: theme.id) { _, _ in updateLineChangeColors() }
        .onChange(of: wrapsLines) { _, _ in blameCoordinator.refresh() }
        .onChange(of: typography.codeFont) { _, _ in blameCoordinator.refresh() }
        .task(id: gitLoadID) { await loadGitBases() }
        .task(id: "\(gitLoadID)|\(showsInlineGitBlame && isFocused)") { await loadGitBlame() }
    }

    private var preview: some View {
        previewActions.openFile = actions.onOpenFile
        previewActions.toggleTask = toggleTask
        previewActions.revealLine = revealSource
        let preview = previewActions
        return MarkdownPreviewView(text: document.text, path: document.path, location: document.location,
                                   onOpenFile: { preview.openFile($0) }, highlight: previewHighlight,
                                   focus: previewFocus, onToggleTask: { preview.toggleTask($0, $1) },
                                   onRevealLine: { preview.revealLine($0) },
                                   scroll: previewScroll)
            .equatable()
            .focusable()
            .focused($previewHasKeyboardFocus)
            .frame(minWidth: 200)
    }

    @ViewBuilder
    private var documentPreview: some View {
        if NotebookDocument.supports(document.path) {
            NotebookPreviewView(text: document.text, path: document.path, location: document.location,
                                onOpenFile: actions.onOpenFile, style: previewStyle,
                                scroll: previewScroll,
                                matches: find.isVisible && findTarget == .preview ? find.previewMatches : [],
                                currentMatch: find.current, revealRequest: find.revealRequest,
                                keyboardFocusRequest: notebookFocusRequest,
                                onSearchText: { text in
                                    guard text != notebookSearchText else { return }
                                    notebookSearchText = text
                                    updateFind(anchor: nil)
                                }, onFindCommand: { key, shift, option in
                                    if key == "escape" { closeFind() }
                                    else if key == "f" { openFind(replace: option) }
                                    else if key == "g" { find.isVisible ? find.move(shift ? -1 : 1) : openFind(replace: false) }
                                    else if key == "z" { undoNotebookEdit(redo: shift) }
                                }, onEdit: document.isEditable ? { applyNotebookEdit($0, base: $1, outcome: $2) } : nil)
                .frame(minWidth: 200)
                .alert("Cannot change the notebook", isPresented: Binding(get: { notebookEditError != nil },
                                                                          set: { if !$0 { notebookEditError = nil } })) {
                    Button("OK") { notebookEditError = nil }
                } message: {
                    Text(notebookEditError ?? "")
                }
        } else { preview }
    }

    /// A checkbox clicked in the preview. The change is unsaved, like an edit in the source; in
    /// Split it goes through the editor so ⌘Z undoes it.
    private func toggleTask(line: Int, checked: Bool) {
        guard document.kind == .file, !document.isLoading,
              let edit = MarkdownTasks.toggle(line: line, checked: checked, in: document.text) else { return }
        if document.markdownMode != .split || !revealCoordinator.replace([edit]) {
            document.text = (document.text as NSString).replacingCharacters(in: edit.range, with: edit.text)
        }
    }

    private var jsonDiff: some View {
        WorkspaceDiffView(text: document.patch, source: document.diffSource, mode: diffMode,
                          placeholder: document.diffPlaceholder,
                          onEffectiveMode: { diffEffectiveMode = $0 },
                          onOpenInReview: document.kind == .change && document.commit == nil ? actions.onOpenInReview : nil,
                          syntaxOverride: document.syntaxOverride, associations: syntaxAssociations,
                          onDetectedSyntax: {
                              diffDetectedSyntax = $0
                              diffDetectedSource = document.diffSource
                              diffDetectedAssociations = syntaxAssociations
                          })
    }

    private var showsNotebookCells: Bool {
        document.kind != .file && NotebookDocument.supports(document.path) && notebookDiffMode == .cells
    }

    /// A cell edit made in the notebook preview, against the text it was rendered from (an edit
    /// to a page about to be replaced is dropped). Like a checkbox in a Markdown preview, it is
    /// unsaved; in Split it goes through the editor, and in Preview through the window's undo.
    /// `outcome` was worked out off the main thread; returns whether the notebook changed.
    private func applyNotebookEdit(_ edit: NotebookEdit, base: String, outcome: NotebookEditing.Outcome) -> Bool {
        guard document.kind == .file, !document.isLoading, document.text == base else { return false }
        let replacement: NotebookEditing.Replacement, text: String
        do {
            guard let value = try outcome.get() else { return false }
            (replacement, text) = value
        } catch {
            notebookEditError = EditorNotebookMessage.text(for: error)
            return false
        }
        if document.markdownMode == .split, let shown = revealCoordinator.text {
            // The range is in `base`; an editor showing other text would take it elsewhere.
            return shown == base && revealCoordinator.replace([(replacement.range, replacement.text)])
        }
        document.text = text
        if let undoManager {
            // Only the changed part is kept, not the whole notebook for every step.
            NotebookUndo.register(undoManager, revision: document.textRevision,
                                  range: NSRange(location: replacement.range.location, length: (replacement.text as NSString).length),
                                  current: replacement.text, previous: (base as NSString).substring(with: replacement.range),
                                  name: edit.actionName, replace: actions.onReplaceText)
        }
        return true
    }

    /// ⌘Z or ⇧⌘Z pressed in a notebook preview, outside a cell being edited.
    private func undoNotebookEdit(redo: Bool) {
        if document.markdownMode == .split, revealCoordinator.undo(redo: redo) { return }
        guard let undoManager else { return }
        if redo { if undoManager.canRedo { undoManager.redo() } }
        else if undoManager.canUndo { undoManager.undo() }
    }

    /// A block double-clicked in the preview: shows the source beside it at the block's line.
    private func revealSource(line: Int) {
        guard document.kind == .file else { return }
        if document.markdownMode == .preview { document.markdownMode = .split }
        document.reveal = WorkspaceDocumentReveal(line: line, range: nil)
        document.focusRequest = UUID()
    }

    // MARK: Changes on disk

    /// Tints the unseen hunks of a reload that has not been shown yet, and consumes it. The hunks are lines of the
    /// saved text, so a buffer with edits is not tinted. VoiceOver is told only for the focused tab of the key
    /// window, at most once in 10 s.
    private func showUnseenTint(announce: Bool) {
        // Only the editor of the focused tab tints: another pane that shows the same tab draws nothing, and a tab
        // that is not focused waits (the tint is consumed when it is drawn, so it comes when the tab is).
        guard isFocused, let unseen = document.unseen, unseen.tint != nil else { return }
        document.unseen?.tint = nil
        if !document.isDirty {
            unseenTint.tint(unseen.hunks, color: NSColor(theme.accent), reduceMotion: reduceMotion)
        }
        // This editor's own window, not any key window: the focused tab of a window at the back stays silent.
        let hears = EditorChangeAnnouncer.hears(tabIsFocused: isFocused, appIsActive: NSApp.isActive,
                                                windowIsKey: unseenTint.isInKeyWindow)
        if announce, changeAnnouncer.shouldAnnounce(at: Date(), isFocused: hears), let app = NSApp {
            NSAccessibility.post(element: app, notification: .announcementRequested, userInfo: [
                .announcement: EditorDiskChangeNotice.announcement(changes: unseen.hunks.count),
                .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    /// What the banner under the header says about the file on disk, if anything.
    private var diskNotice: String? {
        switch document.diskState {
        case .current: return nil
        case .changed:
            // Without edits the tab reloads; it stays marked only when that reload failed.
            guard document.isDirty else { return nil }
            // Keep Mine hides it while the disk is still the version it was chosen over; the status bar says the rest.
            guard document.kept == nil else { return nil }
            return "This file changed on disk. Reload it and discard your edits, or keep them and overwrite the file when you save."
        case .deleted:
            return document.isEditable ? "This file was deleted on disk. Save to create it again."
                : "This file was deleted on disk."
        }
    }

    /// Find in a diff tab: where to search, for five seconds (#454).
    private var findNotice: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(canOpenInReview ? EditorFindNotice.reviewText : EditorFindNotice.commitText)
                .font(.system(size: typography.secondary))
            if canOpenInReview {
                Button("Open in Review") { document.findNoticeAt = nil; actions.onOpenInReview?(nil) }
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
            Button { document.findNoticeAt = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(theme.barBackground)
        // The binding goes by id, so it is safe to use after the sleep; what is not is a copy taken before it. Neither the sleep
        // nor the key monitor holds one: they say which notice ended, and the `onChange` below clears it with the document as
        // it is then.
        .background(EditorWindowProbe(box: noticeWindow))
        // A notice does not outlive its tab on screen: leaving the tab (the view goes, and its task is cancelled with it)
        // clears it, so coming back does not show it for another five seconds. Esc and the end of the time do it earlier.
        .onDisappear { if document.findNoticeAt != nil { document.findNoticeAt = nil } }
        .task(id: document.findNoticeAt) {
            guard let shown = document.findNoticeAt else { return }
            // Esc clears the notice wherever the keyboard is in the tab (the diff table has it, and no SwiftUI view of the
            // notice does), so it is caught for as long as the notice is shown; the key goes on to whoever wanted it. Only
            // this editor's window: Esc in another window of the app does not end it.
            let window = noticeWindow
            let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if event.keyCode == 53, let own = window.window, event.window === own {
                    Task { @MainActor in endedFindNotice = shown }
                }
                return event
            }
            defer { if let monitor { NSEvent.removeMonitor(monitor) } }
            try? await Task.sleep(nanoseconds: UInt64(EditorFindNotice.duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            endedFindNotice = shown
        }
        .onChange(of: endedFindNotice) { _, ended in
            if EditorFindNotice.ends(ended, current: document.findNoticeAt) { document.findNoticeAt = nil }
        }
    }

    private var canOpenInReview: Bool { document.kind == .change && document.commit == nil && actions.onOpenInReview != nil }

    private func diskBanner(_ notice: String) -> some View {
        // Its help is about a file that changed under edits; a file that was deleted has none to point to.
        var help: (() -> Void)?
        if case .changed = document.diskState { help = { actions.onOpenHelp(EditorHelp.bannerTopic) } }
        return DocumentBanner(message: notice, onHelp: help) {
            if case .changed = document.diskState {
                Button(EditorHelp.Names.compare, action: actions.onCompareDisk)
                    .buttonStyle(DocumentProminentButtonStyle())
                    .help("Compare a snapshot of your buffer with the file on disk")
                Button(EditorHelp.Names.discardAndReload, role: .destructive) { confirmsDiscard = true }
                    .help("Read the file again, discarding your unsaved edits")
                Button(EditorHelp.Names.keepMine, action: actions.onKeepEdits)
                    .help("Keep your edits; saving overwrites the file on disk")
            }
        }
        .confirmationDialog("Discard your edits to \(document.title)?", isPresented: $confirmsDiscard,
                            titleVisibility: .visible) {
            Button(EditorHelp.Names.discardAndReload, role: .destructive, action: actions.onReload)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The file is read again from disk, replacing your unsaved edits.")
        }
    }

    private func errorBanner(_ message: String) -> some View {
        DocumentBanner(message: message, onClose: { document.isErrorDismissed = true }) {
            if let action = document.errorAction {
                Button(action.title) {
                    switch action {
                    case .saveAgain: actions.onSave()
                    case .tryAgain: actions.onReload()
                    }
                }
            }
        }
    }

    // MARK: Git annotations

    private func updateLineChangeColors() {
        lineChangeCoordinator.setColors(added: NSColor(theme.vcs(.added)), modified: NSColor(theme.vcs(.modified)),
                                        deleted: NSColor(theme.vcs(.deleted)))
        blameCoordinator.setColor(NSColor(theme.muted))
        sessionCoordinator.setBackground(NSColor(theme.contentBackground))
        noteMarksCoordinator.style = EditorNoteMarkStyle(theme: theme, typography: typography)
    }

    private var gitLoadID: String {
        "\(document.id)|\(document.version ?? "")|\(gitBasesVersion)"
    }

    private func loadGitBases() async {
        guard document.version != nil, !document.isUntitled else { return }
        let (path, location) = (document.path, document.location)
        guard let bases = await WorkspaceFiles.blocking(at: location, priority: .utility, {
            Optional(WorkspaceFiles.gitBases(path, at: location))
        }), !Task.isCancelled else { return }
        lineChangeCoordinator.setBases(head: bases.head, index: bases.index)
    }

    private func loadGitBlame() async {
        guard !Task.isCancelled else { return }
        blameCoordinator.setBlame(nil)
        guard showsInlineGitBlame, isFocused, document.version != nil, !document.isUntitled else { return }
        let (path, location) = (document.path, document.location)
        let blame = await WorkspaceFiles.blocking(at: location, priority: .utility) {
            WorkspaceFiles.gitBlame(path, at: location)
        }
        guard !Task.isCancelled else { return }
        blameCoordinator.setBlame(blame)
    }

    /// Reloads the Git bases when the index or HEAD changes, e.g. after staging or committing in
    /// a terminal. Local repositories only; over SSH the bases reload on refresh or reactivation.
    private func watchGitDirectory() async {
        let location = document.location
        // Not over SSH, where it would only wait for a slot of the machine to learn nothing.
        guard location.isLocal else {
            gitDirectoryWatcher = nil
            return
        }
        let directory = await WorkspaceFiles.blocking(at: location, priority: .utility) {
            WorkspaceFiles.localGitDirectory(at: location)
        }
        guard !Task.isCancelled else { return }
        gitDirectoryWatcher = directory.flatMap { GitDirectoryWatcher(directory: $0) { gitBasesVersion += 1 } }
    }

    // MARK: Find

    private var previewHighlight: MarkdownSearchHighlight? {
        guard find.isVisible, findTarget == .preview, !find.previewMatches.isEmpty else { return nil }
        var matches: [String: [MarkdownSearchHighlight.Match]] = [:]
        for (index, match) in find.previewMatches.enumerated() {
            matches[match.key, default: []].append(.init(range: match.range, index: index))
        }
        return MarkdownSearchHighlight(matches: matches, current: find.current,
                                       color: theme.matchHighlight, currentColor: theme.activeMatchHighlight)
    }

    private func closeFind() {
        find.close()
        guard isFocused else { return }
        if findTarget == .source {
            document.focusRequest = UUID()
        } else if NotebookDocument.supports(document.path) {
            notebookFocusRequest += 1
        } else {
            previewHasKeyboardFocus = true
        }
    }

    private func openFind(replace: Bool) {
        if replace, NotebookDocument.supports(document.path), document.markdownMode == .preview {
            document.markdownMode = .source
        }
        var selected: String?
        if findTarget == .source, let range = cursorPositions.first?.range, range.length > 0,
           NSMaxRange(range) <= (document.text as NSString).length {
            selected = (document.text as NSString).substring(with: range)
        }
        find.open(replace: replace, query: selected)
        updateFind(anchor: cursorPositions.first?.range.location)
    }

    private func updateFind(anchor: Int?) {
        find.update(text: document.text, target: findTarget, anchor: anchor,
                    previewTextNodes: NotebookDocument.supports(document.path) ? notebookSearchText : nil)
        syncEditorMatches()
    }

    private func syncEditorMatches() {
        let ranges = find.isVisible && findTarget == .source ? find.sourceMatches.map(\.range) : []
        revealCoordinator.setFindMatches(ranges, current: find.current,
                                         color: NSColor(theme.matchHighlight),
                                         currentColor: theme.activeMatchFill, currentOutline: NSColor(theme.activeMatchOutline))
    }

    /// ⌘U or ⇧⌘U, from the editor or the find field: the selection steps through its history, and
    /// the find bar's count follows it onto the match it returns to.
    private func stepSelectionHistory(_ command: EditorCommand) {
        guard multiCursorCoordinator.perform(command), let selection = multiCursorCoordinator.newestSelection else { return }
        find.follow(selection: selection)
    }

    /// Selects the current match in the editor, or scrolls the preview to its block.
    private func revealFindMatch() {
        guard let current = find.current else { return }
        switch find.target {
        case .source:
            guard current < find.sourceMatches.count else { return }
            let range = find.sourceMatches[current].range
            // Selected through the coordinator, which records each match stepped to from the find
            // bar as a ⌘U step and scrolls to it; the editor, without the keyboard, does not
            // report it to the binding.
            multiCursorCoordinator.reveal(range)
            cursorPositions = [CursorPosition(range: range)]
        case .preview:
            guard current < find.previewMatches.count else { return }
            previewFocus = MarkdownFindFocus(block: find.previewMatches[current].block, match: current)
        }
    }

    private func replaceCurrentMatch() {
        guard find.target == .source, let current = find.current, current < find.sourceMatches.count else { return }
        let match = find.sourceMatches[current]
        // The edit updates the text binding, which recomputes matches keeping the index: the next match.
        revealsAfterEdit = true
        revealCoordinator.replace([(match.range, find.replacementText(for: match, in: document.text))])
    }

    private func replaceAllMatches() {
        guard find.target == .source, !find.sourceMatches.isEmpty else { return }
        let text = document.text
        revealCoordinator.replace(find.sourceMatches.map { ($0.range, find.replacementText(for: $0, in: text)) })
    }

    /// ⌥↩ in the find bar: a cursor on every match, then back to the editor as in Zed.
    private func selectAllMatches() {
        guard find.target == .source, !find.sourceMatches.isEmpty else { return }
        let ranges = find.sourceMatches.map(\.range)
        let current = find.current.flatMap { $0 < ranges.count ? ranges[$0] : nil }
        find.close()
        multiCursorCoordinator.select(ranges, newest: current)
    }

    /// Selects the requested line or match and scrolls it into view.
    private func applyReveal() {
        guard let reveal = document.reveal else { return }
        let selection: NSRange
        if let absoluteRange = reveal.absoluteRange {
            let length = document.metadata.utf16Length
            guard absoluteRange.location >= 0, absoluteRange.location <= length,
                  absoluteRange.length >= 0, absoluteRange.length <= length - absoluteRange.location else { return }
            selection = absoluteRange
        } else {
            guard let line = WorkspaceSearch.range(ofLine: reveal.line, in: document.text as NSString) else { return }
            // External search uses LF line numbers. A column typed in Go to File may exceed the line.
            selection = reveal.range.map {
                let start = min($0.location, line.length)
                return NSRange(location: line.location + start, length: min($0.length, line.length - start))
            } ?? NSRange(location: line.location, length: 0)
        }
        cursorPositions = [CursorPosition(range: selection)]
        document.reveal = nil
        DispatchQueue.main.async {
            revealCoordinator.scrollSelectionToVisible()
            multiCursorCoordinator.syncSelection()
        }
    }

    private func applyFocusRequest() {
        guard document.focusRequest != nil else { return }
        document.focusRequest = nil
        revealCoordinator.focus()
    }
}

/// Keeps the editor controller so a reveal can scroll the new selection into view, find matches
/// can be highlighted, and replacements go through the editor's undo stack.
final class EditorRevealCoordinator: TextViewCoordinator {
    private weak var controller: TextViewController?
    private var findRanges: [NSRange] = []
    private var currentFind: Int?
    private var findColor = NSColor.systemYellow
    private var currentFindColor = NSColor.systemOrange
    /// The outline of the current match, which tells it from the others now that its fill is the ground's own shade.
    private var findOutline: NSColor?
    private var findLayers: [CALayer] = []
    private var scrollObserver: NSObjectProtocol?
    private var frameObserver: NSObjectProtocol?
    private var redrawsAfterLayout = false
    private var focusesWhenReady = false

    func prepareCoordinator(controller: TextViewController) {
        self.controller = controller
        drawFindMatches()
        // The text view joins its window after this returns.
        if focusesWhenReady { DispatchQueue.main.async { [weak self] in self?.focus() } }
    }

    func scrollSelectionToVisible() { controller?.textView.scrollSelectionToVisible() }

    /// The text the editor shows, or nil when no editor is shown.
    var text: String? { controller?.textView.string }

    /// Undoes or redoes the editor's last change, for ⌘Z pressed in a preview beside it.
    /// Returns false when no editor is shown.
    @discardableResult
    func undo(redo: Bool) -> Bool {
        guard let undo = controller?.textView._undoManager else { return false }
        if redo { undo.redo() } else { undo.undo() }
        return true
    }

    /// Puts text the document read again from disk into the editor, replacing only the part that
    /// differs, so the cursors and the scroll position stay where they were as far as possible.
    /// The replacement can be undone, as in VS Code.
    func showText(_ text: String) {
        guard let textView = controller?.textView, textView.string != text else { return }
        let old = textView.string as NSString
        let new = text as NSString
        let range = Self.changedRange(from: old, to: new)
        let replacement = new.substring(with: NSRange(location: range.location,
                                                      length: new.length - (old.length - range.length)))
        replace([(range, replacement)])
    }

    /// The range of `old` that differs from `new`, after their common prefix and before their common
    /// suffix, never splitting a surrogate pair.
    static func changedRange(from old: NSString, to new: NSString) -> NSRange {
        let shorter = min(old.length, new.length)
        var prefix = 0
        while prefix < shorter && old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        if prefix > 0, UTF16.isLeadSurrogate(old.character(at: prefix - 1)) { prefix -= 1 }
        var suffix = 0
        while suffix < shorter - prefix
                && old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        if suffix > 0, UTF16.isTrailSurrogate(old.character(at: old.length - suffix)) { suffix -= 1 }
        return NSRange(location: prefix, length: old.length - prefix - suffix)
    }

    /// Gives the editor the keyboard, now or once its text view is in a window.
    func focus() {
        guard let textView = controller?.textView, let window = textView.window else {
            focusesWhenReady = true
            return
        }
        focusesWhenReady = false
        window.makeFirstResponder(textView)
    }

    func textViewDidChangeText(controller: TextViewController) {
        // Ranges are stale until the find bar recomputes them from the new text.
        removeFindLayers()
    }

    func destroy() {
        removeFindLayers()
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        scrollObserver = nil
        frameObserver = nil
        controller = nil
    }

    func setFindMatches(_ ranges: [NSRange], current: Int?, color: NSColor, currentColor: NSColor, currentOutline: NSColor? = nil) {
        findRanges = ranges
        findOutline = currentOutline
        currentFind = current
        findColor = color
        currentFindColor = currentColor
        drawFindMatches()
    }

    /// Replaces ranges from last to first as one undoable edit.
    /// Returns false when no editor is shown to take the edit.
    @discardableResult
    func replace(_ replacements: [(range: NSRange, text: String)]) -> Bool {
        guard let textView = controller?.textView, textView.isEditable else { return false }
        let undo = textView._undoManager
        undo?.beginGrouping()
        for replacement in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            textView.replaceCharacters(in: replacement.range, with: replacement.text)
        }
        undo?.endGrouping()
        return true
    }

    private func removeFindLayers() {
        findLayers.forEach { $0.removeFromSuperlayer() }
        findLayers = []
    }

    /// Draws a highlight under each visible match, redrawn as the editor scrolls.
    private func drawFindMatches() {
        removeFindLayers()
        guard let textView = controller?.textView else { return }
        if scrollObserver == nil, let clipView = textView.enclosingScrollView?.contentView {
            clipView.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main
            ) { [weak self] _ in self?.drawFindMatches() }
        }
        if frameObserver == nil {
            // The text resizes when it rewraps, as when line wrapping turns on or off or the editor
            // resizes with wrapping on; draw again once the lines are laid out where they now go.
            textView.postsFrameChangedNotifications = true
            frameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: textView, queue: .main
            ) { [weak self] _ in self?.drawFindMatchesAfterLayout() }
        }
        guard !findRanges.isEmpty, let visible = textView.visibleTextRange else { return }
        let text = textView.textStorage.string as NSString
        let first = findRanges.partitioningIndex { NSMaxRange($0) >= visible.location }
        for index in findRanges.indices[first...] {
            let range = findRanges[index]
            guard range.location <= NSMaxRange(visible), NSMaxRange(range) <= text.length else { break }
            let color = index == currentFind ? currentFindColor : findColor
            // One rectangle per line, so matches spanning newlines are covered too.
            var start = range.location
            while start < NSMaxRange(range) {
                let newline = text.range(of: "\n", range: NSRange(location: start, length: NSMaxRange(range) - start))
                let end = newline.location == NSNotFound ? NSMaxRange(range) : newline.location
                if end > start {
                    drawFindRows(from: start, to: end, color: color, outline: index == currentFind ? findOutline : nil, in: textView)
                }
                start = end + 1
            }
        }
    }

    private func drawFindMatchesAfterLayout() {
        guard !findRanges.isEmpty, !redrawsAfterLayout else { return }
        redrawsAfterLayout = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            redrawsAfterLayout = false
            controller?.textView.layoutSubtreeIfNeeded()
            drawFindMatches()
        }
    }

    /// One rectangle per row of `start..<end`, which lies in one line: with line wrapping on, a
    /// match can cross into the next row.
    private func drawFindRows(from start: Int, to end: Int, color: NSColor, outline: NSColor? = nil, in textView: TextView) {
        let layout = textView.layoutManager
        var location = start
        while location < end, let lower = layout?.rectForOffset(location),
              let line = layout?.textLineForOffset(location),
              let row = line.data.lineFragments.getLine(atOffset: location - line.range.location) {
            let rowEnd = min(end, line.range.location + row.range.max)
            guard rowEnd > location, let last = layout?.rectForOffset(rowEnd - 1) else { return }
            let layer = CALayer()
            layer.frame = CGRect(x: lower.minX, y: lower.minY, width: max(last.maxX - lower.minX, 2),
                                 height: lower.height)
            layer.cornerRadius = 2
            layer.backgroundColor = color.cgColor
            if let outline {
                layer.borderColor = outline.cgColor
                layer.borderWidth = 1.5
            }
            textView.layer?.insertSublayer(layer, at: 1)
            findLayers.append(layer)
            location = rowEnd
        }
    }
}

extension CursorPosition {
    /// The editor fills in line and column once it reports a selection; a position set from a
    /// range, such as one restored after a relaunch, has -1 until then.
    func lineAndColumn(in text: String) -> (line: Int, column: Int) {
        if line > 0, column > 0 { return (line, column) }
        let string = text as NSString
        let location = range.location == NSNotFound ? 0 : min(max(range.location, 0), string.length)
        var line = 1, start = 0
        while start < location {
            var end = 0, contentsEnd = 0
            string.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
            // The last line has no line break to step over.
            guard end > contentsEnd, end <= location else { break }
            line += 1
            start = end
        }
        // Columns count UTF-16 units from the line's start, as the editor does.
        return (line, location - start + 1)
    }
}

private extension Array {
    /// The first index whose element satisfies `predicate`, for a predicate that is false then true.
    func partitioningIndex(where predicate: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if predicate(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// Undo for edits made outside the editor, such as a notebook cell changed in its preview. A
/// step keeps only the part it changed: `range` holds `current`, which `previous` replaced. It
/// puts `previous` back only while the text is still at `revision`, the one the step left, so
/// undoing after the document changed some other way does nothing rather than losing that change.
enum NotebookUndo {
    private static let target = NSObject()

    static func register(_ manager: UndoManager, revision: Int, range: NSRange, current: String, previous: String,
                         name: String, replace: @escaping (Int, NSRange, String) -> Int?) {
        manager.registerUndo(withTarget: target) { [weak manager] _ in
            guard let next = replace(revision, range, previous), let manager else { return }
            register(manager, revision: next, range: NSRange(location: range.location, length: (previous as NSString).length),
                     current: previous, previous: current, name: name, replace: replace)
        }
        manager.setActionName(name)
    }
}

extension WorkspaceDocumentStore {
    /// The tab `id` as a binding that follows the tab, not its place (#492). An index binding into `documents` keeps the
    /// index it had when the view was built, so a tab closed before it moves it: the view, or a task, a key monitor or a
    /// registered command that holds the binding, then reads past the end or reads and writes another tab. Reads give the
    /// tab as it is, found by `backupID` with `hint` (the index when the view was built) tried first, so a read is a
    /// subscript and builds no id; when the tab is closed, `fallback`, the value known when the view was built. Writes go to
    /// the tab, and are dropped when it is closed or has become another file (`replace` compares `id`). No state is kept beyond that.
    func binding(for id: String, backupID: UUID, hint: Int, fallback: WorkspaceDocument) -> Binding<WorkspaceDocument> {
        Binding(get: { [weak self] in self?.document(backupID: backupID, hint: hint) ?? fallback },
                set: { [weak self] in self?.replace($0, id: id, hint: hint) })
    }
}

/// The window a view is in, read by a key monitor that must hear only its own window's keys (#492). One box per editor view;
/// the probe clears it when the notice goes (the view leaves its window).
final class EditorWindowBox {
    weak var window: NSWindow?
}

/// Puts the window of the view it backs into `box`, as the view moves in and out of windows.
struct EditorWindowProbe: NSViewRepresentable {
    let box: EditorWindowBox

    func makeNSView(context: Context) -> ProbeView { ProbeView(box) }
    func updateNSView(_ view: ProbeView, context: Context) { view.box = box }

    final class ProbeView: NSView {
        var box: EditorWindowBox
        init(_ box: EditorWindowBox) {
            self.box = box
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func viewDidMoveToWindow() { box.window = window }
    }
}
