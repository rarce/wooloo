import SwiftUI

struct WorkspaceRepositoryView: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let location: WorkspaceFileLocation?
    let refreshVersion: Int
    /// Whether its window can be seen; a hidden one reads nothing.
    var isVisible = true
    let onChange: () -> Void
    let onNewSpace: ((String, String) -> Void)?
    /// A herdr-core layout wooloo can't read takes no new Space.
    var layoutLocked = false
    let onOpenCommitFile: (WorkspaceFileLocation, WorkspaceCommit, WorkspaceCommitFile) -> Void
    /// A Space-relative file whose history the History tab shows instead of the branch's.
    @Binding var historyPath: String?

    /// Explorer owns navigation; snapshot tests can inject the models.
    @StateObject var model = WorkspaceRepositoryModel()
    @StateObject var history = WorkspaceHistoryModel()
    var historyActions = WorkspaceHistoryActions()
    var panes: [ReviewWorktrees.Pane] = []
    var selectedTab = 0
    @Binding var selectedCommit: WorkspaceCommit?
    @State private var addRequest: AddWorktreeRequest?
    @State private var selectedCommitFile: String?
    @FocusState private var focus: WorkspaceHistoryFocus?

    /// Only of the Space on screen, also for the moment before the model selects it.
    private var listing: WorkspaceRepositoryListing? { model.isShowing(location) ? model.listing : nil }
    private var error: String? { model.error }
    private var isLoading: Bool { model.isLoading || (location != nil && !model.isShowing(location)) }
    private var commitFiles: [WorkspaceCommitFile]? { model.commitFiles }
    private var commitFilesError: String? { model.commitFilesError }

    private var identity: String {
        "\(location?.identity ?? "none")|\(refreshVersion)|\(model.reloadVersion)"
    }

    var body: some View {
        ZStack {
            if showsGraph {
                // Under an open commit it stays as it is, with its scroll position, for the way back.
                WorkspaceHistoryView(location: location, refresh: "\(refreshVersion)|\(model.reloadVersion)", model: history,
                                     actions: historyActions, panes: panes, focus: $focus) { open($0) }
                    .opacity(selectedCommit == nil ? 1 : 0)
                    .allowsHitTesting(selectedCommit == nil)
                    .accessibilityHidden(selectedCommit != nil)
            }
            if !showsGraph || selectedCommit != nil { page }
        }
        .background(theme.sidebarBackground)
        .onChange(of: location?.identity, initial: true) { _, _ in model.select(location, isVisible: isVisible) }
        .onChange(of: isVisible) { _, isVisible in model.setVisible(isVisible) }
        .onAppear { model.select(location, isVisible: isVisible) }
        .onDisappear { model.leave() }
        .task(id: "\(location?.identity ?? "")|\(selectedCommit?.id ?? "")") {
            await model.loadCommitFiles(selectedCommit?.id, at: location)
        }
        .task(id: "\(identity)|\(historyPath ?? "")") { await model.loadFileHistory(historyPath, at: location) }
        .onChange(of: location?.identity) { _, _ in
            selectedCommit = nil
            historyPath = nil
            model.cancelRemoval()
        }
        .onChange(of: historyPath) { _, path in
            guard path != nil else { return }
            selectedCommit = nil
        }
        .sheet(item: $addRequest) { request in
            AddWorktreeSheet(request: request) { branch, path, newBranch in
                if let location { model.addWorktree(at: location, branch: branch, path: path, newBranch: newBranch) }
            }
            .allowsQuitWhileShown()
        }
        .confirmationDialog(model.removal?.title ?? "", isPresented: Binding(
            get: { model.removal != nil }, set: { if !$0 { model.cancelRemoval() } }
        ), presenting: model.removal) { removal in
            switch removal {
            case .worktree(let removal):
                Button("Remove \((removal.tree.path as NSString).lastPathComponent)", role: .destructive) {
                    if let location { model.removeWorktree(removal.tree, at: location) }
                }
            case .branch(let branch):
                Button("Delete \(branch.name)", role: .destructive) {
                    if let location { model.deleteBranch(branch, at: location, onDeleted: onChange) }
                }
            }
        } message: { removal in
            Text(removal.message)
        }
        .dialogSeverity(model.removal?.isWarning == true ? .critical : .automatic)
        .alert(model.operationErrorTitle ?? "Operation Failed", isPresented: Binding(
            get: { model.operationError != nil }, set: { if !$0 { model.clearOperationError() } }
        )) {
            Button("OK") { model.clearOperationError() }
        } message: {
            Text(model.operationError ?? "")
        }
    }

    /// The branch's history, and not one file's or the Branches tab.
    private var showsGraph: Bool { selectedTab == 0 && historyPath == nil }

    @ViewBuilder private var page: some View {
        if selectedTab == 0 {
            scrolling {
                if let selectedCommit { commitDetail(selectedCommit) } else if let historyPath { fileHistory(historyPath) }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: .commit)
            .onKeyPress(.escape) {
                guard selectedCommit != nil else { return .ignored }
                closeCommit()
                return .handled
            }
        } else if isLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let listing {
            scrolling {
                if let age = model.age {
                    hint(age).foregroundStyle(theme.warningText).help(error ?? age)
                }
                branches(listing)
            }
        } else if let error {
            hint(error).foregroundStyle(theme.warningText)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            hint("Select a Space to browse its repository")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func scrolling<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, content: content)
                .padding(.vertical, 4)
        }
        .id("\(selectedTab)|\(selectedCommit?.id ?? "")")
    }

    private func open(_ commit: WorkspaceCommit) {
        selectedCommitFile = nil
        selectedCommit = commit
        // The page is not there yet to take the keyboard, which Escape needs.
        DispatchQueue.main.async { focus = .commit }
    }

    private func closeCommit() {
        selectedCommit = nil
        DispatchQueue.main.async { focus = showsGraph ? .graph : .commit }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: typography.body)).foregroundStyle(.secondary).padding(10)
    }

    private func heading(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: typography.caption, weight: .semibold))
            .dimForeground()
            .tracking(0.5)
            .padding(.horizontal, 11)
            .padding(.top, 10)
            .padding(.bottom, 5)
    }

    /// The commits that changed one file, under a header that goes back to the whole history.
    private func fileHistory(_ path: String) -> some View {
        Group {
            HStack(spacing: 5) {
                Image(systemName: "doc.text").font(.system(size: typography.caption))
                Text((path as NSString).lastPathComponent)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Button { historyPath = nil } label: {
                    Image(systemName: "xmark").font(.system(size: typography.caption, weight: .semibold))
                }
                .buttonStyle(.plain)
                .help("Show the whole history")
                .accessibilityLabel("Show the Whole History")
            }
            .font(.system(size: typography.secondary))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 11)
            .frame(height: typography.metric(22))
            .help("History of \(path)")
            if let error = model.fileHistoryError {
                hint(error).foregroundStyle(theme.warningText)
            } else if let commits = model.fileHistory {
                commitList(commits)
            } else {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(10)
            }
        }
    }

    private func commitList(_ commits: [WorkspaceCommit]) -> some View {
        Group {
            if commits.isEmpty { hint("No commits") }
            ForEach(commits) { commit in
                Button { open(commit) } label: {
                    commitSummary(commit)
                }
                .buttonStyle(.plain)
                .help(commit.id)
                .contextMenu { commitActions(commit) }
            }
        }
    }

    private func commitSummary(_ commit: WorkspaceCommit) -> some View {
        WorkspaceRevisionSummary(title: commit.subject) {
            WorkspaceRevisionMetadata(reference: commit.shortHash, author: commit.author,
                                      relativeDate: commit.relativeDate, absoluteDate: commit.absoluteDate)
        }
    }

    @ViewBuilder
    private func commitActions(_ commit: WorkspaceCommit) -> some View {
        Button("Copy Commit Hash", systemImage: "number") { AppActions.copy(commit.id) }
        Button("Copy Short Hash") { AppActions.copy(commit.shortHash) }
        Button("Copy Subject", systemImage: "text.quote") { AppActions.copy(commit.subject) }
    }

    private func commitDetail(_ commit: WorkspaceCommit) -> some View {
        Group {
            Button { closeCommit() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left").font(.system(size: typography.caption, weight: .semibold))
                    Text(historyPath.map { "History of \(($0 as NSString).lastPathComponent)" } ?? "History")
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .font(.system(size: typography.secondary))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 11)
                .frame(height: typography.metric(22))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Back to history")

            commitSummary(commit)
                .help(commit.id)
                .contextMenu { commitActions(commit) }
            Divider().padding(.vertical, 2)

            if let commitFilesError {
                hint(commitFilesError).foregroundStyle(theme.warningText)
            } else if let commitFiles {
                let added = commitFiles.compactMap(\.additions).reduce(0, +)
                let removed = commitFiles.compactMap(\.deletions).reduce(0, +)
                HStack(spacing: 6) {
                    Text(commitFiles.count == 1 ? "1 file" : "\(commitFiles.count) files")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    WorkspaceLineCountLabel(additions: added, deletions: removed)
                        .font(.system(size: typography.secondary, design: .monospaced))
                }
                .font(.system(size: typography.secondary))
                .padding(.horizontal, 11)
                .frame(height: typography.metric(20))
                if commitFiles.isEmpty { hint("No file changes") }
                ForEach(commitFiles) { file in commitFileRow(file, commit: commit) }
            } else {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(10)
            }
        }
    }

    private func commitFileRow(_ file: WorkspaceCommitFile, commit: WorkspaceCommit) -> some View {
        let kind = commitFileKind(file.status)
        let name = (file.path as NSString).lastPathComponent
        let directory = (file.path as NSString).deletingLastPathComponent
        return Button {
            guard let location else { return }
            selectedCommitFile = file.path
            onOpenCommitFile(location, commit, file)
        } label: {
            HStack(spacing: 6) {
                Text(String(file.status))
                    .font(.system(size: typography.caption, weight: .semibold))
                    .foregroundStyle(theme.vcsText(kind))
                    .frame(width: 11)
                Text(name)
                    .foregroundStyle(theme.vcsText(kind))
                    .strikethrough(kind == .deleted)
                    .lineLimit(1)
                    .layoutPriority(1)
                if !directory.isEmpty {
                    Text(directory)
                        .font(.system(size: typography.secondary))
                        .dimForeground()
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 4)
                if let additions = file.additions, let deletions = file.deletions {
                    WorkspaceLineCountLabel(additions: additions, deletions: deletions)
                        .font(.system(size: typography.secondary, design: .monospaced))
                } else {
                    Text("binary").font(.system(size: typography.caption)).dimForeground()
                }
            }
            .font(.system(size: typography.body))
            .padding(.horizontal, 11)
            .frame(height: typography.metric(23))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selectedCommitFile == file.path ? Color.primary.opacity(0.12) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(file.originalPath.map { "\($0) → \(file.path)" } ?? file.path)
        .contextMenu {
            Button("Copy Path", systemImage: "doc.on.doc") { AppActions.copy(file.path) }
        }
    }

    private func commitFileKind(_ status: Character) -> WorkspaceFileChange.Kind {
        switch status {
        case "A": return .added
        case "D": return .deleted
        case "R", "C": return .renamed
        default: return .modified
        }
    }

    private func branches(_ listing: WorkspaceRepositoryListing) -> some View {
        Group {
            heading("Local")
            let local = listing.branches.filter { !$0.isRemote }
            if local.isEmpty { hint("No local branches") }
            ForEach(local, id: \.refBytes) { branch in branchRow(branch, listing: listing) }

            heading("Remote")
            let remote = listing.branches.filter(\.isRemote)
            if remote.isEmpty { hint("No remote branches") }
            ForEach(remote, id: \.refBytes) { branch in branchRow(branch, listing: listing) }

            HStack {
                heading("Worktrees")
                Spacer()
                Button { prepareAdd(listing) } label: {
                    Image(systemName: "plus").font(.system(size: typography.body))
                }
                .buttonStyle(.plain)
                .help("Add worktree")
                .accessibilityLabel("Add Worktree")
                .padding(.trailing, 11)
                .disabled(listing.branches.isEmpty || !model.canMutate)
            }
            ForEach(listing.worktrees) { tree in
                HStack(spacing: 6) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: typography.secondary))
                        .foregroundStyle(.secondary)
                        .frame(width: 15)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tree.branch ?? "Detached HEAD")
                            .font(.system(size: typography.body))
                            .lineLimit(1)
                        Text(tree.path)
                            .font(.system(size: typography.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    if tree.path != listing.root && !tree.isBare && !tree.isLocked && !tree.isPrunable {
                        Button { askToRemove(tree) } label: {
                            Image(systemName: "minus.circle").font(.system(size: typography.body))
                        }
                        .buttonStyle(.plain)
                        .help("Remove worktree")
                        .accessibilityLabel("Remove Worktree \(tree.branch ?? (tree.path as NSString).lastPathComponent)")
                        .disabled(!model.canMutate)
                    }
                }
                .padding(.horizontal, 11)
                .frame(height: typography.metric(35))
                .contentShape(Rectangle())
                .help(tree.path)
                .contextMenu {
                    if let onNewSpace, tree.path != location?.root, !tree.isBare {
                        Button("Open as Space", systemImage: "square.stack") {
                            onNewSpace(tree.path, tree.branch ?? (tree.path as NSString).lastPathComponent)
                        }
                        .disabled(layoutLocked).help(layoutLocked ? CoreLayoutRefusal.unreadable.errorDescription ?? "" : "")
                        Divider()
                    }
                    Button("Copy Path", systemImage: "doc.on.doc") { AppActions.copy(tree.path) }
                    if let branch = tree.branch {
                        Button("Copy Branch Name") { AppActions.copy(branch) }
                    }
                    if location?.isLocal == true {
                        Button("Reveal in Finder", systemImage: "folder") { AppActions.reveal(tree.path) }
                    }
                    if tree.path != listing.root && !tree.isBare && !tree.isLocked && !tree.isPrunable {
                        Divider()
                        Button("Remove Worktree…", systemImage: "minus.circle", role: .destructive) {
                            askToRemove(tree)
                        }
                        .disabled(!model.canMutate)
                    }
                }
            }
        }
    }

    private func branchRow(_ branch: WorkspaceBranch, listing: WorkspaceRepositoryListing) -> some View {
        let deletion = listing.branchDeletions[branch.refBytes]
        return HStack(spacing: 6) {
            Image(systemName: branch.isCurrent ? "checkmark.circle.fill" : "arrow.triangle.branch")
                .font(.system(size: typography.secondary))
                .foregroundStyle(branch.isCurrent ? theme.accent : Color.secondary)
                .frame(width: 15)
            Text(branch.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if let deletion {
                Button { model.removal = .branch(deletion) } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plain)
                .help("Delete branch")
                .accessibilityLabel("Delete branch \(branch.name)")
                .disabled(model.isDeletingBranch || !model.canMutate)
            }
        }
        .font(.system(size: typography.body))
        .padding(.horizontal, 11)
        .frame(height: typography.metric(23))
        .contentShape(Rectangle())
        .help(branch.upstream.isEmpty ? branch.id : "Tracks \(branch.upstream)")
        .contextMenu {
            if !branch.isCurrent, !branch.isRemote
                || WorkspaceBranchPicker.canCheckOut(branch, among: listing.branches, remotes: []) {
                // A remote branch is checked out as a new local branch that tracks it, unless a local
                // branch already tracks it or has its name.
                Button(branch.isRemote ? "Check Out as Tracking Branch" : "Switch to Branch",
                       systemImage: "arrow.triangle.swap") {
                    if let location { model.switchBranch(branch, at: location, onSwitched: onChange) }
                }
                .disabled(!model.canMutate)
            }
            Button("Add Worktree from Branch…", systemImage: "plus") { prepareAdd(listing, from: branch) }
                .disabled(!model.canMutate)
            Divider()
            Button("Copy Branch Name", systemImage: "doc.on.doc") { AppActions.copy(branch.name) }
            if !branch.upstream.isEmpty {
                Button("Copy Upstream Name") { AppActions.copy(branch.upstream) }
            }
            if deletion != nil || listing.unmergedBranches[branch.refBytes] != nil {
                Divider()
                Button("Delete Branch…", systemImage: "minus.circle", role: .destructive) {
                    if let deletion {
                        model.removal = .branch(deletion)
                    } else if let location {
                        model.askToDeleteUnmerged(branch, at: location)
                    }
                }
                .disabled(model.isDeletingBranch || !model.canMutate)
            } else if !branch.isRemote, !branch.isCurrent, listing.worktrees.contains(where: { $0.branch == branch.name }) {
                Divider()
                Button("Delete Branch (Checked Out in a Worktree)", systemImage: "minus.circle") {}
                    .disabled(true)
            }
        }
    }

    private func askToRemove(_ tree: WorkspaceWorktree) {
        if let location { model.askToRemove(tree, at: location) }
    }

    private func prepareAdd(_ listing: WorkspaceRepositoryListing, from preferred: WorkspaceBranch? = nil) {
        addRequest = AddWorktreeRequest.suggested(for: listing, from: preferred)
    }

}

