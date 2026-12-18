import AppKit
import SwiftUI

/// The Review Changes surface of one worktree (epic #385, issue #390): what it reads, how it refreshes and what
/// it keeps. The view below shows it; the pure parts are `ReviewState`, `ReviewViewedStore` and the others.
@MainActor
final class ReviewSession: ObservableObject {
    static let viewedStorageKey = "ReviewViewedStore"
    /// How many patches one read asks for.
    private static let patchBatch = 20

    /// The worktree root, with `path` `.` in the document.
    let location: WorkspaceFileLocation
    /// The crew role's base branch for the Branch scope, when this worktree is a role's.
    let crewBase: String?
    let live: ReviewLiveUpdates

    @Published private(set) var scope = ReviewScope.unstaged
    @Published private(set) var state = ReviewState()
    @Published private(set) var isLoading = true
    @Published private(set) var error: String?
    @Published private(set) var viewed: ReviewViewedStore
    @Published private(set) var diff = ParsedDiff("")
    @Published private(set) var diffIdentity = 0
    @Published private(set) var decorations = DiffRowDecorations.none
    @Published private(set) var collapsed: Set<DiffFileKey> = []
    @Published var options = DiffOptions() { didSet { if options != oldValue { optionsChanged() } } }

    let controller = DiffTableController()
    private var patches: [String: String] = [:]
    private var stagedPatches: [String: String] = [:]
    private var cache = ReviewHashCache()
    private var revision = "HEAD"
    private var head = "HEAD"
    private var visiblePaths: Set<String> = []
    private var generation = 0
    private var refreshing = false
    private var again: (manual: Bool, paths: [String]?)?
    private var lastSignature: String?
    private var hasOpened = false

    init(location: WorkspaceFileLocation, crewBase: String? = nil) {
        self.location = location
        self.crewBase = crewBase
        live = ReviewLiveUpdates(location: location)
        viewed = UserDefaults.standard.data(forKey: Self.viewedStorageKey)
            .flatMap { try? JSONDecoder().decode(ReviewViewedStore.self, from: $0) } ?? ReviewViewedStore()
        live.onChange = { [weak self] paths in self?.refresh(manual: false, paths: paths) }
        live.onPoll = { [weak self] in await self?.pollOnce() ?? false }
    }

    var root: String { location.root }
    var summary: (viewed: Int, total: Int) { state.viewedSummary(viewed, root: root) }
    /// Whether a refresh of the list would change what is shown.
    var isEmpty: Bool { state.activeFiles.isEmpty }
    var branchNote: String? { scope == .branch && revision.isEmpty ? ReviewBranchBase.noBase : nil }

    // MARK: Opening and scope

    func open() {
        guard !hasOpened else { return }
        hasOpened = true
        live.start()
        Task { await reload(initial: true, manual: true, paths: nil) }
    }

    func close() {
        live.stop()
        generation += 1
    }

    func select(_ next: ReviewScope) {
        guard next != scope else { return }
        scope = next
        resetForScope()
        Task { await reload(initial: false, manual: true, paths: nil) }
    }

    private func resetForScope() {
        generation += 1
        state = ReviewState()
        patches = [:]
        stagedPatches = [:]
        lastSignature = nil
        rebuild()
    }

    private func optionsChanged() {
        generation += 1
        patches = [:]
        stagedPatches = [:]
        state.resetLoads()
        rebuild()
        loadPatches()
    }

    func refresh(manual: Bool, paths: [String]? = nil) {
        if refreshing {
            // One more read afterwards covers what changed during this one.
            again = (manual || again?.manual == true, paths == nil || again?.paths == nil ? nil : (again?.paths ?? []) + (paths ?? []))
            return
        }
        Task { await reload(initial: false, manual: manual, paths: paths) }
    }

    // MARK: Reads

    private struct Read: Sendable {
        var head: String
        var revision: String
        var listing: WorkspaceFiles.ReviewListing
    }

