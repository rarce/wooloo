import SwiftUI

/// What the rows of the graph can do outside their list. Defaulted, so a view without a window around it only shows them.
struct WorkspaceHistoryActions {
    /// Opens Review Changes of a branch's worktree; nil when this window can't open one now.
    var review: ((HistoryGroup) -> Void)?
    /// Opens or selects the Space of a worktree, given the repository's main checkout.
    var openSpace: ((_ worktree: String, _ repository: String?) -> Void)?
    var showBranches: () -> Void = {}
}

/// What of the History tab has the keyboard.
enum WorkspaceHistoryFocus { case graph, commit }

/// The graph of Explorer > History (#602, `docs/history-graph.md`): the base branch, and the branches with work of their own
/// above the commit each one left. `HistoryGraph` says what the rows are.
struct WorkspaceHistoryView: View {
    let location: WorkspaceFileLocation?
    /// Changes when the repository may have; the read itself finds out.
    let refresh: String
    @ObservedObject var model: WorkspaceHistoryModel
    var actions = WorkspaceHistoryActions()
    /// Of every Space of the connection, for the names on the headers.
    var panes: [ReviewWorktrees.Pane] = []
    @FocusState.Binding var focus: WorkspaceHistoryFocus?
    let onOpenCommit: (WorkspaceCommit) -> Void
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    /// The row at the top of the list, which stays there when a refresh brings rows above it.
    @State private var top: HistoryRowID?

    var body: some View {
        VStack(spacing: 0) { content }
            .task(id: "\(location?.identity ?? "")|\(refresh)") { model.refresh(at: location) }
            .onChange(of: panes, initial: true) { _, panes in model.show(panes) }
    }

    @ViewBuilder private var content: some View {
        if !model.isShowing(location) || (model.graph == nil && model.error == nil) {
            if location == nil {
                hint("Select a Space to browse its repository").frame(maxHeight: .infinity, alignment: .top)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if model.graph == nil, let error = model.error {
            hint(error).foregroundStyle(theme.warningText).frame(maxHeight: .infinity, alignment: .top)
        } else {
            if let error = model.error {
                hint("Couldn't refresh the history. " + error).foregroundStyle(theme.warningText)
            }
            if model.rows.isEmpty {
                hint("No commits").foregroundStyle(.secondary).frame(maxHeight: .infinity, alignment: .top)
            } else {
                list
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: typography.body)).padding(10).frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: The list

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView { rows }
                .scrollPosition(id: $top, anchor: .top)
                .focusable()
                .focusEffectDisabled()
                .focused($focus, equals: .graph)
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return], phases: [.down, .repeat], action: press)
                .onChange(of: model.selection) { _, selection in
                    if focus == .graph, let selection { proxy.scrollTo(selection) }
                }
                .onChange(of: model.rows.first?.id) { old, new in
                    // At the top the new rows are what the person is looking for.
                    if top == old { top = new }
                }
                .onAppear {
                    if let start = model.selection ?? model.currentHeader { proxy.scrollTo(start, anchor: model.selection == nil ? .top : .center) }
                }
        }
    }

    private var rows: some View {
        let width = model.rows.map(\.lanes.width).max() ?? 1
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(model.rows) { row in
                WorkspaceHistoryRow(row: row, model: model, width: width, actions: actions, isLocal: location?.isLocal == true) {
                    focus = .graph
                    model.selection = row.id
                    open(row)
                } toggle: {
                    focus = .graph
                    model.selection = row.id
                    model.toggle(row)
                }
            }
        }
        .scrollTargetLayout()
        .padding(.vertical, 4)
    }

    private func press(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
        switch press.key {
        case .upArrow: model.move(by: -1)
        case .downArrow: model.move(by: 1)
        case .leftArrow: model.fold(true)
        case .rightArrow: model.fold(false)
        default:
            guard press.phase == .down, let row = model.selectedRow else { return .ignored }
            open(row)
        }
        return .handled
    }

    /// A click on the row, or Return.
    private func open(_ row: HistoryRow) {
        switch row.content {
        case .commit(let commit, _): onOpenCommit(commit.commit)
        case .group(let group, _):
            if let review = actions.review, group.worktree != nil { review(group) } else { model.toggle(row) }
        case .run: model.toggle(row)
        case .more: model.showMore()
        case .branches: actions.showBranches()
        case .base, .cut, .older: break
        }
    }
}
