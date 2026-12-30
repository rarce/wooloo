import SwiftUI

/// Sticky footer under Files and Changes: worktree and branch pickers plus a Git sync split button.
/// In Changes, a commit message editor sits above the status row.
struct WorkspaceGitBar: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let location: WorkspaceFileLocation
    /// Whether its window can be seen; a hidden one reads nothing.
    var isVisible = true
    var listingIdentity: WorkspaceFileLocation.Identity? = nil
    /// Working tree changes; non-nil shows the commit editor.
    let changes: [WorkspaceFileChange]?
    let onChange: () -> Void
    /// Opens a worktree checkout's Space, given the repository's main checkout.
    let onOpenWorktree: ((_ path: String, _ repository: String?) -> Void)?
    /// Takes a title naming the operation that failed, and its error.
    let onError: (_ title: String, _ message: String) -> Void
    /// The Herdr Spaces of this Mac, to tell which worktrees already have one.
    var spaces: [WoolooSpace] = []
    /// What the Changes list holds, and the way into the review of this worktree (issue #415); no closure, no button.
    var changeCount = 0
    var canOpenReview = false
    var onOpenReview: (() -> Void)?
    /// Takes the branch of `location` whenever it is known to be another; nil when HEAD is detached or it is not known.
    var onBranch: ((String?) -> Void)?

    /// Injectable so tests can wait for its load.
    @StateObject var model = WorkspaceGitBarModel()
    @State private var confirmsForcePush = false
    @State private var showsBranchPicker = false
    @State private var expandsEditor = false

    private var running: String? { model.running }

    var body: some View {
        VStack(spacing: 0) {
            if let changes {
                commitEditor(changes)
                Divider()
            }
            statusRow.id(location.identity)
        }
        .background(theme.sidebarBackground)
        .onChange(of: model.isShowing(location) ? model.status?.branch : nil, initial: true) { _, branch in
            onBranch?(branch)
        }
        .onChange(of: location.identity, initial: true) { _, _ in
            model.select(location, isVisible: isVisible)
            confirmsForcePush = false
            showsBranchPicker = false
        }
        .onChange(of: isVisible) { _, isVisible in model.setVisible(isVisible) }
        .onAppear { model.select(location, isVisible: isVisible) }
        .onDisappear { model.leave() }
        .confirmationDialog("How should Sync integrate the diverged branches?", isPresented: Binding(
            get: { model.pendingSyncStrategy != nil },
            set: { if !$0 { model.pendingSyncStrategy = nil } }
        )) {
            if let target = model.pendingSyncStrategy {
                Button("Rebase") { perform(.sync(target: target, strategy: .rebase)) }
                Button("Merge") { perform(.sync(target: target, strategy: .merge)) }
            }
            Button("Cancel", role: .cancel) { model.pendingSyncStrategy = nil }
        } message: {
            Text("Choose how to integrate remote commits before pushing. This applies only to this sync; Git configuration will not change.")
        }
        .confirmationDialog("Force push this branch?", isPresented: $confirmsForcePush) {
            Button("Force Push", role: .destructive) { perform(.forcePush) }
                .disabled(!model.canMutate(at: location.identity))
        } message: {
            Text("Remote commits not present locally will be overwritten, unless someone pushed since your last fetch.")
        }
    }

    private func statusContent(_ status: WorkspaceBranchStatus, reviewLabel: Bool, syncTitle: Bool) -> some View {
        HStack(spacing: 4) {
            worktreeMenu
            branchPicker(status)
            Spacer(minLength: 6)
            if let onOpenReview {
                ReviewEntryButton(availability: ReviewEntry.availability(hasGit: true, changeCount: changeCount, canOpen: canOpenReview),
                                  showsLabel: reviewLabel, action: onOpenReview)
            }
            if model.loadError == nil {
                syncButton(status, showsTitle: syncTitle)
            } else {
                Button("Try Again") { model.retryLoad() }
                    .controlSize(.small)
                    .fixedSize()
                    .help(model.loadError.map { "Couldn't read Git status: \($0)" } ?? "")
                    .accessibilityHint(model.loadError ?? "")
            }
        }
    }

    private var statusRow: some View {
        HStack(spacing: 4) {
            // For the moment before `select`, too: never the branch of the Space shown before.
            if !model.isShowing(location) {
                readingBranch
            } else if let status = model.status {
                // What gives up room before the branch name gives up any of its own, in this order: the Review
                // button's label, then the sync button's title. The first row that fits at its ideal width wins;
                // the last one truncates (the name, in the middle).
                ViewThatFits(in: .horizontal) {
                    statusContent(status, reviewLabel: true, syncTitle: true)
                    statusContent(status, reviewLabel: false, syncTitle: true)
                    statusContent(status, reviewLabel: false, syncTitle: false)
                }
            } else if let error = model.loadError {
                loadFailure(error)
            } else {
                readingBranch
            }
        }
        .font(.system(size: typography.body))
        .padding(.horizontal, 9)
        .frame(height: typography.metric(32))
        .background(model.isShowing(location) && model.loadError != nil ? theme.warning.opacity(0.12) : Color.clear)
    }

    private var readingBranch: some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: typography.secondary))
                .accessibilityHidden(true)
            Text("Reading branch…").lineLimit(1)
            Spacer(minLength: 0)
        }
        .dimForeground()
        .padding(.horizontal, 4)
    }

    /// `DocumentBanner` on one line, as tall as the bar; the error itself is its tooltip.
    private func loadFailure(_ error: String) -> some View {
        let message = "Couldn't read Git status"
        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.warning)
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                Text(message).fixedSize(horizontal: true, vertical: false)
                Text("Git error").fixedSize(horizontal: true, vertical: false)
            }
            .help(error)
            .accessibilityLabel(message)
            .accessibilityHint(error)
            Spacer(minLength: 0)
            Button("Try Again") { model.retryLoad() }
                .controlSize(.small)
                .fixedSize()
        }
        .onAppear { AccessibilityNotification.Announcement(message + ". " + error).post() }
    }

    // MARK: Commit

    private func commitEditor(_ changes: [WorkspaceFileChange]) -> some View {
        let coherent = model.canMutate(at: location.identity) && listingIdentity == location.identity
        let plan = WorkspaceCommitPlan(changes: coherent ? changes : [], locationIdentity: listingIdentity)
        let mode = plan.defaultMode
        // A commit message is code-like text, so it and its placeholder use the code font.
        let font = typography.swiftUICodeFont
        let available = { (mode: WorkspaceCommitMode) in plan.isAvailable(mode, typed: model.message) }
        // Until the Space's changes are known, there is no reason to give.
        let reason = coherent ? plan.disabledReason(typed: model.message) : nil
        let placeholder = coherent ? plan.suggestion ?? plan.disabledReason(typed: "") : nil
        return VStack(alignment: .trailing, spacing: 6) {
            // Two lines when idle, growing with the message up to the editor's height.
            ZStack(alignment: .topLeading) {
                Text(verbatim: " \n ")
                Text(model.message + " ")
            }
            .font(font)
            .padding(.leading, 5)
            .padding(.trailing, 23)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(maxHeight: 84, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: expandsEditor ? 220 : nil, alignment: .top)
            .hidden()
            .overlay {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $model.message)
                        .font(font)
                        .scrollContentBackground(.hidden)
                        .padding(.trailing, 18)
                    if model.message.isEmpty {
                        Text(placeholder ?? "Commit message")
                            .font(font)
                            .dimForeground()
                            .padding(.leading, 5)
                            .padding(.trailing, 18)
                            .allowsHitTesting(false)
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                Button {
                    expandsEditor.toggle()
                } label: {
                    Image(systemName: expandsEditor ? "arrow.down.right.and.arrow.up.left"
                                                    : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: typography.secondary))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: max(22, typography.metric(18)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // The larger target reaches past the corner, so the glyph stays in place.
                .offset(x: 2, y: (typography.metric(18) - max(22, typography.metric(18))) / 2)
                .help(expandsEditor ? "Shrink message editor" : "Expand message editor")
                .accessibilityLabel(expandsEditor ? "Shrink Message Editor" : "Expand Message Editor")
            }

            splitButton(title: running ?? mode.title, icon: nil, enabled: available(mode),
                        help: reason ?? "Commit (⌘↩)",
                        action: { model.commit(mode, plan: plan, finished: finished("Couldn't Commit")) }) {
                ForEach([WorkspaceCommitMode.staged, .tracked, .all], id: \.title) { item in
                    Button(item.title) { model.commit(item, plan: plan, finished: finished("Couldn't Commit")) }
                        .disabled(!available(item))
                }
                Divider()
                Button("Amend Last Commit") {
                    model.commit(.amend, plan: plan, finished: finished("Couldn't Amend the Last Commit"))
                }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!coherent)
        }
        .padding(.horizontal, 9)
        .padding(.top, 8)
        .padding(.bottom, 7)
        // Not by `coherent`: a read that fails must not take the keyboard from someone who types.
        .disabled(!model.canWrite(at: location.identity) || listingIdentity != location.identity || running != nil)
    }

    /// Reports an operation's failure under `title`, then lets the explorer refresh.
    private func finished(_ title: String) -> (String?) -> Void {
        { [onError, onChange] error in
            if let error { onError(title, error) }
            onChange()
        }
    }

    // MARK: Pickers

    @ViewBuilder
    private var worktreeMenu: some View {
        let others = model.otherWorktrees
        // Each worktree has its own Space, as in Herdr: opening one leaves this Space, its terminals
        // and agents as they are, so the menu says which worktrees already have a Space.
        let withSpaces = WorkspaceGitBarModel.spaces(of: others, in: spaces)
        let open = withSpaces.filter { $0.space != nil }
        let closed = withSpaces.filter { $0.space == nil }.map(\.tree)
        let name = model.currentWorktree.map(worktreeName) ?? (location.root as NSString).lastPathComponent
        let title = WorkspaceGitBarModel.pickerTitle(worktree: name, root: location.root)
        if !others.isEmpty {
            Menu {
                if let currentWorktree = model.currentWorktree {
                    Section("This Space") {
                        Button {} label: { Label(worktreeName(currentWorktree), systemImage: "checkmark") }
                            .disabled(true)
                    }
                }
                if !open.isEmpty {
                    Section("Go to Space") {
                        ForEach(open, id: \.tree.id) { entry in
                            Button {
                                onOpenWorktree?(entry.tree.path, model.repositoryCheckout)
                            } label: {
                                Label(WorkspaceGitBarModel.spaceTitle(worktreeName(entry.tree), space: entry.space),
                                      systemImage: "rectangle.stack")
                            }
                            .disabled(onOpenWorktree == nil)
                        }
                    }
                }
                if !closed.isEmpty {
                    Section("Open in New Space") {
                        ForEach(closed) { tree in
                            Button {
                                onOpenWorktree?(tree.path, model.repositoryCheckout)
                            } label: {
                                Label(worktreeName(tree), systemImage: "plus.rectangle.on.rectangle")
                            }
                            .disabled(onOpenWorktree == nil)
                        }
                    }
                }
            } label: {
                pickerLabel(title, icon: "folder")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .help("Open a worktree in its Space")
            .accessibilityLabel("Worktree " + name)
            if title != nil { Text("/").foregroundStyle(.tertiary) }
        }
    }

    private func branchPicker(_ status: WorkspaceBranchStatus) -> some View {
        let name = status.branch ?? status.shortHead
        let age = SpaceGitAge.text(model.freshness)
        let help = status.upstream.map { "Switch branch (tracking \($0))" } ?? "Switch branch"
        // The padding a borderless menu gives the worktree picker beside it.
        let label = pickerLabel(name, icon: "arrow.triangle.branch")
            .modifier(SpaceGitDim(isOld: age != nil))
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        return Group {
            if model.loadError == nil {
                Button { showsBranchPicker.toggle() } label: { label }
                    .buttonStyle(.plain)
                    .disabled(running != nil || !model.canMutate(at: location.identity))
            } else {
                // Not a disabled button, which would be dimmed twice.
                label.accessibilityElement(children: .ignore)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .help(age ?? help)
        .accessibilityLabel(name)
        .accessibilityValue(age ?? "")
        .contextMenu {
            Button("Copy Branch Name", systemImage: "doc.on.doc") { AppActions.copy(name) }
        }
        .popover(isPresented: $showsBranchPicker, arrowEdge: .top) {
            WorkspaceBranchPickerPanel(branches: model.repository?.branches ?? [],
                                       otherWorktrees: model.worktreesHoldingBranches,
                                       remotes: status.remotes, current: name, opensWorktrees: onOpenWorktree != nil,
                                       onChoose: choose, onCancel: { showsBranchPicker = false })
        }
    }

    private func choose(_ choice: WorkspaceBranchChoice) {
        showsBranchPicker = false
        guard model.canMutate(at: location.identity) else { return }
        switch choice {
        case .branch(_, worktree: let tree?):
            // A deleted worktree still holds its branch until pruned; there is nothing to open.
            if !tree.isPrunable { onOpenWorktree?(tree.path, model.repositoryCheckout) }
        case .branch(let branch, worktree: nil):
            if !branch.isCurrent { model.switchBranch(branch, finished: finished("Couldn't Switch to “\(branch.name)”")) }
        case .create(let name):
            model.createBranch(name, finished: finished("Couldn't Create Branch “\(name)”"))
        }
    }

    private func pickerLabel(_ title: String?, icon: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: typography.secondary))
                .foregroundStyle(.secondary)
            if let title {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private func worktreeName(_ tree: WorkspaceWorktree) -> String {
        (tree.path as NSString).lastPathComponent
    }

    // MARK: Sync

    private func perform(_ action: WorkspaceGitSync) {
        guard model.canMutate(at: location.identity) else { return }
        model.perform(action, finished: finished(action.failureTitle))
    }

    private func syncButton(_ status: WorkspaceBranchStatus, showsTitle: Bool = true) -> some View {
        let plan = WorkspaceSyncPlan(status: status)
        let action = plan.primaryAction
        let tracks = plan.tracksUpstream
        return splitButton(title: running ?? plan.primaryTitle, icon: action.icon, showsTitle: showsTitle,
                           enabled: plan.hasRemote, help: plan.primaryHelp,
                           action: { perform(action) }) {
            Button(WorkspaceGitSync.fetch.title, systemImage: WorkspaceGitSync.fetch.icon) { perform(.fetch) }
            Divider()
            Button(WorkspaceGitSync.pull.title, systemImage: WorkspaceGitSync.pull.icon) { perform(.pull) }
                .disabled(!tracks)
            Button(WorkspaceGitSync.pullRebase.title) { perform(.pullRebase) }
                .disabled(!tracks)
            Divider()
            if case .publish = action {
                Button(action.title, systemImage: action.icon) { perform(action) }
            } else {
                Button(WorkspaceGitSync.push.title, systemImage: WorkspaceGitSync.push.icon) { perform(.push) }
                    .disabled(!tracks)
            }
            Button("Force Push…") { confirmsForcePush = true }
                .disabled(!tracks)
        }
    }

    /// A primary action with a chevron menu of related actions, drawn as one bordered control.
    private func splitButton<MenuContent: View>(title: String, icon: String?, showsTitle: Bool = true, enabled: Bool, help: String,
                                                action: @escaping () -> Void,
                                                @ViewBuilder menu: () -> MenuContent) -> some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 5) {
                    if running != nil {
                        ProgressView().controlSize(.mini)
                    } else if let icon {
                        Image(systemName: icon).font(.system(size: typography.caption, weight: .semibold))
                    }
                    if showsTitle || icon == nil { Text(title).lineLimit(1) }
                }
                .font(.system(size: typography.secondary))
                .padding(.horizontal, 6)
                .frame(height: typography.metric(19))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .help(help)
            .accessibilityLabel(title)
            .accessibilityHint(help)

            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(width: 1, height: typography.metric(19))

            Menu(content: menu) {
                Image(systemName: "chevron.down")
                    .font(.system(size: typography.tiny, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: 20, height: typography.metric(19))
            .contentShape(Rectangle())
            .help("More actions")
        }
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.14)))
        .fixedSize()
        .disabled(running != nil || !model.canMutate(at: location.identity))
    }
}

