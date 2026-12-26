import SwiftUI

/// The review's changed files: status, path, counts and whether each is viewed (epic #385, issue #390).
struct ReviewFileList: View {
    @ObservedObject var session: ReviewSession
    var onOpenFile: (String) -> Void = { _ in }
    /// The review is the focused document of its window: only then does the list answer Undo and Redo with the review's
    /// manager, as the table does (#435).
    var undoIsFocused = false
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    @State private var selection: String?
    /// The path the list selected to follow the diff's scroll, which must not scroll the diff back (#417 N5).
    @State private var followed: String?

    var body: some View {
        ScrollViewReader { proxy in
            list.onChange(of: session.position?.path) { _, path in
                guard let path, path != selection else { return }
                followed = path
                selection = path
                proxy.scrollTo(path)
            }
        }
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(session.listedFiles) { file in
                row(file)
                    .background(ReviewListUndoProbe(manager: session.undoManager, isFocused: undoIsFocused))
                    .listRowSelection(selection == file.path, theme)
                    .tag(file.path)
                    .id(file.path)
                    .contextMenu {
                        Button(session.isViewed(file.path) ? "Mark as Not Viewed" : "Mark as Viewed") { session.toggleViewed(file.path) }
                        Button("Open File") { onOpenFile(file.path) }
                            .disabled(file.originalPath == nil && file.worktreeStatus == "D")
                        Button("Copy Path") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(file.path, forType: .string)
                        }
                    }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(theme.sidebarBackground)
        .onChange(of: selection) { _, path in
            guard let path else { return }
            if path == followed { followed = nil; return }
            session.reveal(path)
        }
        .accessibilityIdentifier("review-file-list")
    }

    private func row(_ file: ReviewFileEntry) -> some View {
        let struck = session.state.struckOut.contains(file.path)
        let viewed = session.isViewed(file.path)
        return HStack(spacing: 6) {
            Button { session.toggleViewed(file.path) } label: {
                Image(systemName: viewed ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(viewed ? theme.accent : theme.muted)
            }
            .buttonStyle(.plain)
            .disabled(file.viewedKey(root: session.root) == nil)
            .help(viewed ? "Viewed. Mark as not viewed" : "Mark as viewed")
            .accessibilityLabel(viewed ? "Viewed" : "Not viewed")
            Text(Self.statusLetter(file)).font(.system(size: typography.caption, design: .monospaced))
                .foregroundStyle(theme.subtext).frame(width: 12)
            fittingLabel(file, struck: struck)
        }
        .font(.system(size: typography.body))
        .opacity(struck ? 0.55 : 1)
        .help(file.path)
        // One element per file (issue #396): its path, state, counts and mark in one sentence, and the viewed toggle as a named
        // action. The row's own action still selects the file and scrolls to it.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ReviewFileRowLabel.label(path: file.path, originalPath: file.originalPath, indexStatus: file.indexStatus,
                                                     worktreeStatus: file.worktreeStatus, isUntracked: file.isUntracked,
                                                     additions: file.counts?.additions, deletions: file.counts?.deletions,
                                                     viewed: viewed, struckOut: struck))
        .accessibilityActions {
            if file.viewedKey(root: session.root) != nil {
                Button(ReviewFileRowLabel.viewedActionName(viewed: viewed)) { session.toggleViewed(file.path) }
            }
        }
    }

    /// The name with its folder and counts. The name comes first (#583): the folder gives way to its last part and then to
    /// nothing, and the counts go where they would leave the name a stub of a few letters.
    private func fittingLabel(_ file: ReviewFileEntry, struck: Bool) -> some View {
        let folder = (file.path as NSString).deletingLastPathComponent
        return ViewThatFits(in: .horizontal) {
            label(file, struck: struck, folder: folder)
            if folder.contains("/") { label(file, struck: struck, folder: "…/" + (folder as NSString).lastPathComponent) }
            label(file, struck: struck)
            label(file, struck: struck, nameWidth: typography.body * 8)
            label(file, struck: struck, nameWidth: 0, showsCounts: false)
        }
    }

    /// `nameWidth` is the least the name takes; nil for the whole of it.
    private func label(_ file: ReviewFileEntry, struck: Bool, folder: String = "", nameWidth: CGFloat? = nil,
                       showsCounts: Bool = true) -> some View {
        HStack(spacing: 6) {
            Text((file.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle).strikethrough(struck)
                .foregroundStyle(theme.text)
                .frame(idealWidth: nameWidth, maxWidth: nameWidth == nil ? nil : .infinity, alignment: .leading)
            if !folder.isEmpty {
                Text(folder).lineLimit(1).font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
            }
            if nameWidth == nil { Spacer(minLength: 0) }
            if showsCounts, let counts = file.counts {
                Text("+\(counts.additions)").foregroundStyle(theme.addedText).fixedSize()
                Text("−\(counts.deletions)").foregroundStyle(theme.removedText).fixedSize()
            }
        }
    }

    /// One letter for the file's state in the scope shown.
    static func statusLetter(_ file: ReviewFileEntry) -> String {
        if file.isUntracked { return "U" }
        let letter = file.worktreeStatus != " " ? file.worktreeStatus : file.indexStatus
        return String(letter == " " ? "M" : letter)
    }
}