struct WorkspaceRevisionSummary<Metadata: View>: View {
    @Environment(\.woolooTypography) private var typography
    let title: String
    @ViewBuilder let metadata: () -> Metadata

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: typography.body)).lineLimit(2)
            metadata()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct WorkspaceLineCountLabel: View {
    @Environment(\.woolooTheme) private var theme
    let additions: Int
    let deletions: Int

    var body: some View {
        HStack(spacing: 4) {
            Text("+\(additions.formatted())").foregroundStyle(theme.addedText)
            Text("−\(deletions.formatted())").foregroundStyle(theme.removedText)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Added lines \(additions), removed lines \(deletions)")
    }
}

struct WorkspaceRevisionMetadata: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let reference: String
    let author: String?
    let relativeDate: String?
    let absoluteDate: String?

    var body: some View {
        HStack(spacing: 5) {
            Text(reference).foregroundStyle(theme.accent).fixedSize()
            if let author, !author.isEmpty {
                Text("·").accessibilityHidden(true)
                Text(author).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let relativeDate {
                Text(relativeDate).lineLimit(1).fixedSize()
                    .help(absoluteDate ?? relativeDate)
                    .accessibilityLabel(absoluteDate ?? relativeDate)
            }
        }
        .font(.system(size: typography.caption))
        .foregroundStyle(.secondary)
    }
}

/// A worktree or branch to remove, as the confirmation says it.
enum WorkspaceRemoval: Equatable {
    case worktree(WorkspaceWorktreeRemoval)
    case branch(WorkspaceBranchDeletion)

    var title: String {
        switch self {
        case .worktree: "Remove worktree?"
        case .branch(let branch):
            "Delete \(branch.unmerged == nil ? "" : "unmerged ")\(branch.remote == nil ? "local" : "remote") branch?"
        }
    }

    /// Whether commits that are not merged are involved.
    var isWarning: Bool {
        switch self {
        case .worktree(let removal): Self.warning(for: removal) != nil
        case .branch(let branch): branch.unmerged != nil
        }
    }

    var message: String {
        switch self {
        case .worktree(let removal):
            return [Self.warning(for: removal), "Git will remove this worktree only if it has no uncommitted changes."]
                .compactMap { $0 }.joined(separator: "\n\n")
        case .branch(let branch):
            let what = branch.remote.map { "This will delete \(branch.name) from the remote repository \($0)" }
                ?? "This will delete the local branch \(branch.name)"
            guard let commits = branch.unmerged else { return what + "." }
            let loss = switch commits.unique {
            case 0: "Other branches or tags also have them."
            case 1: "1 commit is in no other branch or tag and will be lost."
            default: "\(commits.unique) commits are in no other branch or tag and will be lost."
            }
            return """
                \(branch.name) has \(Self.count(commits.count)) not in \(Self.shortName(branch.base)). \
                A branch merged by squash or rebase also looks like this.

                \(loss)

                \(what)\(branch.remote == nil ? "." : ", for everyone who uses it.")
                """
        }
    }

    private static func warning(for removal: WorkspaceWorktreeRemoval) -> String? {
        guard let branch = removal.tree.branch else {
            guard let commits = removal.commits else {
                return "wooloo couldn't check whether a branch has this worktree's commits. Any that none has will be lost."
            }
            guard commits.unique > 0 else { return nil }
            return "This worktree is on no branch and has \(count(commits.unique)) in no branch or tag, which will be lost."
        }
        guard let base = removal.base, let commits = removal.commits, commits.count > 0 else { return nil }
        return "Its branch \(branch) has \(count(commits.count)) not in \(shortName(base)). The branch and its commits are kept."
    }

    private static func count(_ commits: Int) -> String { commits == 1 ? "1 commit" : "\(commits) commits" }

    private static func shortName(_ ref: String) -> String {
        for prefix in ["refs/heads/", "refs/remotes/"] where ref.hasPrefix(prefix) { return String(ref.dropFirst(prefix.count)) }
        return ref
    }
}

/// The repository panel's listing, a selected commit's files, and worktree and branch operations.
@MainActor
final class WorkspaceRepositoryModel: ObservableObject {
    /// Shared with the Git bar and every window on the same worktree (`SpaceGitStore`).
    var listing: WorkspaceRepositoryListing? { lease?.value?.repository }
    /// Why the last read failed; what the one before brought stays.
    var error: String? { lease?.repositoryError }
    var isLoading: Bool { lease != nil && listing == nil && error == nil }
    /// How old what is shown is, when it could not be refreshed.
    var age: String? {
        guard let lease, listing != nil else { return nil }
        return SpaceGitAge.text(lease.freshness) ?? (error == nil ? nil : "Couldn't refresh")
    }
    /// Whether the last read worked since someone looks, so that the repository may be changed from what is shown.
    var canMutate: Bool { lease?.isConfirmed == true && error == nil }
    private let store: SpaceGitStore
    private var lease: SpaceGitLease?
    /// Bumped after an operation changes the repository, so the history is read again.
    @Published private(set) var reloadVersion = 0
    @Published private(set) var operationError: String?
    /// What `operationError` was doing, such as "Couldn't Delete Branch “topic”".
    private(set) var operationErrorTitle: String?
    @Published private(set) var isDeletingBranch = false
    /// What the confirmation asks about; nil when none is shown.
    @Published var removal: WorkspaceRemoval?
    /// The latest check before a confirmation, so an earlier or cancelled one shows nothing.
    private var removalCheck = 0
    @Published private(set) var commitFiles: [WorkspaceCommitFile]?
    @Published private(set) var commitFilesError: String?
    /// Commits of the file whose history is shown; nil while it loads or when none is.
    @Published private(set) var fileHistory: [WorkspaceCommit]?
    @Published private(set) var fileHistoryError: String?
    private var fileHistoryKey: String?
    private var location: WorkspaceFileLocation?
    /// The commit whose files are wanted, with its location.
    private var commitKey: String?

    init(store: SpaceGitStore? = nil) { self.store = store ?? .shared }

    func reload() { reloadVersion += 1 }

    func clearOperationError() {
        operationError = nil
        operationErrorTitle = nil
    }

    /// Whether what is published is of `location`, and not of the Space shown before.
    func isShowing(_ location: WorkspaceFileLocation?) -> Bool { self.location?.identity == location?.identity && (lease != nil) == (location != nil) }

    /// Shows the repository of `location`, which is read when nothing else shows it.
    func select(_ location: WorkspaceFileLocation?, isVisible: Bool = true) {
        if self.location?.identity != location?.identity { leave() }
        self.location = location
        guard lease == nil, let location else { return }
        objectWillChange.send()
        lease = store.lease(location, isVisible: isVisible) { [weak self] in self?.objectWillChange.send() }
    }

    func setVisible(_ isVisible: Bool) { lease?.isVisible = isVisible }

    func leave() {
        guard lease != nil else { return }
        objectWillChange.send()
        lease?.release()
        lease = nil
    }

    /// Selects `location` and returns once it was read again.
    func load(_ location: WorkspaceFileLocation?) async {
        select(location)
        await lease?.refresh()
    }

    /// Loads the files of the selected commit; nil clears them.
    func loadCommitFiles(_ hash: String?, at location: WorkspaceFileLocation?) async {
        commitKey = hash.map { "\(location?.identity ?? "")|\($0)" }
        commitFiles = nil
        commitFilesError = nil
        guard let location, let hash, let key = commitKey else { return }
        let start = TerminalPipelineMetrics.now()
        defer { TerminalPipelineMetrics.spanShown("commit-files", start: start, detail: location.isLocal ? "local" : "ssh") }
        let result = await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            Result { try WorkspaceFiles.commitFiles(hash, at: location) }
        }
        guard commitKey == key else { return }
        switch result {
        case .success(let files): commitFiles = files
        case .failure(let failure): commitFilesError = failure.localizedDescription
        }
    }

    /// Loads the commits that changed `path`; nil clears them.
    func loadFileHistory(_ path: String?, at location: WorkspaceFileLocation?) async {
        let key = path.map { "\(location?.identity ?? "")|\($0)" }
        // A reload of the file shown keeps its commits on screen.
        if key != fileHistoryKey { fileHistory = nil }
        fileHistoryKey = key
        fileHistoryError = nil
        guard let location, let path, let key else { fileHistory = nil; return }
        let result = await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            Result { try WorkspaceFiles.fileHistory(path, at: location) }
        }
        guard fileHistoryKey == key else { return }
        switch result {
        case .success(let commits): fileHistory = commits
        case .failure(let failure): fileHistoryError = failure.localizedDescription
        }
    }

    func addWorktree(at location: WorkspaceFileLocation, branch: WorkspaceBranch, path: String, newBranch: String) {
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = newBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        run(at: location, title: "Couldn't Add Worktree “\((path as NSString).lastPathComponent)”") {
            try WorkspaceFiles.addWorktree(at: location, path: path, branch: branch, newBranch: name.isEmpty ? nil : name)
        }
    }

    func switchBranch(_ branch: WorkspaceBranch, at location: WorkspaceFileLocation, onSwitched: @escaping () -> Void) {
        run(at: location, title: "Couldn't Switch to “\(branch.name)”", onSuccess: onSwitched) {
            try WorkspaceFiles.switchBranch(branch, at: location)
        }
    }

    func cancelRemoval() {
        removalCheck += 1
        removal = nil
    }

    /// Asks before removing a worktree, once it is known what its commits are in.
    func askToRemove(_ tree: WorkspaceWorktree, at location: WorkspaceFileLocation) {
        cancelRemoval()
        let check = removalCheck
        Task {
            let removal: WorkspaceWorktreeRemoval? = await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
                WorkspaceFiles.worktreeRemoval(tree, at: location)
            }
            if removalCheck == check, let removal { self.removal = .worktree(removal) }
        }
    }

    /// Asks before deleting a branch that is not merged, once it is known which commits that loses.
    func askToDeleteUnmerged(_ branch: WorkspaceBranch, at location: WorkspaceFileLocation) {
        cancelRemoval()
        let check = removalCheck
        Task {
            let result = await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
                Result { try WorkspaceFiles.unmergedDeletion(of: branch.refBytes, at: location) }
            }
            guard removalCheck == check else { return }
            switch result {
            case .success(let deletion): removal = .branch(deletion)
            case .failure(let failure):
                operationErrorTitle = "Couldn't Delete Branch “\(branch.name)”"
                operationError = failure.localizedDescription
            }
        }
    }

    /// Git refuses to remove a worktree with uncommitted changes; that refusal is reported.
    func removeWorktree(_ tree: WorkspaceWorktree, at location: WorkspaceFileLocation) {
        run(at: location, title: "Couldn't Remove Worktree “\((tree.path as NSString).lastPathComponent)”") {
            try WorkspaceFiles.removeWorktree(at: location, path: tree.path)
        }
    }

    func deleteBranch(_ branch: WorkspaceBranchDeletion, at location: WorkspaceFileLocation,
                      onDeleted: @escaping () -> Void) {
        guard !isDeletingBranch else { return }
        isDeletingBranch = true
        run(at: location, title: "Couldn't Delete Branch “\(branch.name)”", onSuccess: onDeleted,
            onFinish: { self.isDeletingBranch = false }) {
            try WorkspaceFiles.deleteBranch(branch, at: location)
        }
    }

    private func run(at location: WorkspaceFileLocation, title: String, onSuccess: @escaping () -> Void = {},
                     onFinish: @escaping () -> Void = {},
                     _ operation: @escaping @Sendable () throws -> Void) {
        Task {
            defer { onFinish() }
            let result = await WorkspaceFiles.blocking(at: location) { Result { try operation() } }
            switch result {
            case .success:
                reloadVersion += 1
                onSuccess()
            case .failure(let failure):
                operationErrorTitle = title
                operationError = failure.localizedDescription
            }
        }
    }
}