/// What the commit button offers for a set of working tree changes.
struct WorkspaceCommitPlan {
    let locationIdentity: WorkspaceFileLocation.Identity?
    let changes: [WorkspaceFileChange]
    let staged: [WorkspaceFileChange]
    let tracked: [WorkspaceFileChange]

    init(changes: [WorkspaceFileChange], locationIdentity: WorkspaceFileLocation.Identity? = nil) {
        self.locationIdentity = locationIdentity
        self.changes = changes
        staged = changes.filter { $0.indexStatus != " " && $0.indexStatus != "?" }
        tracked = changes.filter { $0.kind != .untracked }
    }

    /// Staged changes when there are any, otherwise every tracked change.
    var defaultMode: WorkspaceCommitMode { staged.isEmpty ? .tracked : .staged }

    /// Zed-style default message when exactly one file changed.
    var suggestion: String? {
        let committed = staged.isEmpty ? tracked : staged
        guard committed.count == 1, let change = committed.first else { return nil }
        let name = (change.path as NSString).lastPathComponent
        switch change.kind {
        case .added, .untracked: return "Create \(name)"
        case .deleted: return "Delete \(name)"
        default: return "Update \(name)"
        }
    }

    func isAvailable(_ mode: WorkspaceCommitMode, typed: String) -> Bool {
        let hasMessage = !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || suggestion != nil
        switch mode {
        case .staged: return !staged.isEmpty && hasMessage
        case .tracked: return !tracked.isEmpty && hasMessage
        case .all: return !changes.isEmpty && hasMessage
        case .amend: return true
        }
    }