    private func read(scope: ReviewScope, cache: ReviewHashCache) async -> Result<Read, Error> {
        let (location, crewBase) = (location, crewBase)
        return await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            Result { () throws -> Read in
                let head = try WorkspaceFiles.reviewHead(at: location)
                var revision = head
                if scope == .branch {
                    switch WorkspaceFiles.reviewBranchBase(crewBase: crewBase, at: location) {
                    case .base(let name): revision = try WorkspaceFiles.reviewMergeBase(of: name, at: location)
                    case .unavailable(let message): throw WorkspaceFileError.message(message)
                    }
                }
                let listing = try WorkspaceFiles.reviewListing(scope: scope, revision: revision, head: head, cache: cache, at: location)
                return Read(head: head, revision: revision, listing: listing)
            }
        }
    }

    private func reload(initial: Bool, manual: Bool, paths: [String]?) async {
        refreshing = true
        defer {
            refreshing = false
            if let next = again {
                again = nil
                Task { await reload(initial: false, manual: next.manual, paths: next.paths) }
            }
        }
        let token = generation
        if paths == nil { cache.invalidateAll() } else if let paths { cache.invalidate(paths) }
        var chosen = scope
        var result = await read(scope: chosen, cache: cache)
        // A tab opens on the first scope that has changes.
        if initial, case .success(let first) = result, first.listing.entries.isEmpty {
            if case .success(let staged) = await read(scope: .staged, cache: cache), !staged.listing.entries.isEmpty {
                chosen = .staged
                result = .success(staged)
            }
        }
        guard token == generation else { return }
        if chosen != scope {
            scope = chosen
            resetForScope()
        }
        isLoading = false
        switch result {
        case .failure(let failure):
            error = (failure as? LocalizedError)?.errorDescription ?? failure.localizedDescription
            revision = chosen == .branch ? "" : revision
        case .success(let read):
            error = nil
            head = read.head
            revision = read.revision
            cache = read.listing.cache
            let outcome = state.apply(read.listing.entries, manual: manual)
            for path in outcome.invalidated + outcome.gone { patches[path] = nil; stagedPatches[path] = nil }
            viewed.prune(root: root, keeping: state.viewedKeys(root: root))
            saveViewed()
            rebuild()
            loadPatches()
        }
        live.didRefresh()
    }

    private func pollOnce() async -> Bool {
        let (location, scope, revision) = (location, scope, revision)
        let signature = (try? await WorkspaceFiles.blocking(at: location, priority: .utility) {
            try? WorkspaceFiles.reviewSignature(scope: scope, revision: revision, at: location)
        }) ?? nil
        guard let signature, !signature.isEmpty else { return false }
        let changed = lastSignature.map { $0 != signature } ?? false
        lastSignature = signature
        if changed { refresh(manual: false, paths: nil) }
        return changed
    }

    // MARK: Patches

    func visibleFilesChanged(_ keys: Set<DiffFileKey>) {
        updateVisible(Set(keys.compactMap { key in (key.new ?? key.old).map { String(decoding: $0, as: UTF8.self) } }))
    }

    private func updateVisible(_ paths: Set<String>) {
        guard paths != visiblePaths else { return }
        visiblePaths = paths
        loadPatches()
    }

    private func loadPatches() {
        let paths = Array(state.needingPatch(visible: visiblePaths).prefix(Self.patchBatch))
        guard !paths.isEmpty else { return }
        state.begin(paths)
        let files = paths.compactMap(state.entry)
        let (location, scope, revision, options) = (location, scope, revision, options)
        let token = generation
        Task {
            let staged = scope == .all ? files.filter { $0.indexStatus != " " && $0.indexStatus != "?" } : []
            let results = (try? await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
                (try? WorkspaceFiles.reviewPatches(files, scope: scope, revision: revision, options: options, at: location),
                 staged.isEmpty ? [:] : ((try? WorkspaceFiles.reviewPatches(staged, scope: .staged, revision: "HEAD", options: options,
                                                                              at: location)) ?? [:]))
            }) ?? (nil, [:])
            guard token == generation else { return }
            let (read, stagedRead) = results
            for path in paths {
                switch read?[path] {
                case .success(let text)?:
                    patches[path] = text
                    if ReviewReadParsing.isLFSPointer(text) { state.markKind(.lfsPointer, of: path) }
                    if case .success(let stagedText)? = stagedRead[path] { stagedPatches[path] = stagedText }
                    state.finish(path, error: nil)
                case .failure(let failure)?:
                    let message = (failure as? LocalizedError)?.errorDescription ?? failure.localizedDescription
                    if message.contains("too large") { state.markKind(.tooLarge, of: path); state.finish(path, error: nil) } else {
                        state.finish(path, error: message)
                    }
                case nil:
                    state.finish(path, error: "Could not read this file's changes")
                }
            }
            rebuild()
            loadPatches()
        }
    }

    // MARK: The diff shown

    /// The patches of the files in order, with a header-only stand-in for a file whose patch is not read (yet).
    private func rebuild() {
        var text = ""
        for file in state.files {
            if state.struckOut.contains(file.path) || !file.kind.hasHunks {
                text += Self.placeholder(file)
            } else if let patch = patches[file.path] {
                text += patch.hasSuffix("\n") || patch.isEmpty ? patch : patch + "\n"
                if patch.isEmpty { text += Self.placeholder(file) }
            } else {
                text += Self.placeholder(file)
            }
        }
        let parsed = ParsedDiff(text)
        var decorations = DiffRowDecorations.none
        let entries = Dictionary(state.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        for file in parsed.files {
            guard let entry = entries[file.path] else { continue }
            var decoration = DiffFileDecoration()
            decoration.struckOut = state.struckOut.contains(entry.path)
            decoration.viewed = entry.viewedKey(root: root).map(viewed.isViewed) ?? false
            if !entry.kind.hasHunks { decoration.banner = entry.kind.banner() }
            if case .failed(let message) = state.load(entry.path) { decoration.banner = "Could not read: \(message)" }
            decorations.files[file.key] = decoration
            if scope == .all, let stagedText = stagedPatches[entry.path] {
                let staged = ParsedDiff(stagedText).files.first
                for hunk in file.hunks {
                    let match = ReviewStagedMatch.state(of: hunk, in: staged)
                    if match != .none { decorations.hunks[hunk.id] = DiffHunkDecoration(staged: match) }
                }
            }
        }
        diff = parsed
        self.decorations = decorations
        diffIdentity &+= 1
        DispatchQueue.main.async { [weak self] in self?.applyPendingReveal() }
    }

    private static func placeholder(_ file: ReviewFileEntry) -> String {
        let old = file.originalPath ?? file.path
        var text = "diff --git a/\(old) b/\(file.path)\n"
        if let original = file.originalPath, original != file.path {
            text += "rename from \(original)\nrename to \(file.path)\n"
        }
        return text
    }

    func setCollapsed(_ keys: Set<DiffFileKey>) { collapsed = keys }

    // MARK: Viewed

    private func saveViewed() {
        if let data = try? JSONEncoder().encode(viewed) { UserDefaults.standard.set(data, forKey: Self.viewedStorageKey) }
    }

    func isViewed(_ path: String) -> Bool {
        state.entry(path)?.viewedKey(root: root).map(viewed.isViewed) ?? false
    }

    func toggleViewed(_ path: String) {
        guard let key = state.entry(path)?.viewedKey(root: root) else { return }
        _ = viewed.toggle(key)
        saveViewed()
        rebuild()
    }

    func markViewedAndGoToNext(from path: String?) {
        if let path, let key = state.entry(path)?.viewedKey(root: root) { viewed.mark(key); saveViewed(); rebuild() }
        if let next = state.file(after: path) { reveal(next) }
    }

    /// The file of the selected line, else the one the list selected last.
    var selectedPath: String? {
        controller.selection.head.flatMap { id in diff.files.first { $0.key == id.file }?.path } ?? lastRevealed
    }

    private var lastRevealed: String?
    private var pendingReveal: (path: String, line: Int)?

    /// Scrolls to the hunk that holds `line` of `path` once its patch is shown (an editor's ⌥-click).
    func requestReveal(path: String, line: Int) {
        pendingReveal = (path, line)
        applyPendingReveal()
    }

    private func applyPendingReveal() {
        guard let (path, line) = pendingReveal, let file = diff.files.first(where: { $0.path == path }) else { return }
        updateVisible(visiblePaths.union([path]))
        guard let hunk = file.hunks.first(where: { $0.newFirst <= line && line < max($0.newNext, $0.newFirst + 1) }) else {
            // Loaded and without that line, or not loaded yet: the header stands in until the patch arrives.
            if state.load(path) == .loaded { pendingReveal = nil }
            reveal(path)
            return
        }
        pendingReveal = nil
        controller.scroll(to: DiffRowID(file: file.key, kind: .hunkHeader, hunk: hunk.id), align: .top)
    }

    func reveal(_ path: String) {
        lastRevealed = path
        guard let file = diff.files.first(where: { $0.path == path }) else { return }
        controller.scroll(to: DiffRowID(file: file.key, kind: .fileHeader, hunk: nil), align: .top)
    }

    // MARK: Sides

    /// The whole files around a patch, for the table's context expansion and syntax colours.
    var sideProvider: DiffSideProvider {
        let (location, scope, revision, state) = (location, scope, revision, state)
        return { file in
            guard let entry = state.entry(file.path) else { return nil }
            return try? await WorkspaceFiles.blocking(at: location, priority: .utility) { () -> DiffFileSides in
                let sides: (old: String?, new: String?)
                switch scope {
                case .branch:
                    sides = (WorkspaceFiles.blob("\(revision):./\(entry.originalPath ?? entry.path)", at: location),
                             (try? WorkspaceFiles.read(entry.path, at: location))?.text)
                case .unstaged: sides = WorkspaceFiles.diffSides(entry.path, originalPath: nil, commit: nil, scope: .unstaged, at: location)
                case .staged: sides = WorkspaceFiles.diffSides(entry.path, originalPath: entry.originalPath, commit: nil, scope: .staged, at: location)
                case .all: sides = WorkspaceFiles.diffSides(entry.path, originalPath: entry.originalPath, commit: nil, scope: .all, at: location)
                }
                return DiffFileSides(old: sides.old, new: sides.new, detected: nil)
            }
        }
    }
}