struct AddWorktreeRequest: Identifiable {
    let id = UUID()
    let branches: [WorkspaceBranch]
    let branchID: String
    let path: String
    let newBranch: String

    /// Starts from `preferred`, or the first local branch not checked out. A branch that is
    /// already checked out or remote needs a new local branch, named after it. The worktree
    /// goes beside the repository, named after the repository and the branch.
    static func suggested(for listing: WorkspaceRepositoryListing, from preferred: WorkspaceBranch? = nil) -> AddWorktreeRequest? {
        guard let branch = preferred ?? listing.branches.first(where: { !$0.isRemote && !$0.isCurrent })
            ?? listing.branches.first else { return nil }
        let newBranch = (branch.isCurrent || branch.isRemote)
            ? branch.name.split(separator: "/").last.map(String.init).map { $0 + "-worktree" } ?? "worktree"
            : ""
        let parent = (listing.root as NSString).deletingLastPathComponent
        let name = (listing.root as NSString).lastPathComponent
        let path = parent + "/" + name + "-" + branch.name.replacingOccurrences(of: "/", with: "-")
        return AddWorktreeRequest(branches: listing.branches, branchID: branch.id, path: path, newBranch: newBranch)
    }
}

private struct AddWorktreeSheet: View {
    @Environment(\.woolooTypography) private var typography
    let request: AddWorktreeRequest
    let onAdd: (WorkspaceBranch, String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var branchID: String
    @State private var path: String
    @State private var newBranch: String

    init(request: AddWorktreeRequest, onAdd: @escaping (WorkspaceBranch, String, String) -> Void) {
        self.request = request
        self.onAdd = onAdd
        _branchID = State(initialValue: request.branchID)
        _path = State(initialValue: request.path)
        _newBranch = State(initialValue: request.newBranch)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Worktree").font(.headline)
            Picker("Start from", selection: $branchID) {
                ForEach(request.branches) { branch in
                    Text(branch.isRemote ? "Remote · \(branch.name)" : "Local · \(branch.name)")
                        .tag(branch.id)
                }
            }
            TextField("Absolute path", text: $path)
            TextField("New local branch (optional)", text: $newBranch)
            Text("A remote branch needs a new local branch name. Git refuses to add a branch that is already checked out.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add") {
                    guard let branch = request.branches.first(where: { $0.id == branchID }) else { return }
                    onAdd(branch, path, newBranch)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || branchID.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