    /// Why the commit button's own action is off, or nil when it is on.
    func disabledReason(typed: String) -> String? {
        if isAvailable(defaultMode, typed: typed) { return nil }
        if changes.isEmpty { return "No changes to commit" }
        // Only untracked files: nothing is committed until some are staged.
        if staged.isEmpty && tracked.isEmpty { return "Stage changes to commit" }
        return "Write a commit message"
    }

    /// The typed message, or the suggestion when nothing was typed. An amend with no message
    /// keeps the last commit's.
    func message(for mode: WorkspaceCommitMode, typed: String) -> String {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty && mode != .amend ? (suggestion ?? "") : trimmed
    }
}

extension WorkspaceGitSync {
    /// Heads the alert when the action fails.
    var failureTitle: String {
        if case .publish(_, let branch) = self { return "Couldn't Publish “\(branch)”" }
        return "Couldn't \(title)"
    }
}

/// The sync button's main action for a branch: publish, pull, push, or fetch.
struct WorkspaceSyncPlan {
    let status: WorkspaceBranchStatus

    var hasRemote: Bool { !status.remotes.isEmpty }
    var tracksUpstream: Bool { status.upstream != nil }

    var primaryAction: WorkspaceGitSync {
        if status.upstream == nil, let branch = status.branch,
           let remote = status.remotes.first(where: { $0 == "origin" }) ?? status.remotes.first {
            return .publish(remote: remote, branch: branch)
        }
        if status.ahead > 0, status.behind > 0, let target = status.syncTarget { return .sync(target: target) }
        if status.behind > 0 { return .pull }
        if status.ahead > 0 { return .push }
        return .fetch
    }