/// The sessions of a window's review tabs, by worktree, and what the opening commands learned for them.
@MainActor
final class ReviewSessions {
    private var sessions: [String: ReviewSession] = [:]
    /// The crew base branch of a worktree that is a role's, by path.
    var crewBases: [String: String] = [:]

    func session(for location: WorkspaceFileLocation) -> ReviewSession {
        if let existing = sessions[location.identity] { return existing }
        let session = ReviewSession(location: location, crewBase: crewBases[ReviewWorktrees.normalized(location.root)])
        sessions[location.identity] = session
        return session
    }

    func close(_ location: WorkspaceFileLocation) {
        sessions.removeValue(forKey: location.identity)?.close()
    }
}

/// The view of a review tab: a header with the worktree and scope, the file list and the diff.
struct ReviewSurfaceView: View {
    @ObservedObject var session: ReviewSession
    let worktrees: [ReviewWorktreeEntry]
    var onSwitchWorktree: (String) -> Void = { _ in }
    var onOpenFile: (String) -> Void = { _ in }
    var isFocused = true
    var commandTarget: ReviewCommandTarget?
    @AppStorage(DiffDisplayMode.storageKey) private var mode = DiffDisplayMode.unified
    @AppStorage(EditorLineWrapping.storageKey) private var wraps = false
    @State private var commandToken = UUID()
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    @Environment(\.controlActiveState) private var controlActive

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                ReviewFileList(session: session, onOpenFile: onOpenFile).frame(width: 240)
                Divider()
                content
            }
        }
        .background(theme.contentBackground)
        .onAppear {
            session.open()
            session.live.isVisible = true
            session.live.windowIsActive = controlActive != .inactive
            register()
        }
        .onDisappear {
            session.live.isVisible = false
            commandTarget?.unregister(commandToken)
        }
        .onChange(of: controlActive) { _, state in session.live.windowIsActive = state != .inactive }
        .onChange(of: session.state) { _, _ in register() }
        .accessibilityIdentifier("review-surface")
    }

    private var header: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(worktrees) { worktree in
                    Button { onSwitchWorktree(worktree.path) } label: {
                        Text([worktree.label, worktree.branch, worktree.agentStatus].compactMap { $0 }.joined(separator: " · "))
                    }
                }
            } label: {
                Label(worktrees.first { $0.path == ReviewWorktrees.normalized(session.root) }?.label
                      ?? (session.root as NSString).lastPathComponent, systemImage: "arrow.triangle.branch")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .disabled(worktrees.count < 2)
            Picker("Scope", selection: Binding(get: { session.scope }, set: { session.select($0) })) {
                ForEach(ReviewScope.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            Spacer()
            let summary = session.summary
            if summary.total > 0 {
                Text("\(summary.viewed) of \(summary.total) viewed").foregroundStyle(.secondary)
                    .accessibilityIdentifier("review-viewed-counter")
            }
            Toggle(isOn: Binding(get: { session.options.ignoresWhitespace }, set: { session.options.ignoresWhitespace = $0 })) {
                Image(systemName: "space")
            }
            .toggleStyle(.button).help("Ignore whitespace")
            Picker("Layout", selection: $mode) {
                ForEach(DiffDisplayMode.allCases) { Image(systemName: $0.icon).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            Button { session.refresh(manual: true) } label: { Image(systemName: "arrow.clockwise") }
                .help("Refresh Review").buttonStyle(.borderless)
        }
        .font(.system(size: typography.body))
        .padding(.horizontal, 10).frame(height: typography.metric(34))
    }

    @ViewBuilder private var content: some View {
        if let error = session.error {
            ContentUnavailableView("Could not read changes", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if session.isLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.state.files.isEmpty {
            ContentUnavailableView(emptyTitle, systemImage: "checkmark.circle", description: Text(emptyDetail))
        } else {
            DiffTableHost(identity: session.diffIdentity, diff: session.diff, mode: mode, wraps: wraps || mode == .split,
                          inputs: DiffRowInputs(options: session.options, decorations: session.decorations, collapsedFiles: session.collapsed),
                          controller: session.controller, sideProvider: session.sideProvider,
                          onVisibleFiles: { session.visibleFilesChanged($0) },
                          onCollapsedFiles: { session.setCollapsed($0) })
        }
    }

    private var emptyTitle: String {
        switch session.scope {
        case .unstaged: "No unstaged changes"
        case .staged: "Nothing staged"
        case .all: "No changes"
        case .branch: "No changes since the branch point"
        }
    }

    private var emptyDetail: String { session.scope == .unstaged ? "The working tree matches the index." : "" }

    // MARK: Commands

    private func isAvailable(_ command: ReviewCommand) -> Bool {
        switch command {
        case .scopeUnstaged, .scopeStaged, .scopeAll, .scopeBranch, .refresh, .toggleSplit, .toggleWrap, .ignoreWhitespace: true
        case .nextFile, .previousFile, .nextChange, .previousChange, .markViewedAndNextFile: !session.state.files.isEmpty
        default: false
        }
    }

    private func register() {
        guard isFocused else { return }
        commandTarget?.register(commandToken, available: { isAvailable($0) }) { command in
            switch command {
            case .scopeUnstaged: session.select(.unstaged)
            case .scopeStaged: session.select(.staged)
            case .scopeAll: session.select(.all)
            case .scopeBranch: session.select(.branch)
            case .refresh: session.refresh(manual: true)
            case .toggleSplit: mode = mode == .split ? .unified : .split
            case .toggleWrap: wraps.toggle()
            case .ignoreWhitespace: session.options.ignoresWhitespace.toggle()
            case .nextFile: session.controller.nextFile()
            case .previousFile: session.controller.previousFile()
            case .nextChange: session.controller.nextHunk()
            case .previousChange: session.controller.previousHunk()
            case .markViewedAndNextFile: session.markViewedAndGoToNext(from: session.selectedPath)
            default: break
            }
        }
    }
}

/// A review tab: the surface of one worktree, with the worktrees it can switch to.
struct ReviewTab: View {
    let session: ReviewSession
    let space: WorkspaceFileLocation?
    let panes: [ReviewWorktrees.Pane]
    var focused = true
    var commandTarget: ReviewCommandTarget?
    var onOpenWorktree: (String) -> Void = { _ in }
    var onOpenFile: (String) -> Void = { _ in }
    @State private var worktrees: [ReviewWorktreeEntry] = []

    var body: some View {
        ReviewSurfaceView(session: session, worktrees: worktrees, onSwitchWorktree: onOpenWorktree, onOpenFile: onOpenFile,
                          isFocused: focused, commandTarget: commandTarget)
            .task(id: space?.identity) {
                guard let space else { return }
                worktrees = await ContentCommands.reviewWorktreeEntries(at: space, panes: panes).0
            }
    }
}
