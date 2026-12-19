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

    var body: some View {
        List(selection: $selection) {
            ForEach(session.state.files) { file in
                row(file)
                    .background(ReviewListUndoProbe(manager: session.undoManager, isFocused: undoIsFocused))
                    .tag(file.path)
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
        .onChange(of: selection) { _, path in if let path { session.reveal(path) } }
        .accessibilityIdentifier("review-file-list")
    }

    private func row(_ file: ReviewFileEntry) -> some View {
        let struck = session.state.struckOut.contains(file.path)
        let viewed = session.isViewed(file.path)
        return HStack(spacing: 6) {
            Button { session.toggleViewed(file.path) } label: {
                Image(systemName: viewed ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(viewed ? theme.accent : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(file.viewedKey(root: session.root) == nil)
            .help(viewed ? "Viewed. Mark as not viewed" : "Mark as viewed")
            .accessibilityLabel(viewed ? "Viewed" : "Not viewed")
            Text(Self.statusLetter(file)).font(.system(size: typography.caption, design: .monospaced))
                .foregroundStyle(.secondary).frame(width: 12)
            Text((file.path as NSString).lastPathComponent).lineLimit(1).strikethrough(struck)
            Text((file.path as NSString).deletingLastPathComponent).lineLimit(1).truncationMode(.head)
                .font(.system(size: typography.caption)).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let counts = file.counts {
                Text("+\(counts.additions)").foregroundStyle(.green)
                Text("−\(counts.deletions)").foregroundStyle(.red)
            }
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

    /// One letter for the file's state in the scope shown.
    static func statusLetter(_ file: ReviewFileEntry) -> String {
        if file.isUntracked { return "U" }
        let letter = file.worktreeStatus != " " ? file.worktreeStatus : file.indexStatus
        return String(letter == " " ? "M" : letter)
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