    /// Both directions remain visible when the histories diverge.
    var primaryTitle: String {
        switch primaryAction {
        case .sync: return "Sync ↓\(status.behind) ↑\(status.ahead)"
        case .pull:
            return status.ahead > 0 ? "Pull ↓\(status.behind) ↑\(status.ahead)" : "Pull ↓\(status.behind)"
        case .push: return status.syncTarget != nil ? "Push ↑\(status.ahead)" : "Push"
        case let action: return action.title
        }
    }

    var primaryHelp: String {
        guard hasRemote else { return "This repository has no remotes" }
        let commits: (Int) -> String = { $0 == 1 ? "1 commit" : "\($0) commits" }
        switch primaryAction {
        case .sync(let target, _):
            return "Pull \(commits(status.behind)), then push to \(target.remote)/\(target.remoteRef.dropFirst(11))"
        case .pull:
            let pull = "Pull \(commits(status.behind))"
            return status.ahead > 0 ? pull + "; \(commits(status.ahead)) ahead of upstream. Push separately." : pull
        case .push:
            if let target = status.syncTarget {
                return "Push \(commits(status.ahead)) to \(target.remote)/\(target.remoteRef.dropFirst(11))"
            }
            return "Push using Git configuration; \(commits(status.ahead)) ahead of upstream"
        case let action: return action.title
        }
    }
}