/// The file list's width (#417 N9): dragged by the divider, kept between reviews and launches.
enum ReviewFileListLayout {
    static let widthKey = "review.fileListWidth"
    static let shownKey = "review.showsFileList"
    static let defaultWidth = 240.0
    static let minimumWidth = 160.0
    static let maximumWidth = 520.0

    static func clamped(_ width: Double) -> Double { min(max(width, minimumWidth), maximumWidth) }

    /// The diff is left at least this much while the list can still give way (#583).
    static let diffWidth = 320.0

    /// The width the list takes of `available`: the chosen one, less where the diff beside it would be too narrow to
    /// name its files.
    static func shown(_ chosen: Double, in available: Double) -> Double {
        min(clamped(chosen), max(minimumWidth, available - diffWidth))
    }

    /// The width to save while the divider is dragged by `translation`, for the one chosen when the drag began. The
    /// drag goes from the width shown, and keeps the chosen one while it changes nothing shown.
    static func dragged(_ chosen: Double, by translation: Double, in available: Double) -> Double {
        let start = shown(chosen, in: available)
        let width = shown(start + translation, in: available)
        return width == start ? chosen : width
    }
}

/// "File 3 of 22 · Change 2 of 4": where the reader is in the review (#417 N5). The file counts among the listed
/// files; the change among the file's hunks, when its patch is read and a hunk is selected or at the top.
struct ReviewPosition: Equatable {
    var path: String
    var file: Int
    var files: Int
    var change: Int?
    var changes: Int?

    init?(file key: DiffFileKey, hunk: DiffHunkID?, in diff: ParsedDiff, listed: [String]) {
        guard let file = diff.files.first(where: { $0.key == key }), let index = listed.firstIndex(of: file.path) else { return nil }
        path = file.path
        self.file = index + 1
        files = listed.count
        if !file.hunks.isEmpty {
            changes = file.hunks.count
            change = hunk.flatMap { id in file.hunks.firstIndex { $0.id == id } }.map { $0 + 1 }
        }
    }

    var text: String {
        var text = "File \(file) of \(files)"
        if let change, let changes { text += " · Change \(change) of \(changes)" }
        return text
    }

    /// "6/22 · 1/4", for a header too narrow for `text`.
    var shortText: String {
        var text = "\(file)/\(files)"
        if let change, let changes { text += " · \(change)/\(changes)" }
        return text
    }

    var accessibilityText: String {
        var text = "File \(file) of \(files)"
        if let change, let changes { text += ", change \(change) of \(changes)" }
        return text
    }
}

/// Edit > Undo and Redo while the review's file list has the keyboard (#435). The list is an outline view that SwiftUI
/// owns, so a responder is put right after it in the responder chain; it answers with the review's undo manager, and
/// only while the review is the focused document, so another view's Undo is never taken.
final class ReviewListUndoResponder: NSResponder {
    weak var manager: UndoManager?
    var isFocused = false
    private var active: UndoManager? { isFocused ? manager : nil }

    @objc func undo(_ sender: Any?) { active?.undo() }
    @objc func redo(_ sender: Any?) { active?.redo() }

    override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(undo(_:)) || selector == #selector(redo(_:)) { return active != nil }
        return super.responds(to: selector)
    }

    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let manager = active else { return false }
        switch menuItem.action {
        case #selector(undo(_:)):
            menuItem.title = manager.undoMenuItemTitle
            return manager.canUndo
        case #selector(redo(_:)):
            menuItem.title = manager.redoMenuItemTitle
            return manager.canRedo
        default:
            return false
        }
    }

    /// Puts the responder right after `view` in its chain, once.
    func install(after view: NSView) {
        guard view.nextResponder !== self else { return }
        nextResponder = view.nextResponder
        view.nextResponder = self
    }
}

/// A row's invisible companion that finds the list's outline view above it and installs the undo responder there.
struct ReviewListUndoProbe: NSViewRepresentable {
    let manager: UndoManager
    let isFocused: Bool

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.responder.manager = manager
        view.responder.isFocused = isFocused
        view.install()
    }

    final class Probe: NSView {
        /// One responder per list: kept by the outline view's chain, shared by every row of it.
        var responder: ReviewListUndoResponder {
            if let outline, let installed = outline.nextResponder as? ReviewListUndoResponder { return installed }
            return own
        }
        private let own = ReviewListUndoResponder()
        private var outline: NSOutlineView? {
            var view = superview
            while let current = view, !(current is NSOutlineView) { view = current.superview }
            return view as? NSOutlineView
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            install()
        }

        func install() {
            guard let outline, !(outline.nextResponder is ReviewListUndoResponder) else { return }
            own.install(after: outline)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
