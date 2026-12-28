import SwiftUI

/// One row of the graph: its lines, its words and its menu.
struct WorkspaceHistoryRow: View {
    let row: HistoryRow
    @ObservedObject var model: WorkspaceHistoryModel
    /// Lanes of the widest row, so every title starts at one place.
    let width: Int
    let actions: WorkspaceHistoryActions
    let isLocal: Bool
    let open: () -> Void
    let toggle: () -> Void
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        HStack(spacing: 6) {
            HistoryGutter(lanes: row.lanes, mark: mark, isCurrent: group?.isCurrent == true, width: width)
            words
        }
        .padding(.leading, 6)
        .padding(.trailing, 9)
        .frame(height: typography.metric(23))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(model.selection == row.id ? Color.primary.opacity(0.12) : .clear)
        .contentShape(Rectangle())
        // Not a button, which would swallow the click on a header's chevron.
        .onTapGesture(perform: open)
        .help(tooltip)
        .contextMenu { menu }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityValue(row.isFolded.map { $0 ? "Collapsed" : "Expanded" } ?? "")
        .accessibilityAddTraits(isHeading ? [.isButton, .isHeader] : .isButton)
        .accessibilityAction(.default, open)
        .modifier(HistoryFoldAction(isFolded: isHeading ? row.isFolded : nil, toggle: toggle))
    }

    private var graph: HistoryGraph? { model.graph }
    private var base: String { graph?.reading.base?.name ?? "" }

    private var group: HistoryGroup? {
        switch row.content {
        case .group(let group, _), .commit(_, let group?), .cut(let group): group
        default: nil
        }
    }

    private var isHeading: Bool {
        switch row.content {
        case .group, .base, .older: true
        default: false
        }
    }

    private var mark: HistoryGutter.Mark {
        switch row.content {
        case .commit(let commit, _): isUnpushed(commit) ? .unpushed : .pushed
        case .group: .header
        case .run, .cut, .more: .folded
        default: .pushed
        }
    }

    private func agent(of group: HistoryGroup) -> HistoryAgent? { group.worktree.flatMap { model.agents[$0.path] } }

    private func isUnpushed(_ commit: HistoryCommit) -> Bool { graph?.reading.unpushed.contains(commit.id) == true }

    // MARK: Words

    @ViewBuilder private var words: some View {
        switch row.content {
        case .commit(let commit, _): HistoryCommitWords(commit: commit)
        case .group(let group, let isFolded):
            HistoryGroupWords(group: group, agent: agent(of: group), status: HistoryText.status(of: group, landing: model.landed[group.id]),
                              isFolded: isFolded, toggle: toggle)
        case .base: HistoryNote(text: base, status: unpushedInBase > 0 ? "↑\(unpushedInBase)" : "", isTitle: true)
        case .run(let count, let isOpen): HistoryNote(text: HistoryText.commits(count), symbol: isOpen ? "chevron.down" : "ellipsis")
        case .cut: HistoryNote(text: "Older commits")
        case .more: HistoryNote(text: model.isLoadingMore ? "Loading…" : "Show Older Commits", symbol: "ellipsis")
        case .older(let count): HistoryNote(text: HistoryText.older(than: count), isTitle: true)
        case .branches(let count): HistoryNote(text: HistoryText.more(count), symbol: "arrow.triangle.branch")
        }
    }

    private var unpushedInBase: Int { graph?.unpushedInBase ?? 0 }

    private var tooltip: String {
        switch row.content {
        case .commit(let commit, _): HistoryText.tooltip(of: commit, isUnpushed: isUnpushed(commit))
        case .group(let group, _): HistoryText.tooltip(of: group, agent: agent(of: group), base: base, landing: model.landed[group.id])
        case .base: baseTooltip
        case .run(_, let isOpen): isOpen ? "Fold these commits of \(base)" : "Show these commits of \(base)"
        case .cut: "Only the newest \(WorkspaceFiles.historyWorkLimit) commits of each branch are read"
        case .more: "Read \(HistoryGraph.page) more commits of \(base)"
        case .older: "Where these branches left \(base) is not in the commits read"
        case .branches: "Show all branches"
        }
    }

    private var baseTooltip: String {
        guard let reading = graph?.reading, let base = reading.base else { return "" }
        let fetched = reading.fetched.map {
            WorkspaceCommit(id: "", shortHash: "", subject: "", author: "", date: $0).relativeDate
        }
        return HistoryText.tooltip(ofBase: base, unpushed: unpushedInBase, fetched: fetched)
    }

    private var spoken: String {
        switch row.content {
        case .commit(let commit, let group): HistoryText.spoken(commit, by: group.flatMap(agent), on: group?.name ?? base, isUnpushed: isUnpushed(commit))
        case .group(let group, _): HistoryText.spoken(group, agent: agent(of: group), base: base, landing: model.landed[group.id])
        case .base: "\(base), " + baseTooltip.replacingOccurrences(of: "\n", with: ", ")
        case .run(let count, _): "\(HistoryText.commits(count)) of \(base)"
        case .cut(let group): "Older commits of \(group.name) are not shown"
        case .more: "Show older commits"
        case .older(let count): HistoryText.older(than: count)
        case .branches(let count): HistoryText.more(count)
        }
    }

    // MARK: Menu

    @ViewBuilder private var menu: some View {
        switch row.content {
        case .commit(let commit, _):
            Button("Copy Commit Hash", systemImage: "number") { AppActions.copy(commit.id) }
            Button("Copy Short Hash") { AppActions.copy(commit.shortHash) }
            Button("Copy Subject", systemImage: "text.quote") { AppActions.copy(commit.subject) }
        case .group(let group, let isFolded):
            HistoryGroupMenu(group: group, isFolded: isFolded, repository: graph?.reading.repository, actions: actions,
                             isLocal: isLocal, toggle: toggle)
        default: EmptyView()
        }
    }
}