/// The Git bar's branch status and repository, and the one Git operation it may run at a time.
@MainActor
final class WorkspaceGitBarModel: ObservableObject {
    var status: WorkspaceBranchStatus? { lease?.value?.status }
    var repository: WorkspaceRepositoryListing? { lease?.value?.repository }
    var freshness: SpaceGitFreshness { lease?.freshness ?? .current }
    /// Why the status could not be read the last time; nil once it is.
    var loadError: String? {
        guard !isRetrying, case .failed(let reason, _)? = lease?.freshness else { return nil }
        return reason
    }
    /// The running operation's label, such as "Committing…".
    @Published private(set) var running: String?
    @Published var message = ""
    @Published var pendingSyncStrategy: WorkspaceSyncTarget?
    private(set) var location: WorkspaceFileLocation?
    /// Set once the status was read for the Space shown, and until a read fails.
    var loadedLocationIdentity: WorkspaceFileLocation.Identity? { lease?.isConfirmed == true ? location?.identity : nil }
    private var locationGeneration = 0
    private let store: SpaceGitStore
    private var lease: SpaceGitLease?
    @Published private var isRetrying = false

    init(store: SpaceGitStore? = nil) { self.store = store ?? .shared }

    var currentWorktree: WorkspaceWorktree? {
        repository?.worktrees.first { $0.path == repository?.root }
    }

    /// The worktrees besides this one that can be opened: not bare, and not deleted without pruning.
    var otherWorktrees: [WorkspaceWorktree] {
        (repository?.worktrees ?? []).filter { $0.path != repository?.root && !$0.isBare && !$0.isPrunable }
    }

    /// The repository's main checkout, from which Herdr opens worktrees: Git lists it first.
    /// Nil for a bare repository, which has none.
    var repositoryCheckout: String? {
        repository?.worktrees.first.flatMap { $0.isBare ? nil : $0.path }
    }

    /// The worktree picker's text; nil, leaving its icon, when the explorer's root row above
    /// already shows that name.
    static func pickerTitle(worktree: String, root: String) -> String? {
        worktree == (root as NSString).lastPathComponent ? nil : worktree
    }

    /// Each worktree with the Herdr Space open on it, if any.
    static func spaces(of trees: [WorkspaceWorktree],
                       in spaces: [WoolooSpace]) -> [(tree: WorkspaceWorktree, space: WoolooSpace?)] {
        var byCheckout: [String: WoolooSpace] = [:]
        for space in spaces {
            if let path = space.worktreePath, byCheckout[path] == nil { byCheckout[path] = space }
        }
        return trees.map { ($0, byCheckout[$0.path]) }
    }

    /// A worktree's row among those with a Space: its name, the Space's label when it differs, and
    /// its agents' status when they are working or waiting.
    static func spaceTitle(_ name: String, space: WoolooSpace?) -> String {
        var title = name
        if let label = space?.label, label != name { title += " — " + label }
        switch space?.state {
        case .working?: title += " · working"
        case .blocked?: title += " · needs input"
        case .done?: title += " · done"
        default: break
        }
        return title
    }

    /// The worktrees besides this one, including deleted ones not yet pruned: Git keeps their
    /// branches checked out there.
    var worktreesHoldingBranches: [WorkspaceWorktree] {
        (repository?.worktrees ?? []).filter { $0.path != repository?.root && !$0.isBare }
    }

    var localBranches: [WorkspaceBranch] {
        (repository?.branches ?? []).filter { !$0.isRemote }
    }

    func canMutate(at identity: WorkspaceFileLocation.Identity) -> Bool {
        location?.identity == identity && loadedLocationIdentity == identity
    }

    /// Whether the commit message can be typed: also after a failed read, when nothing can be committed.
    func canWrite(at identity: WorkspaceFileLocation.Identity) -> Bool {
        location?.identity == identity && status != nil
    }

    func canCommit(_ plan: WorkspaceCommitPlan) -> Bool {
        guard let identity = location?.identity else { return false }
        return canMutate(at: identity) && plan.locationIdentity == identity
    }

    /// Whether what is published is of `location`, and not of the Space shown before.
    func isShowing(_ location: WorkspaceFileLocation) -> Bool { lease != nil && self.location?.identity == location.identity }

    /// Shows `location`, which is read when nothing else shows it.
    func select(_ location: WorkspaceFileLocation, isVisible: Bool = true) {
        if self.location?.identity != location.identity {
            locationGeneration += 1
            pendingSyncStrategy = nil
            isRetrying = false
            message = ""
            leave()
        }
        self.location = location
        guard lease == nil else { return }
        objectWillChange.send()
        lease = store.lease(location, isVisible: isVisible) { [weak self] in self?.objectWillChange.send() }
    }

    func setVisible(_ isVisible: Bool) { lease?.isVisible = isVisible }

    /// Stops asking for the state; the message and the Space stay for when the bar is back.
    func leave() {
        lease?.release()
        lease = nil
    }

    /// Selects `location` and returns once it was read by a read that started at `time` or later, or now.
    func load(_ location: WorkspaceFileLocation, startedAfter time: TimeInterval? = nil) async {
        select(location)
        await lease?.refresh(startedAfter: time)
    }

    /// Reads the status again after a failed read. The error goes first, so the retry shows.
    @discardableResult
    func retryLoad() -> Task<Void, Never>? {
        guard let location, loadError != nil else { return nil }
        isRetrying = true
        return Task {
            // Not if another Space was chosen in the meantime.
            guard isShowing(location) else { return }
            await lease?.refresh()
            if isShowing(location) { isRetrying = false }
        }
    }

    /// Commits with the typed message or the plan's suggestion, and clears the message on success.
    func commit(_ mode: WorkspaceCommitMode, plan: WorkspaceCommitPlan, finished: @escaping (String?) -> Void) {
        guard canCommit(plan) else { return }
        let text = plan.message(for: mode, typed: message)
        run("Committing…", listingIdentity: plan.locationIdentity, requiresListing: true, onSuccess: { [weak self] in self?.message = "" }, finished: finished) {
            try WorkspaceFiles.commit(message: text, mode: mode, at: $0)
        }
    }