/// VoiceOver's way to the chevron of a header, whose default action opens the review.
private struct HistoryFoldAction: ViewModifier {
    let isFolded: Bool?
    let toggle: () -> Void

    func body(content: Content) -> some View {
        if let isFolded {
            content.accessibilityAction(named: isFolded ? "Expand" : "Collapse", toggle)
        } else {
            content
        }
    }
}

private struct HistoryCommitWords: View {
    let commit: HistoryCommit
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        Text(commit.subject)
            .font(.system(size: typography.body))
            .lineLimit(1)
        Spacer(minLength: 4)
        // The age goes on while nothing else changes.
        TimelineView(.everyMinute) { _ in
            Text(HistoryText.age(of: commit.date, at: WorkspaceCommit.now()))
                .font(.system(size: typography.caption))
                .monospacedDigit()
                .dimForeground()
        }
        .fixedSize()
    }
}

/// The header of a branch.
private struct HistoryGroupWords: View {
    let group: HistoryGroup
    let agent: HistoryAgent?
    let status: String
    let isFolded: Bool
    let toggle: () -> Void
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        chevron
        name
        Spacer(minLength: 4)
        if let state = agent?.state { AgentStatusDot(state: state) }
        if !status.isEmpty {
            Text(status)
                .font(.system(size: typography.caption))
                .monospacedDigit()
                .dimForeground()
                .fixedSize()
        }
    }

    private var chevron: some View {
        Button(action: toggle) {
            Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                .font(.system(size: typography.tiny, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 10)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(group.commits.isEmpty ? 0 : 1)
        .disabled(group.commits.isEmpty)
    }

    /// One text, so a narrow header loses the end of the branch and never the agent. A name alone is cut in the middle,
    /// because both ends tell branches apart.
    private var name: some View {
        let isAlone = agent?.name == nil && group.stackedOn == nil
        return Text(words)
            .font(.system(size: typography.secondary))
            .lineLimit(1)
            .truncationMode(isAlone ? .middle : .tail)
            .layoutPriority(1)
    }

    private var words: AttributedString {
        func piece(_ text: String, isStrong: Bool = false, isDim: Bool = false) -> AttributedString {
            var piece = AttributedString(text)
            if isStrong { piece.inlinePresentationIntent = .stronglyEmphasized }
            if isDim { piece.foregroundColor = .secondary }
            return piece
        }
        var words = agent?.name.map { piece($0, isStrong: true) + piece(" · ", isDim: true) } ?? AttributedString()
        words += piece(group.name, isStrong: agent?.name == nil)
        if let stackedOn = group.stackedOn { words += piece(" on \(stackedOn)", isDim: true) }
        return words
    }
}

/// A row that is not a branch nor a commit.
private struct HistoryNote: View {
    let text: String
    var status = ""
    var symbol: String?
    var isTitle = false
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        if let symbol {
            Image(systemName: symbol).font(.system(size: typography.tiny, weight: .semibold)).foregroundStyle(.secondary).frame(width: 10)
        }
        Text(text)
            .font(.system(size: typography.secondary, weight: isTitle ? .semibold : .regular))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        Spacer(minLength: 4)
        if !status.isEmpty {
            Text(status).font(.system(size: typography.caption)).monospacedDigit().dimForeground().fixedSize()
        }
    }
}

private struct HistoryGroupMenu: View {
    let group: HistoryGroup
    let isFolded: Bool
    let repository: String?
    let actions: WorkspaceHistoryActions
    let isLocal: Bool
    let toggle: () -> Void

    var body: some View {
        if let worktree = group.worktree {
            if let review = actions.review {
                Button("Review Changes", systemImage: "plus.forwardslash.minus") { review(group) }
            }
            if let openSpace = actions.openSpace, !group.isCurrent {
                Button("Open Space", systemImage: "square.stack") { openSpace(worktree.path, repository) }
            }
            if actions.review != nil || (actions.openSpace != nil && !group.isCurrent) { Divider() }
        }
        if !group.commits.isEmpty {
            Button(isFolded ? "Expand" : "Collapse", action: toggle)
            Divider()
        }
        if let branch = group.worktree == nil || group.worktree?.branch != nil ? group.name : nil {
            Button("Copy Branch Name", systemImage: "doc.on.doc") { AppActions.copy(branch) }
        }
        if let worktree = group.worktree {
            Button("Copy Path") { AppActions.copy(worktree.path) }
            if isLocal {
                Button("Reveal in Finder", systemImage: "folder") { AppActions.reveal(worktree.path) }
            }
        }
    }
}