    func perform(_ action: WorkspaceGitSync, finished: @escaping (String?) -> Void) {
        pendingSyncStrategy = nil
        let generation = locationGeneration
        run(action.title + "…", finished: finished) { [weak self] location in
            try WorkspaceFiles.sync(action, at: location) { [weak self] label in
                Task { @MainActor [weak self] in
                    guard let self, self.locationGeneration == generation,
                          ["Sync…", "Pulling…"].contains(self.running ?? "") else { return }
                    self.running = label
                }
            }
        }
    }

    func switchBranch(_ branch: WorkspaceBranch, finished: @escaping (String?) -> Void) {
        run("Switching…", finished: finished) { try WorkspaceFiles.switchBranch(branch, at: $0) }
    }

    func createBranch(_ name: String, finished: @escaping (String?) -> Void) {
        run("Creating Branch…", finished: finished) { try WorkspaceFiles.createBranch(name, at: $0) }
    }

    /// Runs one operation off the main thread, reports its error (nil on success), and reloads.
    private func run(_ label: String, listingIdentity: WorkspaceFileLocation.Identity? = nil, requiresListing: Bool = false, onSuccess: @escaping () -> Void = {}, finished: @escaping (String?) -> Void,
                     _ operation: @escaping @Sendable (WorkspaceFileLocation) throws -> Void) {
        guard running == nil, let location, canMutate(at: location.identity),
              !requiresListing || listingIdentity == location.identity else { return }
        running = label
        let generation = locationGeneration
        Task {
            let (result, ended) = await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
                Optional((Result { try operation(location) }, SystemReviewClock().now))
            } ?? (.failure(CancellationError()), SystemReviewClock().now)
            // The end is of the system's clock, as the store's reads are.
            // Keep all controls disabled until the final status is loaded. Old locations must
            // not clear a new Space's message, present a dialog, or invoke its callbacks.
            if self.locationGeneration == generation {
                running = "Refreshing…"
                await lease?.refresh(startedAfter: ended)
            }
            running = nil
            guard self.locationGeneration == generation else { return }
            switch result {
            case .success:
                onSuccess()
                finished(nil)
            case .failure(let failure):
                if case WorkspaceSyncError.needsStrategy(let target) = failure {
                    pendingSyncStrategy = target
                } else {
                    finished(failure.localizedDescription)
                }
            }
        }
    }
}

/// The branch picker: type to filter the branches, ↑ and ↓ to move, ↩ to switch, or type a new
/// name to create a branch.
struct WorkspaceBranchPickerPanel: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let branches: [WorkspaceBranch]
    let otherWorktrees: [WorkspaceWorktree]
    let remotes: [String]
    let current: String
    /// Whether a branch checked out in another worktree can open it.
    let opensWorktrees: Bool
    let onChoose: (WorkspaceBranchChoice) -> Void
    let onCancel: () -> Void
    @State private var query = ""
    @State private var selection = 0
    /// Built again only when the branches change, and matched again only when the query does.
    @State private var picker: WorkspaceBranchPicker
    @State private var rows: [WorkspaceBranchPickerRow]

    init(branches: [WorkspaceBranch], otherWorktrees: [WorkspaceWorktree], remotes: [String], current: String,
         opensWorktrees: Bool, onChoose: @escaping (WorkspaceBranchChoice) -> Void, onCancel: @escaping () -> Void) {
        self.branches = branches
        self.otherWorktrees = otherWorktrees
        self.remotes = remotes
        self.current = current
        self.opensWorktrees = opensWorktrees
        self.onChoose = onChoose
        self.onCancel = onCancel
        // Filled from the start, so the popover opens at its size instead of growing into it.
        let picker = WorkspaceBranchPicker(branches: branches, otherWorktrees: otherWorktrees, remotes: remotes)
        _picker = State(initialValue: picker)
        _rows = State(initialValue: picker.rows(query: ""))
    }

    private var rowHeight: CGFloat { typography.metric(26) }

    private func rebuild() {
        picker = WorkspaceBranchPicker(branches: branches, otherWorktrees: otherWorktrees, remotes: remotes)
        refresh()
    }

    private func refresh() {
        rows = picker.rows(query: query)
        selection = 0
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: typography.body))
                    .foregroundStyle(theme.accent)
                PickerField(text: $query, placeholder: "Switch branch or type a new name",
                            font: .systemFont(ofSize: typography.body),
                            onMove: { move($0, in: rows) }, onSubmit: { submit(rows) }, onCancel: onCancel)
            }
            .padding(.horizontal, 10)
            .frame(height: typography.metric(32))
            Divider()
            if rows.isEmpty {
                Text(query.isEmpty ? "No branches" : "No matching branches")
                    .font(.system(size: typography.body))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
            } else {
                list(rows)
            }
        }
        .frame(width: 340)
        .onChange(of: query) { _, _ in refresh() }
        .onChange(of: branches) { _, _ in rebuild() }
        .onChange(of: otherWorktrees) { _, _ in rebuild() }
        .onChange(of: remotes) { _, _ in rebuild() }
    }

    private func list(_ rows: [WorkspaceBranchPickerRow]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        rowView(row, selected: index == selection)
                            .pickerRow(selected: index == selection) {
                                selection = index
                                submit(rows)
                            }
                    }
                }
                .padding(4)
            }
            .frame(height: min(CGFloat(rows.count) * rowHeight + 8, 320))
            .onChange(of: selection) { _, index in
                if rows.indices.contains(index) { proxy.scrollTo(rows[index].id) }
            }
        }
    }

    private func rowView(_ row: WorkspaceBranchPickerRow, selected: Bool) -> some View {
        let detail = detail(row)
        return HStack(spacing: 7) {
            Image(systemName: icon(row))
                .font(.system(size: typography.secondary))
                .foregroundStyle(isCurrent(row) ? theme.accent : Color.secondary)
                .frame(width: 14)
            if case .create = row.choice {
                Text("Create branch “\(row.title)”")
                    .font(.system(size: typography.body))
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text(PickerHighlight.text(row.title, from: 0, row.positions, color: theme.accent, size: typography.body))
                    .font(.system(size: typography.body))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .font(.system(size: typography.caption))
                    .dimForeground()
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: rowHeight)
        .background(selected ? theme.rowSelected : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .opacity(isAvailable(row) ? 1 : 0.5)
        .help(help(row))
    }

    private func isCurrent(_ row: WorkspaceBranchPickerRow) -> Bool {
        if case .branch(let branch, _) = row.choice { return branch.isCurrent }
        return false
    }

    private func isAvailable(_ row: WorkspaceBranchPickerRow) -> Bool {
        if case .branch(_, worktree: let tree?) = row.choice { return opensWorktrees && !tree.isPrunable }
        return true
    }

    private func icon(_ row: WorkspaceBranchPickerRow) -> String {
        switch row.choice {
        case .create: return "plus"
        case .branch(let branch, let tree):
            if branch.isCurrent { return "checkmark" }
            if let tree { return tree.isPrunable ? "folder.badge.questionmark" : "folder" }
            return branch.isRemote ? "cloud" : "arrow.triangle.branch"
        }
    }

    private func detail(_ row: WorkspaceBranchPickerRow) -> String? {
        switch row.choice {
        case .create: return "from \(current)"
        case .branch(let branch, let tree):
            if branch.isCurrent { return "current" }
            if let tree { return tree.isPrunable ? "deleted worktree" : (tree.path as NSString).lastPathComponent }
            return branch.isRemote ? "remote" : nil
        }
    }

    private func help(_ row: WorkspaceBranchPickerRow) -> String {
        switch row.choice {
        case .create(let name): return "Create \(name) from \(current) and switch to it, keeping uncommitted changes"
        case .branch(let branch, let tree):
            if branch.isCurrent { return "The current branch" }
            if let tree {
                if tree.isPrunable {
                    return "Checked out in \(tree.path), which was deleted; run git worktree prune to free the branch"
                }
                return opensWorktrees ? "Checked out in \(tree.path); choose it to open that worktree's Space"
                                      : "Checked out in \(tree.path), so Git cannot switch to it here"
            }
            if branch.isRemote { return "Create a local branch tracking \(branch.name) and switch to it" }
            return "Switch to \(branch.name)"
        }
    }

    private func move(_ delta: Int, in rows: [WorkspaceBranchPickerRow]) {
        guard !rows.isEmpty else { return }
        selection = ((selection + delta) % rows.count + rows.count) % rows.count
    }

    private func submit(_ rows: [WorkspaceBranchPickerRow]) {
        guard rows.indices.contains(selection), isAvailable(rows[selection]) else { return }
        onChoose(rows[selection].choice)
    }
}
