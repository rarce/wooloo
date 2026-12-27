import AppKit
import Combine
import SwiftUI

/// The Review Changes surface of one worktree (epic #385, issue #390): what it reads, how it refreshes and what
/// it keeps. The view below shows it; the pure parts are `ReviewState`, `ReviewViewedStore` and the others.
@MainActor
final class ReviewSession: ObservableObject {
    /// How many patches one read asks for.
    static let patchBatch = 20

    /// The worktree root, with `path` `.` in the document.
    let location: WorkspaceFileLocation
    /// The Space's own checkout, where a crew's manifest is, for the Branch scope's base. Nil when there is none to read.
    let spaceRoot: String?
    /// A base branch to use in place of the crew's (tests).
    let crewBase: String?
    let live: ReviewLiveUpdates
    /// The viewed marks of this worktree, shared with every other review and editor of it in the process (#450).
    let marks: ReviewViewedMarks
    private var marksObservation: ReviewViewedObservation?

    @Published private(set) var scope = ReviewScope.unstaged
    /// What the Branch scope compares with, once a read has looked (on open, on a manual refresh and when Branch is read).
    @Published private(set) var branchBase: ReviewBranchBase?
    @Published private(set) var state = ReviewState()
    @Published private(set) var isLoading = true
    @Published private(set) var error: String?
    var viewed: ReviewViewedStore { marks.store }
    /// The viewed file could not be read (anything but "not there"): marks are not saved until it can.
    var viewedLoadFailed: Bool { marks.loadFailed }
    @Published private(set) var diff = ParsedDiff("")
    /// Changes only for another diff: a scope change. A refresh or a lazy load changes `diffRevision`, and a viewed
    /// mark `inputsRevision`, so the table keeps its revealed gaps and sides (design 5).
    @Published private(set) var diffIdentity = 0
    @Published private(set) var diffRevision = 0
    @Published private(set) var inputsRevision = 0
    @Published private(set) var decorations = DiffRowDecorations.none
    @Published private(set) var collapsed: Set<DiffFileKey> = []
    /// Where the reader is (#417 N5): the selection's file and change, else those of the row at the top of the diff.
    @Published private(set) var position: ReviewPosition?
    /// Only the files not marked viewed are listed and shown (#417 F9). Not persisted: a review opens with every file.
    @Published private(set) var showsOnlyNotViewed = false
    /// The file and hunk at the top of the table, as it last said.
    private var topRow: (file: DiffFileKey, hunk: DiffHunkID?)?
    /// What the patches are read with. Changing it reads every patch again; a patch read with whitespace ignored
    /// carries the mark that turns the hunk and line actions off.
    @Published private(set) var options = DiffOptions()
    /// What `-w` hides in the files of this scope; empty while whitespace is not ignored.
    @Published private(set) var whitespace = WhitespaceOnlyChanges()

    // Notes to the agent (issue #393): the worktree's inbox, shared by every window's session of it, and what the
    // views and `ReviewNoteTray.swift` do with them.
    let notes: ReviewNoteInbox
    /// A note being written, or nil; and why the last attempt to add it was refused.
    @Published var composer: ReviewNoteDraft?
    @Published var composerError: String?
    @Published var notesShown = false
    /// The notes tray is to be shown as soon as this review's surface is: set by the editor's count of waiting notes
    /// (#448), which opens a review that may not be on screen yet. The surface clears it when it honours it.
    @Published var showsNotesOnAppear = false
    /// What the diff shown says about each note of this scope; empty while whitespace is ignored.
    @Published var noteResolutions: [UUID: ReviewNoteResolution] = [:]
    /// Where the Space's folder is in its repository, once git has said (it is read when the review opens, and
    /// again by whatever needs it while it is unknown). Review lists paths from the repository top; the watcher, the
    /// editor tabs and the file reads name them from the Space's folder: this converts (`ReviewRepositoryPaths`).
    @Published private(set) var repository: ReviewRepositoryPaths?
    /// How the place is looked up (tests: a lookup that fails, as an SSH connection that dropped does).
    var repositoryLookup: @Sendable (WorkspaceFileLocation) -> ReviewRepositoryPaths? = { WorkspaceFiles.reviewRepository(of: $0) }
    @Published var noteTarget: ReviewNoteTargets.Choice?
    @Published var noteCandidates: [ReviewNoteTargets.Choice] = []
    /// The agent the person picked for the next send; the rules choose again when it is nil.
    @Published var chosenPane: String?
    /// What the last send or copy said, until the next one.
    @Published var noteStatus: String?
    /// What the window gives the notes: set by the review tab.
    var noteContext: ReviewNoteSendContext? {
        didSet {
            cachedNoteInputs = nil
            // Another connection or Space: its panes are others, whatever their ids.
            if oldValue?.identity != noteContext?.identity { shownNoteAgents.forget() }
        }
    }
    /// The agents that were shown as the target, which a refresh does not replace (`sendNotes`).
    var shownNoteAgents = ReviewNoteTargets.Shown()
    /// The inputs of the last full look at the window, which cheap refreshes update in place.
    var cachedNoteInputs: ReviewNoteTargets.Inputs?
    private var noteSubscription: AnyCancellable?
    /// The text of the files that have notes on the file (#447), by content hash; see `ReviewSession+WorkTreeNotes.swift`.
    var workTreeFiles = ReviewWorkTreeFiles()
    /// The work-tree hashes of noted files the last read did not list (no change in the scope).
    var workTreeExtraHashes: [String: String] = [:]
    /// Counts the reads of those files: a result older than the newest call is dropped.
    var workTreeEpoch = 0

    let controller = DiffTableController()
    /// Find in Review (#394); see ReviewSession+Find.swift.
    @Published var find = ReviewFindState()
    /// Raised by ⌘F, so the bar takes the cursor again.
    @Published var findFocusRequest = 0
    /// Changes when Find opens or closes, so a batch it queued knows it was cancelled.
    var findGeneration = 0
    // The actions (issue #392); see ReviewSession+Actions.swift.
    /// An action is running: every action is unavailable meanwhile.
    @Published var isActing = false { didSet { if isActing != oldValue { actionsChanged() } } }
    /// The last refusal or status worth saying, in the strip over the diff until `refusalLifetime` has passed or the
    /// next message replaces it (#417 N16).
    @Published var actionMessage: String? {
        // One message at a time, the newest: a refusal replaces a result shown before it.
        didSet {
            guard let actionMessage else { return }
            resultMessage = nil
            resultCounter += 1
            actionMessageID = resultCounter
            messageIsDue = false
            expire(resultCounter, after: refusalLifetime)
        }
    }
    /// What the last stage, unstage, discard, undo or redo did, with Undo, for a few seconds (#416).
    @Published var resultMessage: ReviewResultMessage? { didSet { messageIsDue = false } }
    /// How long a result stays in the strip.
    var resultLifetime: Duration = .seconds(6)
    /// How long a refusal stays: longer than a result, since it says what to do next.
    var refusalLifetime: Duration = .seconds(10)
    /// Numbers every message, results and refusals alike, so only the shown message's own timer ends it.
    var resultCounter = 0
    /// The number of the refusal in `actionMessage`.
    var actionMessageID = 0
    /// The number of the message the strip shows, if any.
    var shownMessageID: Int? { resultMessage?.id ?? (actionMessage == nil ? nil : actionMessageID) }
    /// The pointer is over the strip or its button has the keyboard: the message stays, so its Undo is not taken away
    /// from a person who is reaching for it (WCAG 2.2.1). Reported by the view.
    var isStripHeld = false {
        didSet {
            guard isStripHeld != oldValue else { return }
            // Holding again cancels a grace under way; letting go starts a new one only for a message whose time passed.
            graceToken += 1
            if !isStripHeld, messageIsDue, let id = shownMessageID { endAfterGrace(of: id) }
        }
    }
    /// How long a message that was due while held stays once let go, so a person who moved off the button to read does
    /// not lose it under their hand. A newer message ends it sooner; holding the strip again keeps it.
    var resultGrace: Duration = .milliseconds(1500)
    /// The shown message's time has passed while it was held.
    var messageIsDue = false
    /// Bumped by every hold and release: a grace ends the message only if nothing held or released the strip since it
    /// began, so letting go twice never leaves an earlier grace to cut the later one short (#417).
    var graceToken = 0
    /// Whether VoiceOver is running: then a result stays until the next message or action, whatever the time. A test replaces it.
    var isVoiceOverEnabled: () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
    @Published var discardPrompt: ReviewDiscardPrompt? {
        // Cancelled, or confirmed (which has taken its target already): nothing waits to go on.
        didSet { if discardPrompt == nil { pendingNextCandidate = nil } }
    }
    /// The review's own undo stack, answered to the Edit menu while the table has focus.
    let undoManager = ReviewUndoManager()
    /// Editor tabs with unsaved changes in this worktree (a discard of those files is refused).
    var unsavedPaths: Set<String> = []
    /// Files an action wrote, so the window can reload clean editor tabs of them.
    var didChangeFiles: ([ReviewChangedFile]) -> Void = { _ in }
    /// Paths a read has not caught up with: named by an event since a read began, or by the read under way.
    /// A patch on screen for one of them may be out of date, so its actions wait (design 1).
    private var pendingStale = ReviewStaleness()
    private var readingStale = ReviewStaleness()
    func isStale(_ path: String) -> Bool { pendingStale.contains(path) || readingStale.contains(path) }
    var actionsCache: (key: ReviewActionsKey, actions: ReviewActions)?
    // The keyboard (issue #394); see ReviewSession+Keyboard.swift.
    /// The diff table is the first responder of its key window.
    var tableHasKeyboard = false
    /// The keyed commands that apply now, recomputed when the keyboard, the selection or the diff changes.
    var keyedCommands: Set<ReviewCommand> = []
    /// Stage File, Unstage File and Discard File Changes: no key, so they apply while the review is focused, on the
    /// file of the selection's head.
    var fileCommands: Set<ReviewCommand> = []
    var onKeyedCommandsChanged: () -> Void = {}
    /// Where "and Go to Next" goes once the touched file's patch has loaded.
    /// The target of an "and Go to Next" that has not started writing yet (a discard that asks first); `beginPendingNext`
    /// makes it the pending one when the write starts, so a cancelled sheet moves nothing.
    var pendingNextCandidate: ReviewPendingNext?
    var pendingNext: (next: ReviewPendingNext, scope: ReviewScope, deadline: ContinuousClock.Instant)?
    var clock: () -> ContinuousClock.Instant = { .now }
    /// What the last action did, for VoiceOver.
    var pendingAnnouncement: String?
    /// Where announcements go; nil posts them to VoiceOver. A test replaces it to hear what a session says.
    var announcer: ((String) -> Void)?
    var openFileAtLine: (String, Int) -> Void = { _, _ in }
    private var patches: [String: String] = [:]
    private var stagedPatches: [String: String] = [:]
    private var composedText = ""
    private var cache = ReviewHashCache()
    private var revision = "HEAD"
    private var head = "HEAD"
    private(set) var visiblePaths: Set<String> = []
    private var generation = 0
    /// A read is running or about to: set before its task is created, so two requests never start two reads.
    private var reading = false
    private var queued: Request?
    private var lastSignature: String?
    private var hasOpened = false

    /// What asks for a read. Requests that arrive during one are merged into a single read after it.
    private struct Request {
        var initial = false
        var manual = false
        /// The read answers the session's own action or undo step: its end clears `isActing`, and it is not "stale".
        var releasesBusy = false
        /// The paths the events named; nil means every path may have changed.
        var paths: [String]?

        mutating func merge(_ other: Request) {
            initial = initial || other.initial
            manual = manual || other.manual
            releasesBusy = releasesBusy || other.releasesBusy
            if let mine = paths, let theirs = other.paths { paths = Array(Set(mine).union(theirs)) } else { paths = nil }
        }
    }

    init(location: WorkspaceFileLocation, spaceRoot: String? = nil, crewBase: String? = nil,
         viewedFile: ReviewViewedFile = .standard, notesFile: ReviewNotesFile = .standard,
         inboxes: ReviewNoteInboxes = .shared, viewedBoard: ReviewViewedBoard = .shared) {
        self.location = location
        self.spaceRoot = spaceRoot
        self.crewBase = crewBase
        live = ReviewLiveUpdates(location: location)
        // An unreadable file is not "no marks": marks made now are kept in memory and saved once the file can be read.
        marks = viewedBoard.marks(root: location.root, file: viewedFile)
        notes = inboxes.inbox(context: location.machine?.contextID(session: location.session),
                              root: ReviewWorktrees.normalized(location.root), file: notesFile)
        noteSubscription = notes.$list.sink { [weak self] list in
            self?.refreshNoteResolutions(list.notes)
            self?.refreshWorkTreeFiles(for: list.notes, afterRead: false)
            // `$list` fires before the list is set: the marks are made again once it is.
            Task { @MainActor [weak self] in self?.refreshDecorations() }
        }
        // A mark made elsewhere (another review, an editor) shows here at once; one made here is drawn by its own path.
        marksObservation = marks.observe { [weak self] origin in
            guard let self else { return }
            objectWillChange.send()
            if origin !== self { viewedMarksChangedElsewhere() }
        }
        live.onChange = { [weak self] paths in
            guard let self else { return }
            self.submit(Request(paths: self.listedPaths(fromSpace: paths)))
        }
        live.onPoll = { [weak self] in await self?.pollOnce() ?? false }
        configureUndo()
        configureKeyboard()
    }

    /// Something the table's buttons depend on changed: the rows are configured again.
    func actionsChanged() {
        inputsRevision &+= 1
        keyedCommandsMayHaveChanged()
    }

    var root: String { location.root }
    var summary: (viewed: Int, total: Int) { state.viewedSummary(viewed, root: root) }
    /// Whether a refresh of the list would change what is shown.
    var isEmpty: Bool { state.activeFiles.isEmpty }
    /// Why Branch cannot be chosen: its base is not there. Nil while the base is not known yet or exists.
    var branchNote: String? {
        if case .unavailable(let reason)? = branchBase { reason } else { nil }
    }

    // MARK: Opening and scope

    func open() {
        guard !hasOpened else { return }
        hasOpened = true
        marks.reloadForOpen(from: self)
        live.start()
        Task { _ = await repositoryPaths() }
        submit(Request(initial: true, manual: true))
    }

    func close() {
        live.stop()
        generation += 1
    }

    func select(_ next: ReviewScope) {
        guard next != scope else { return }
        // No base: Branch says why and nothing changes, whatever control asked (the picker may still let a click through).
        if next == .branch, let reason = branchNote {
            actionMessage = reason
            return
        }
        resultMessage = nil
        scope = next
        resetForScope()
        // The read under way, if any, is of the old scope: it is dropped when it ends, and this one follows it.
        submit(Request(manual: true))
    }

    /// A scope the person chose, or the first read falling through to another one. A reveal belongs to the scope it
    /// was asked in, so the person's switch drops it; the first read's own fallback keeps it (#415).
    private func resetForScope(keepingReveal: Bool = false) {
        if !keepingReveal { pendingReveal = nil }
        generation += 1
        pendingStale = ReviewStaleness()
        readingStale = ReviewStaleness()
        state = ReviewState()
        patches = [:]
        stagedPatches = [:]
        collapsed = []
        lastSignature = nil
        whitespace = WhitespaceOnlyChanges()
        rebuild(newIdentity: true)
    }

    func refresh(manual: Bool, paths: [String]? = nil) { submit(Request(manual: manual, paths: paths)) }

    /// Callers of `readForEditor` waiting for the reads to end.
    /// With the number of reads begun when each came: it is resumed by the end of a read that began after it, not by a
    /// quiet queue, which a review that keeps reading (an agent writing all the time) never reaches.
    private var readWaiters: [(after: Int, waiter: CheckedContinuation<Void, Never>)] = []

    /// One read of the list that returns when it has landed, for the editor's ⌥⌘V when no review of this worktree is on
    /// screen to keep the list current (#481 N11). It starts no watcher and no poll: those belong to a review that is shown.
    /// A session that was never opened reads as a review opened now would (the first scope that has changes).
    func readForEditor() async {
        let first = !hasOpened
        if first { marks.reloadForOpen(from: self) }
        await withCheckedContinuation { waiter in
            readWaiters.append((readsStarted, waiter))
            submit(Request(initial: first, manual: true))
        }
    }

    private func resumeReadWaiters() {
        let ready = readWaiters.filter { $0.after < readsStarted }
        readWaiters.removeAll { $0.after < readsStarted }
        for entry in ready { entry.waiter.resume() }
    }

    /// A read after an action or an undo step of this session: it ends `isActing` when it has landed.
    func refreshReleasingBusy(paths: [String]?) { submit(Request(releasesBusy: true, paths: paths)) }

    /// The one way into a read. The flag is set here, synchronously, so a second request finds the first.
    private func submit(_ request: Request) {
        if !request.releasesBusy, pendingStale.add(request.paths) { actionsChanged() }
        guard !reading else {
            if var pending = queued { pending.merge(request); queued = pending } else { queued = request }
            return
        }
        reading = true
        Task {
            await reload(request)
            reading = false
            // The reads are one at a time: `readsStarted` is the number of the one that just ended.
            resumeReadWaiters()
            if let next = queued {
                queued = nil
                submit(next)
            }
        }
    }

    // MARK: Reads

    struct Read: Sendable {
        var head: String
        var revision: String
        var listing: WorkspaceFiles.ReviewListing
        /// The base the read resolved, when it was a Branch read.
        var branchBase: ReviewBranchBase?
    }

    /// A Branch read found no base: not a failure of the repository, so it never becomes the full-screen error.
    struct NoBranchBase: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// `extraPaths`: files with notes on the file, to hash in the same batch when the scope does not list them.
    func read(scope: ReviewScope, cache: ReviewHashCache, extraPaths: [String] = []) async -> Result<Read, Error> {
        let (location, spaceRoot, crewBase) = (location, spaceRoot, crewBase)
        return await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            Result { () throws -> Read in
                let head = try WorkspaceFiles.reviewHead(at: location)
                var revision = head
                var resolved: ReviewBranchBase?
                if scope == .branch {
                    resolved = Self.branchBase(crewBase: crewBase, spaceRoot: spaceRoot, at: location)
                    switch resolved {
                    case .base(let name)?: revision = try WorkspaceFiles.reviewMergeBase(of: name, at: location)
                    case .unavailable(let message)?: throw NoBranchBase(reason: message)
                    case nil: break
                    }
                }
                let listing = try WorkspaceFiles.reviewListing(scope: scope, revision: revision, head: head, cache: cache, extraPaths: extraPaths, at: location)
                return Read(head: head, revision: revision, listing: listing, branchBase: resolved)
            }
        }
    }

    /// Replaces the lookup of the Branch base (tests: a lookup that waits shows the list is applied before it).
    var branchBaseResolver: (() async throws -> ReviewBranchBase)?

    /// The base of the Branch scope: the crew's, else the repository's (D6). Blocks its thread.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    nonisolated private static func branchBase(crewBase: String?, spaceRoot: String?, at location: WorkspaceFileLocation) -> ReviewBranchBase {
        let base = crewBase ?? ReviewCrewBase.resolve(worktree: location.root, spaceRoot: location.isLocal ? spaceRoot : nil)
        return WorkspaceFiles.reviewBranchBase(crewBase: base, at: location)
    }

    private func resolveBranchBase() async throws -> ReviewBranchBase {
        let (location, spaceRoot, crewBase) = (location, spaceRoot, crewBase)
        return try await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            Self.branchBase(crewBase: crewBase, spaceRoot: spaceRoot, at: location)
        }
    }

    /// Where the Space's folder is in its repository: known once git has said, asked again while it is not.
    func repositoryPaths() async -> ReviewRepositoryPaths? {
        if let repository { return repository }
        let location = location
        let lookup = repositoryLookup
        let found = try? await WorkspaceFiles.blocking(at: location, priority: .utility) { lookup(location) }
        if repository == nil, let found { repository = found }
        return repository
    }

    /// The paths a file event names (from the Space's folder) as the listing names them (from the repository top), once,
    /// where they enter the review: the staleness, the hash cache and the actions' own paths all take the listing's. Nil,
    /// every path, while the folder's place is not known: any of them may be the one.
    private func listedPaths(fromSpace paths: [String]?) -> [String]? {
        guard let paths, let repository else { return nil }
        return paths.map(repository.listed)
    }

    private func reload(_ request: Request) async {
        // What was named before this read began is answered by it; what arrives during it waits for the next.
        readingStale = pendingStale
        pendingStale = ReviewStaleness()
        defer {
            readingStale = ReviewStaleness()
            if request.releasesBusy {
                isActing = false
                // The read that released the busy flag ran its own call while it was still set; and if the touched
                // file has left the list, nothing later would complete the target.
                resolvePendingNext()
            }
            actionsChanged()
        }
        let token = generation
        readsStarted += 1
        let startedRead = readsStarted
        // A first lookup that failed is asked again by every read, whatever it names (everything is named while it is unknown).
        if repository == nil { _ = await repositoryPaths() }
        if let paths = request.paths, let repository {
            // The paths are the listing's already. The watcher sees the Space's folder only, and a refresh is also when an
            // edit outside it is noticed, so what the cache holds for those files is read again (a same-size edit keeps
            // the status and counts the hash was stored under; nothing else would tell).
            cache.invalidate(paths)
            cache.invalidate(outside: repository.prefix)
        } else {
            cache.invalidateAll()
        }
        var chosen = scope
        let noted = ReviewNoteWorkTree.paths(of: notes.notes)
        var result = await read(scope: chosen, cache: cache, extraPaths: noted)
        // A tab opens on the first scope that has changes: Unstaged, Staged, then Branch. All holds the first two.
        if request.initial, case .success(let first) = result, first.listing.entries.isEmpty {
            for candidate in [ReviewScope.staged, .branch] {
                guard case .success(let next) = await read(scope: candidate, cache: cache, extraPaths: noted), !next.listing.entries.isEmpty else { continue }
                chosen = candidate
                result = .success(next)
                break
            }
        }
        await readHook?()
        guard token == generation else { return }
        if case .success(let first) = result, let base = first.branchBase { branchBase = base }
        if chosen != scope {
            scope = chosen
            resetForScope(keepingReveal: true)
        }
        isLoading = false
        switch result {
        case .failure(let failure as NoBranchBase):
            // The base was there and is gone: back to Unstaged with the reason, not to the full-screen error.
            branchBase = .unavailable(failure.reason)
            error = nil
            if chosen == .branch {
                scope = .unstaged
                resetForScope(keepingReveal: true)
                actionMessage = failure.reason
                isLoading = true
                submit(Request(manual: true))
            }
        case .failure(let failure):
            error = (failure as? LocalizedError)?.errorDescription ?? failure.localizedDescription
            revision = chosen == .branch ? "" : revision
        case .success(let read):
            error = nil
            head = read.head
            revision = read.revision
            cache = read.listing.cache
            let outcome = state.apply(read.listing.entries, manual: request.manual)
            for path in outcome.invalidated + outcome.gone { patches[path] = nil; stagedPatches[path] = nil }
            pruneViewed(read.listing)
            workTreeExtraHashes = read.listing.extraHashes
            rebuild()
            refreshWorkTreeFiles(afterRead: true)
            // Only a read of the whole scope settles a reveal: a path-limited refresh did not list the others.
            if request.paths == nil { settleReveal(listed: Set(read.listing.entries.map(\.path)), startedRead: startedRead) }
            loadPatches()
            resolvePendingNext()
            refreshWhitespace()
            if request.paths == nil { refreshQuietFolders() }
        }
        live.didRefresh()
        // The base changes only when the person changes a branch or a setting: look when the review opens or is refreshed
        // by hand, after the list is shown (the picker's Branch state may follow a moment later), not on every event.
        var known = false
        if case .success(let read) = result { known = read.branchBase != nil }
        if request.initial || request.manual, !known { lookForBranchBase() }
    }

    /// Resolves the Branch base off the read's path and sets it unless another scope or diff has taken over meanwhile.
    private func lookForBranchBase() {
        let token = generation
        Task {
            // A lookup that failed (cancelled, say) says nothing about the base: Branch stays as it was, never "unavailable".
            guard let base = try? await (branchBaseResolver ?? { try await self.resolveBranchBase() })(),
                  token == generation else { return }
            branchBase = base
        }
    }

    /// Drops the marks this read shows are stale and no others (design 7): not those of files this scope does not
    /// list, not those whose key could not be computed. Only the Branch scope, which lists every file changed since
    /// the branch point, also drops a mark for a path that nothing lists any more.
    private func pruneViewed(_ listing: WorkspaceFiles.ReviewListing) {
        let computed = listing.entries.compactMap { $0.viewedKey(root: root) }
        let present = listing.statusPaths.union(listing.entries.map(\.path))
        marks.prune(computed: computed, absent: scope == .branch ? { !present.contains($0) } : nil, from: self)
    }

    private func refreshQuietFolders() {
        guard location.isLocal else { return }
        let location = location
        Task {
            let folders = (try? await WorkspaceFiles.blocking(at: location, priority: .utility) {
                WorkspaceFiles.reviewQuietFolders(at: location)
            }) ?? []
            live.quietFolders = folders
        }
    }

    private func pollOnce() async -> Bool {
        let (location, scope, revision) = (location, scope, revision)
        let signature = (try? await WorkspaceFiles.blocking(at: location, priority: .utility) {
            try? WorkspaceFiles.reviewSignature(scope: scope, revision: revision, at: location)
        }) ?? nil
        guard let signature, !signature.isEmpty else { return false }
        let changed = lastSignature.map { $0 != signature } ?? false
        lastSignature = signature
        if changed { submit(Request()) }
        return changed
    }

    // MARK: Patches

    func visibleFilesChanged(_ keys: Set<DiffFileKey>) {
        // The file's own path: a deleted file's key names /dev/null on its new side (#397).
        updateVisible(Set(keys.compactMap(path(of:))))
    }

    func updateVisible(_ paths: Set<String>) {
        guard paths != visiblePaths else { return }
        visiblePaths = paths
        loadPatches()
    }

    func loadPatches() {
        // What is on screen first, as before. Find's own reading of the rest goes one batch at a time (m3 of #394): the
        // completion of each batch asks for the next, so a long scope never holds more than one batch of the machine's
        // slots (over SSH they are shared with everything else).
        var paths = Array(state.needingPatch(visible: visiblePaths).prefix(Self.patchBatch))
        var forFind = false
        if paths.isEmpty, find.isOpen, !state.isReading {
            paths = Array(state.needingPatch(visible: Set(state.files.map(\.path))).prefix(Self.patchBatch))
            forFind = true
        }
        guard !paths.isEmpty else { return }
        let findToken = findGeneration
        state.begin(paths)
        let files = paths.compactMap(state.entry)
        let (location, scope, revision, options) = (location, scope, revision, options)
        let token = generation
        Task {
            // Find closed while this batch waited, and nothing in it is on screen: do not read it.
            if forFind, findToken != findGeneration || !find.isOpen, paths.allSatisfy({ !visiblePaths.contains($0) }) {
                state.cancel(paths)
                return
            }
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
                    // The read's own typed outcome, never its message (issue #395, design 5).
                    if case WorkspaceFileError.outputTooLarge = failure {
                        state.markKind(.tooLarge, of: path)
                        state.finish(path, error: nil)
                    } else {
                        state.finish(path, error: (failure as? LocalizedError)?.errorDescription ?? failure.localizedDescription)
                    }
                case nil:
                    state.finish(path, error: "Could not read this file's changes")
                }
            }
            rebuild()
            loadPatches()
            resolvePendingNext()
        }
    }

    // MARK: The diff shown

    /// The patches of the files in order, with a header-only stand-in for a file whose patch is not read (yet).
    /// The table is told of a new diff only when its text changed (`diffRevision`), of other decorations only when
    /// they changed (`inputsRevision`), and of another diff only for a scope change (`diffIdentity`).
    private func rebuild(newIdentity: Bool = false) {
        var text = ""
        for file in listedFiles {
            if state.struckOut.contains(file.path) || !file.kind.hasHunks {
                text += Self.placeholder(file)
            } else if let patch = patches[file.path], !patch.isEmpty {
                text += patch.hasSuffix("\n") ? patch : patch + "\n"
            } else {
                text += Self.placeholder(file)
            }
        }
        if newIdentity {
            diffIdentity &+= 1
            composedText = ""
        }
        if text != composedText || newIdentity {
            composedText = text
            diff = ParsedDiff(text)
            diffRevision &+= 1
        }
        refreshDecorations()
        refreshFind()
        refreshNoteResolutions()
        updatePosition()
        DispatchQueue.main.async { [weak self] in self?.applyPendingReveal() }
    }

    /// The decorations of the diff shown, from what is viewed, struck out, unreadable or also staged.
    func refreshDecorations() {
        var next = whitespace.decorations(for: diff)
        let entries = Dictionary(state.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        for file in diff.files {
            guard let entry = entries[file.path] else { continue }
            var decoration = next.files[file.key] ?? DiffFileDecoration()
            decoration.struckOut = state.struckOut.contains(entry.path)
            let key = entry.viewedKey(root: root)
            decoration.viewed = key.map(viewed.isViewed) ?? false
            decoration.canMarkViewed = key != nil
            if !entry.kind.hasHunks { decoration.banner = entry.kind.banner() }
            if case .failed(let message) = state.load(entry.path) { decoration.banner = "Could not read: \(message)" }
            next.files[file.key] = decoration
            if scope == .all, let stagedText = stagedPatches[entry.path] {
                let staged = ParsedDiff(stagedText).files.first
                for hunk in file.hunks {
                    let match = ReviewStagedMatch.state(of: hunk, in: staged)
                    if match != .none { next.hunks[hunk.id] = DiffHunkDecoration(staged: match) }
                }
            }
        }
        for (id, mark) in ReviewNoteAnchors.markers(notes.notes.filter { $0.anchoring == .workTree || $0.scope == scope },
                                                      resolutions: noteResolutions, scope: scope, in: diff) {
            var line = next.lines[id] ?? DiffLineDecoration()
            line.noteCount = mark.noteCount
            line.outdated = mark.outdated
            next.lines[id] = line
        }
        if next != decorations {
            decorations = next
            inputsRevision &+= 1
        }
    }

    private static func placeholder(_ file: ReviewFileEntry) -> String {
        let old = file.originalPath ?? file.path
        var text = "diff --git a/\(old) b/\(file.path)\n"
        if let original = file.originalPath, original != file.path {
            text += "rename from \(original)\nrename to \(file.path)\n"
        }
        return text
    }

    func setCollapsed(_ keys: Set<DiffFileKey>) {
        collapsed = keys
        refreshFind()
        // A file that was folded is searched once it is open: read it.
        if find.isOpen { loadPatches() }
    }

    /// Ignore Whitespace on or off: every loaded patch is dropped and read again with the new options. The file
    /// list does not depend on them, so the placeholders show until the visible patches arrive.
    func toggleIgnoreWhitespace() {
        options.ignoresWhitespace.toggle()
        generation += 1
        state.resetLoads()
        patches = [:]
        stagedPatches = [:]
        if !options.ignoresWhitespace { whitespace = WhitespaceOnlyChanges() }
        rebuild()
        loadPatches()
        refreshWhitespace()
        // A list read the new generation dropped is read again.
        submit(Request())
    }

    /// Counts what `-w` hides, from a plain and a `-w` numstat of the scope read together; nothing is read while
    /// whitespace is shown. The banners and the summary follow the result.
    private func refreshWhitespace() {
        guard options.ignoresWhitespace else { return }
        let (location, scope, revision, token) = (location, scope, revision, generation)
        Task {
            let hidden = try? await WorkspaceFiles.blocking(at: location, priority: .utility) {
                try WorkspaceFiles.reviewWhitespaceHidden(scope: scope, revision: revision, at: location)
            }
            guard token == generation, options.ignoresWhitespace, let hidden, hidden != whitespace else { return }
            whitespace = hidden
            refreshDecorations()
        }
    }

    // MARK: Viewed

    /// Saves this worktree's marks. After a load that failed it first tries the file again; while it cannot be read,
    /// nothing is written, so no other worktree's marks are lost, and the marks stay in memory.
    func saveViewed() { marks.save(from: self) }

    /// The files the list and the diff show: all of them, or those not viewed while the filter is on.
    var listedFiles: [ReviewFileEntry] {
        showsOnlyNotViewed ? state.files.filter { !isViewed($0.path) } : state.files
    }

    /// Shows only the files not viewed, or every file again.
    func toggleShowsOnlyNotViewed() {
        showsOnlyNotViewed.toggle()
        rebuild()
    }

    /// A mark changed: the decorations follow it, and, while only files not viewed are shown, the diff too.
    private func viewedChanged() {
        if showsOnlyNotViewed { rebuild() } else { refreshDecorations() }
    }

    /// Another review or an editor changed this worktree's marks: this review draws them (its own save is theirs).
    private func viewedMarksChangedElsewhere() {
        guard hasOpened else { return }
        viewedChanged()
    }

    /// The table's top row moved to another file or hunk.
    func topRowChanged(file: DiffFileKey, hunk: DiffHunkID?) {
        topRow = (file, hunk)
        updatePosition()
    }

    /// Recomputes `position`, publishing only a change: the selection wins over the top row.
    func updatePosition() {
        let head = controller.selection.head
        let file = head?.file ?? topRow?.file
        let hunk = head.map { $0.hunk } ?? topRow?.hunk
        let next = file.flatMap { ReviewPosition(file: $0, hunk: hunk, in: diff, listed: listedFiles.map(\.path)) }
        if next != position { position = next }
    }

    func isViewed(_ path: String) -> Bool {
        state.entry(path)?.viewedKey(root: root).map(viewed.isViewed) ?? false
    }

    /// Marks the file viewed (never unmarks it), for the commands that go on to the next file.
    func markViewed(_ path: String) {
        guard let key = state.entry(path)?.viewedKey(root: root) else { return }
        marks.mark(key, from: self)
        viewedChanged()
    }

    // MARK: What the table's rotors ask of the review (#396)

    private func path(of key: DiffFileKey) -> String? { diff.files.first { $0.key == key }?.path }

    func toggleViewed(forFile key: DiffFileKey) {
        if let path = path(of: key) { toggleViewed(path) }
    }

    /// The listing's counts, which a file whose patch is not read still has (nil before the numstat, or when unknown).
    func counts(forFile key: DiffFileKey) -> (additions: Int, deletions: Int)? {
        path(of: key).flatMap { state.entry($0)?.counts }.map { ($0.additions, $0.deletions) }
    }

    /// A text file with changes whose patch is not read yet; a binary, too large, submodule or struck-out one is not.
    func isNotLoaded(file key: DiffFileKey) -> Bool {
        guard let path = path(of: key), let entry = state.entry(path), entry.kind.hasHunks, !state.struckOut.contains(path) else { return false }
        switch state.load(path) {
        case .notLoaded, .loading: return true
        case .loaded, .failed: return false
        }
    }

    func needsPatch(file key: DiffFileKey) {
        if let path = path(of: key) { updateVisible(visiblePaths.union([path])) }
    }

    func toggleViewed(_ path: String) {
        guard let key = state.entry(path)?.viewedKey(root: root) else { return }
        marks.toggle(key, from: self)
        viewedChanged()
    }

    /// The file of the selected line, else the one the list selected last.
    var selectedPath: String? {
        controller.selection.head.flatMap { id in diff.files.first { $0.key == id.file }?.path } ?? lastRevealed
    }

    private var lastRevealed: String?
    private var pendingReveal: (path: String, line: Int)?
    /// Reads that have started, and how many had when the reveal was asked: a read settles the reveal only if it started
    /// after (#415).
    private var readsStarted = 0
    private var revealAfterRead = 0
    /// A test's way to hold a read after it has listed and before it is applied; nil in the app.
    var readHook: (@MainActor () async -> Void)?

    /// Scrolls to the hunk that holds `line` of `path` once its patch is shown (an editor's ⌥-click).
    func requestReveal(path: String, line: Int) {
        pendingReveal = (path, line)
        // Only a read that starts after this request can say the file is not there (#415): one already running may
        // have listed the scope before the file changed.
        revealAfterRead = readsStarted
        applyPendingReveal()
    }

    /// The entry from the Changes list (#415): the scope that holds the file (nil keeps this one), then the reveal, then
    /// a read that settles it, so a wrong guess is dropped with its message and never fires later, unasked. A tab that
    /// is not open yet only sets its scope, so its first read is the one in that scope.
    func enter(revealing path: String, line: Int = 0, in wanted: ReviewScope?) {
        var readFollows = !hasOpened
        if let wanted, wanted != scope {
            if hasOpened {
                select(wanted)
                readFollows = true
            } else {
                scope = wanted
            }
        }
        requestReveal(path: path, line: line)
        if !readFollows { refresh(manual: false) }
    }

    /// A reveal waits for its file only until a complete listing of the scope has been read without it.
    private func settleReveal(listed: Set<String>, startedRead: Int) {
        guard startedRead > revealAfterRead, let (path, _) = pendingReveal,
              ReviewEntry.settleReveal(path: path, listed: listed) == .drop else { return }
        pendingReveal = nil
        actionMessage = ReviewEntry.missingMessage(path: path, scope: scope)
    }

    /// Applies the reveal asked for, once the table has its rows. A review tab that was not shown has no table yet: the
    /// reveal waits for the table's first content (`onContentChanged`), so a link from another tab lands (#417 N2).
    /// It is kept, and applied again, while patches are being read: a patch that arrives for a file above it adds rows
    /// that would push it down, as on a review's first read (#435).
    func applyPendingReveal() {
        guard let (path, line) = pendingReveal, let file = diff.files.first(where: { $0.path == path }) else { return }
        updateVisible(visiblePaths.union([path]))
        guard let hunk = file.hunks.first(where: { $0.newFirst <= line && line < max($0.newNext, $0.newFirst + 1) }) else {
            // Loaded and without that line, or not loaded yet: the header stands in until the patch arrives.
            if reveal(path), state.load(path) == .loaded, !state.isReading { pendingReveal = nil }
            return
        }
        if controller.scroll(to: DiffRowID(file: file.key, kind: .hunkHeader, hunk: hunk.id), align: .top), !state.isReading {
            pendingReveal = nil
        }
    }

    @discardableResult
    func reveal(_ path: String) -> Bool {
        lastRevealed = path
        guard let file = diff.files.first(where: { $0.path == path }) else { return false }
        return controller.scroll(to: DiffRowID(file: file.key, kind: .fileHeader, hunk: nil), align: .top)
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

/// The crew's base branch for a worktree that is one of its roles', which the Branch scope compares with first.
enum ReviewCrewBase {
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func resolve(worktree: String, spaceRoot: String?) -> String? {
        guard let spaceRoot, case .success(let manifest)? = try? CrewManifest.readBlocking(root: spaceRoot),
              let worktrees = manifest.worktrees else { return nil }
        let target = ReviewWorktrees.normalized(worktree)
        guard manifest.roles.contains(where: { manifest.worktreePath($0.name).map(ReviewWorktrees.normalized) == target }) else { return nil }
        return "\(worktrees.remote)/\(worktrees.branch)"
    }
}

/// The sessions of a window's review tabs, by worktree.
@MainActor
final class ReviewSessions {
    private var sessions: [String: ReviewSession] = [:]

    func session(for location: WorkspaceFileLocation, spaceRoot: String?) -> ReviewSession {
        if let existing = sessions[location.identity] { return existing }
        let session = ReviewSession(location: location, spaceRoot: spaceRoot)
        sessions[location.identity] = session
        return session
    }

    /// Where the worktree's folder is in its repository, once its review has found out; nil before, or without a review.
    func repository(for location: WorkspaceFileLocation) -> ReviewRepositoryPaths? { sessions[location.identity]?.repository }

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
    var noteContext: ReviewNoteSendContext?
    /// The editor tabs with unsaved changes (machine and absolute path): the files among them that Review lists are not
    /// discarded. Converted to the listing's paths here, where the repository's place is known.
    var unsavedTabs: [(machine: String?, absolute: String)] = []
    private var unsavedPaths: Set<String> {
        ReviewTabPaths.unsavedPaths(tabs: unsavedTabs, space: session.location, repository: session.repository)
    }
    @AppStorage(DiffDisplayMode.storageKey) private var mode = DiffDisplayMode.unified
    @AppStorage(EditorLineWrapping.storageKey) private var wraps = false
    /// The file list's width and whether it shows (#417 N9), for every review.
    @AppStorage(ReviewFileListLayout.widthKey) private var listWidth = ReviewFileListLayout.defaultWidth
    @AppStorage(ReviewFileListLayout.shownKey) private var showsList = true
    @State private var dragStartWidth: Double?
    @State private var commandToken = UUID()
    /// The mode the table shows now: Unified while a Split preference is narrower than the threshold.
    @State private var effectiveMode: DiffDisplayMode?
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    @Environment(\.controlActiveState) private var controlActive
    /// The result strip's pointer and keyboard (#416): while either is there the result does not expire.
    @State private var hovering = false
    @FocusState private var undoFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if session.find.isOpen {
                ReviewFindBar(session: session)
                Divider()
            }
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    if showsList {
                        ReviewFileList(session: session, onOpenFile: onOpenFile, undoIsFocused: isFocused)
                            .frame(width: ReviewFileListLayout.shown(listWidth, in: geometry.size.width))
                        listDivider(in: geometry.size.width)
                    }
                    // The strip floats over the top of the diff, so a message never moves the line being read (#417 N16).
                    content.overlay(alignment: .top) { messageStrip }
                }
            }
        }
        .background(theme.contentBackground)
        .sheet(item: $session.composer) { draft in
            ReviewNoteComposer(draft: draft, place: ReviewNoteFormat.place(of: draft.note, start: (draft.note.start.side, draft.note.start.line),
                                                                           end: (draft.note.end.side, draft.note.end.line)),
                               error: session.composerError, onAdd: { session.addNote(draft, text: $0) },
                               onCancel: { session.composer = nil; session.composerError = nil })
        }
        .onAppear {
            session.noteContext = noteContext
            session.open()
            session.live.isVisible = true
            session.live.windowIsActive = controlActive != .inactive
            register()
            showNotesIfAsked()
        }
        // Asked while the surface is already shown.
        .onChange(of: session.showsNotesOnAppear) { _, _ in showNotesIfAsked() }
        .onDisappear {
            session.live.isVisible = false
            commandTarget?.unregister(commandToken)
        }
        .onChange(of: controlActive) { _, state in session.live.windowIsActive = state != .inactive }
        // The window's connection or Space changed: the notes must reach the new one.
        .onChange(of: noteContext?.identity) { _, _ in session.noteContext = noteContext }
        .onChange(of: session.state) { _, _ in register() }
        .onChange(of: isFocused) { _, _ in register() }
        .accessibilityIdentifier("review-surface")
        .onAppear { session.setUnsavedPaths(unsavedPaths) }
        .onChange(of: unsavedPaths) { _, paths in session.setUnsavedPaths(paths) }
        .confirmationDialog(session.discardPrompt?.plan.title ?? "", isPresented: Binding(
            get: { session.discardPrompt != nil }, set: { if !$0 { session.discardPrompt = nil } }), titleVisibility: .visible,
                            presenting: session.discardPrompt) { prompt in
            Button("Discard", role: .destructive) { prompt.run() }
            Button("Cancel", role: .cancel) {}
        } message: { prompt in
            Text(prompt.plan.detail)
        }
    }

    /// The line between the list and the diff, which drags to resize the list (#417 N9).
    private func listDivider(in available: Double) -> some View {
        Rectangle().fill(theme.muted.opacity(0.35)).frame(width: 1)
            .overlay {
                Color.clear.frame(width: 7).contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            let chosen = dragStartWidth ?? listWidth
                            dragStartWidth = chosen
                            let width = ReviewFileListLayout.dragged(chosen, by: value.translation.width, in: available)
                            if width != listWidth { listWidth = width }
                        }
                        .onEnded { _ in dragStartWidth = nil })
            }
            .accessibilityHidden(true)
    }

    /// What the last action did, with Undo (#416). It stays while the pointer is over it or its button has the keyboard.
    /// The refusal or result shown, if any, as a floating strip: its width follows its text, up to the diff's.
    @ViewBuilder private var messageStrip: some View {
        if let message = session.actionMessage {
            strip {
                Text(message).font(.system(size: typography.secondary)).foregroundStyle(theme.subtext)
                    .accessibilityIdentifier("review-action-message")
            }
        } else if let result = session.resultMessage {
            strip {
                Text(result.text).font(.system(size: typography.secondary)).foregroundStyle(theme.subtext)
                    .accessibilityIdentifier("review-result-message")
                if result.canUndo {
                    Button("Undo") { session.undoLastResult() }
                        .buttonStyle(.borderless).font(.system(size: typography.secondary))
                        .disabled(!session.canUndoFromStrip || session.isActing)
                        .focused($undoFocused)
                        .accessibilityIdentifier("review-result-undo")
                }
            }
        }
    }

    private func strip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) { content() }
            .lineLimit(2)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(theme.barBackground, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.muted.opacity(0.5)))
            .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
            .padding(.horizontal, 12).padding(.top, 6)
            .onHover { hovering = $0; session.isStripHeld = hovering || undoFocused }
            .onChange(of: undoFocused) { _, focused in session.isStripHeld = hovering || focused }
            .onDisappear { hovering = false; session.isStripHeld = false }
            .transition(.opacity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("review-message-strip")
    }

    private var header: some View {
        HStack(spacing: 10) {
            // Not `ViewThatFits`: with these controls inside, its layout could go on for ever (`ReviewToolbar`).
            GeometryReader { place in
                headerRow(toolbar.fit(in: place.size.width, text: typography.body))
                    .frame(width: place.size.width, height: place.size.height)
            }
            // Outside what changes with the width: the notes popover would close with the button it hangs from.
            ReviewNoteButton(session: session, notes: session.notes).fixedSize()
            viewOptions
            Button { session.refresh(manual: true) } label: { Image(systemName: "arrow.clockwise") }
                .help("Refresh Review").buttonStyle(.borderless).fixedSize()
        }
        .font(.system(size: typography.body))
        .padding(.horizontal, 10).frame(height: typography.metric(34))
    }

    var toolbar: ReviewToolbar {
        let summary = session.summary
        return ReviewToolbar(
            name: worktrees.first { $0.path == ReviewWorktrees.normalized(session.root) }?.label
                ?? (session.root as NSString).lastPathComponent,
            scope: session.scope, position: session.position,
            viewed: summary.total > 0 ? (summary.viewed, summary.total) : nil,
            whitespace: session.options.ignoresWhitespace ? session.whitespace.summary : nil)
    }

    /// A step of the toolbar for the test that measures it. Erased: the row's own type has parts of SwiftUI that Xcode 26
    /// does not let another module link.
    func measuredRow(_ fit: ReviewToolbar.Fit) -> AnyView { AnyView(headerRow(fit)) }

    private func headerRow(_ fit: ReviewToolbar.Fit) -> some View {
        let toolbar = toolbar, name = toolbar.name
        return HStack(spacing: ReviewToolbar.spacing(fit)) {
            Menu {
                ForEach(worktrees) { worktree in
                    Button { onSwitchWorktree(worktree.path) } label: {
                        Text([worktree.label, worktree.branch, worktree.agentStatus].compactMap { $0 }.joined(separator: " · "))
                    }
                }
            } label: {
                if let shown = toolbar.shownName(fit) {
                    Label(shown, systemImage: "arrow.triangle.branch")
                } else {
                    Image(systemName: "arrow.triangle.branch").accessibilityLabel(name)
                }
            }
            .menuStyle(.borderlessButton).fixedSize()
            .disabled(worktrees.count < 2)
            .help(name)
            let scope = Picker("Scope", selection: Binding(get: { session.scope }, set: { session.select($0) })) {
                ForEach(ReviewScope.allCases) { scope in
                    Text(scope.title).tag(scope).disabled(scope == .branch && session.branchNote != nil)
                }
            }
            .labelsHidden().fixedSize()
            .help(session.branchNote ?? "")
            if fit < .menus { scope.pickerStyle(.segmented) } else { scope.pickerStyle(.menu) }
            Spacer(minLength: 0)
            if let position = toolbar.position, let shown = toolbar.shownPosition(fit) {
                Text(shown).fixedSize()
                    .monospacedDigit().foregroundStyle(theme.subtext).help(position.text)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(position.accessibilityText)
                    .accessibilityIdentifier("review-position")
            }
            if let shown = toolbar.shownViewed(fit), let whole = toolbar.shownViewed(.full) {
                Text(shown).fixedSize().foregroundStyle(theme.subtext)
                    .help(whole)
                    .accessibilityLabel(whole)
                    .accessibilityIdentifier("review-viewed-counter")
            }
            if let hidden = toolbar.shownWhitespace(fit) {
                Text(hidden).fixedSize().foregroundStyle(theme.subtext).accessibilityIdentifier("review-whitespace-summary")
            }
            if toolbar.offersStage(fit) {
                Button(ReviewToolbar.stageTitle) { session.stageAllViewed() }.fixedSize()
                    .disabled(!session.canStageAllViewed).buttonStyle(.borderless)
                    .help(session.canStageAllViewed ? "Stage the files marked as viewed" : "Mark files as viewed to stage them together")
                    .accessibilityIdentifier("review-stage-all-viewed")
            }
        }
    }

    /// The reading options in one menu (#417 N7): layout, wrapping and whitespace, and what the list and the diff show.
    private var viewOptions: some View {
        Menu {
            Picker("Layout", selection: $mode) {
                Text("Unified").tag(DiffDisplayMode.unified)
                Text("Split").tag(DiffDisplayMode.split)
            }
            .pickerStyle(.inline)
            // The narrow hint goes with the picker it explains (#395), here in the menu.
            if mode == .split, effectiveMode == .unified {
                Text(DiffNarrowHint.text)
            }
            Toggle("Wrap Lines", isOn: $wraps)
            Toggle("Ignore Whitespace", isOn: Binding(get: { session.options.ignoresWhitespace },
                                                      set: { _ in session.toggleIgnoreWhitespace() }))
            Divider()
            Toggle("Show File List", isOn: $showsList)
            Toggle("Only Files Not Viewed", isOn: Binding(get: { session.showsOnlyNotViewed },
                                                          set: { _ in session.toggleShowsOnlyNotViewed() }))
            // Here too, since a narrow toolbar has no room for its button.
            if session.scope == .unstaged {
                Divider()
                Button("Stage All Viewed") { session.stageAllViewed() }.disabled(!session.canStageAllViewed)
            }
        } label: {
            Image(systemName: session.showsOnlyNotViewed || session.options.ignoresWhitespace || (effectiveMode.map { $0 != mode } ?? false)
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("View Options")
        .accessibilityLabel("View Options")
        .accessibilityIdentifier("review-view-options")
    }

    @ViewBuilder private var content: some View {
        if let error = session.error {
            ContentUnavailableView("Could not read changes", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if session.isLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.state.files.isEmpty {
            ContentUnavailableView(emptyTitle, systemImage: "checkmark.circle", description: Text(emptyDetail))
        } else if session.showsOnlyNotViewed && session.listedFiles.isEmpty {
            ContentUnavailableView {
                Label("Every file is viewed", systemImage: "checkmark.circle")
            } actions: {
                Button("Show All Files") { session.toggleShowsOnlyNotViewed() }
            }
        } else {
            DiffTableHost(identity: session.diffIdentity, diff: session.diff, mode: mode, wraps: DiffWrapping.wraps(option: wraps, mode: mode),
                          inputs: DiffRowInputs(options: session.options, decorations: session.decorations, collapsedFiles: session.collapsed),
                          inputsRevision: session.inputsRevision, diffRevision: session.diffRevision,
                          controller: session.controller, sideProvider: session.sideProvider,
                          onVisibleFiles: { session.visibleFilesChanged($0) },
                          onCollapsedFiles: { session.setCollapsed($0) },
                          onEffectiveMode: { effectiveMode = $0 },
                          actions: session.actions, onAction: { session.perform($0, on: $1) },
                          onToggleViewed: { session.toggleViewed(forFile: $0) },
                          fileCounts: { session.counts(forFile: $0) },
                          isNotLoaded: { session.isNotLoaded(file: $0) },
                          onNeedsPatch: { session.needsPatch(file: $0) },
                          reviewUndoManager: session.undoManager, undoIsFocused: isFocused)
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
        if let own = session.availability(of: command) { return own }
        return switch command {
        case .scopeUnstaged, .scopeStaged, .scopeAll, .refresh, .toggleSplit, .toggleWrap, .ignoreWhitespace: true
        case .showNotes: true
        case .sendNotes: !session.notes.notes.isEmpty && !session.notes.isSending
        case .stageAllViewed: session.canStageAllViewed
        // ⌘F: the review has the keyboard (the table or its bar), so neither the editor nor a terminal does.
        case .find: !session.diff.files.isEmpty || session.find.isOpen
        // The keyed ones apply only while the diff table has the keyboard, so the key falls to a text field, the
        // editor or a terminal anywhere else (design 2 of #394).
        case .nextFile, .previousFile, .nextChange, .previousChange, .markViewedAndNextFile, .stageAndNext, .unstageAndNext,
             .discard, .expandContext, .collapseContext, .openAtLine, .addNote:
            session.isKeyedCommandAvailable(command)
        case .stageFile, .unstageFile, .discardFile: session.fileCommands.contains(command)
        default: false
        }
    }

    private func showNotesIfAsked() {
        guard session.showsNotesOnAppear else { return }
        session.showsNotesOnAppear = false
        session.notesShown = true
    }

    private func register() {
        guard isFocused else {
            commandTarget?.unregister(commandToken)
            return
        }
        session.onKeyedCommandsChanged = { [weak commandTarget] in commandTarget?.invalidate() }
        commandTarget?.restoreFocus = { [weak session] in session?.controller.focus() }
        commandTarget?.register(commandToken, available: { isAvailable($0) }) { command in
            if session.run(command) { return }
            switch command {
            case .scopeUnstaged: session.select(.unstaged)
            case .scopeStaged: session.select(.staged)
            case .scopeAll: session.select(.all)
            case .refresh: session.refresh(manual: true)
            case .toggleSplit: mode = mode == .split ? .unified : .split
            case .toggleWrap: wraps.toggle()
            case .ignoreWhitespace: session.toggleIgnoreWhitespace()
            // Sending is always an explicit press in the tray: the command only opens it.
            case .showNotes, .sendNotes: session.notesShown = true
            case .stageAllViewed: session.stageAllViewed()
            case .openAtLine: _ = session.controller.openAtSelection()
            case .stageFile, .unstageFile, .discardFile: session.performFileCommand(command)
            case .find: session.openFind()
            case .nextFile, .previousFile, .nextChange, .previousChange, .markViewedAndNextFile, .stageAndNext, .unstageAndNext,
                 .discard, .expandContext, .collapseContext, .addNote:
                session.performKeyed(command)
            default: break
            }
        }
    }
}

/// What the review's toolbar shows and how much of it fits (#583): each step drops or shortens what matters least, so that
/// nothing is cut by the edge.
///
/// The step comes from the width of the texts and of the controls, and only that row is laid out. `ViewThatFits` measured the
/// segmented control and the menus of every step, and at some widths each measure asked for another layout: the window hung.
struct ReviewToolbar {
    enum Fit: Int, CaseIterable, Comparable {
        case full, shortName, shortPosition, noPosition, shortCounts, menus, narrow, noName
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    static let stageTitle = "Stage All Viewed"

    var name: String
    var scope: ReviewScope
    var position: ReviewPosition?
    var viewed: (viewed: Int, total: Int)?
    var whitespace: String?

    static func spacing(_ fit: Fit) -> CGFloat { fit < .narrow ? 10 : 6 }

    /// Nil where only the icon is left.
    func shownName(_ fit: Fit) -> String? {
        switch fit {
        case .full: name
        case .noName: nil
        default: Self.shortened(name, to: fit < .narrow ? 28 : 14)
        }
    }

    func shownPosition(_ fit: Fit) -> String? {
        fit < .noPosition ? (fit < .shortPosition ? position?.text : position?.shortText) : nil
    }

    func shownViewed(_ fit: Fit) -> String? {
        guard let viewed, fit < .narrow else { return nil }
        return fit < .shortCounts ? "\(viewed.viewed) of \(viewed.total) viewed" : "\(viewed.viewed)/\(viewed.total)"
    }

    func shownWhitespace(_ fit: Fit) -> String? { fit < .shortCounts ? whitespace : nil }

    func offersStage(_ fit: Fit) -> Bool { scope == .unstaged && fit < .menus }

    /// The first step that fits in `width`, or the last.
    func fit(in width: CGFloat, text size: CGFloat) -> Fit {
        Fit.allCases.first { self.width($0, text: size) <= width } ?? .noName
    }

    /// The room the row of a step needs. What a control adds to its text is what macOS 26 gives it, whose controls are the
    /// widest, and a little more; `testTheToolbarsWidthIsNeverUnderestimated` compares it with the real row.
    func width(_ fit: Fit, text size: CGFloat) -> CGFloat {
        let scopes = fit < .menus
            ? (ReviewScope.allCases.map { Self.controlText($0.title, size) }.max() ?? 0) + 22
            : Self.controlText(scope.title, size) + 52
        // The name, the scopes and the spacer.
        var parts: [CGFloat] = [shownName(fit).map { Self.controlText($0, size) + 42 } ?? 36,
                                fit < .menus ? scopes * CGFloat(ReviewScope.allCases.count) : scopes, 0]
        let texts = [shownPosition(fit), shownViewed(fit), shownWhitespace(fit), offersStage(fit) ? Self.stageTitle : nil]
        parts += texts.compactMap { $0 }.map { Self.text($0, size) + 2 }
        return parts.reduce(0, +) + CGFloat(parts.count - 1) * Self.spacing(fit)
    }

    /// Menus and segmented controls keep the system's text size on macOS 26, whatever the font around them. Before it they are
    /// given the larger of the two, as nobody has measured them there: the row gives up a part early rather than being cut.
    private static func controlText(_ text: String, _ size: CGFloat) -> CGFloat {
        if #available(macOS 26, *) { return self.text(text, NSFont.systemFontSize) }
        return self.text(text, max(size, NSFont.systemFontSize))
    }

    /// With digits of one width, which are the wider ones.
    private static func text(_ text: String, _ size: CGFloat) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)]).width
            .rounded(.up)
    }

    /// `text` cut in the middle to `limit` characters.
    static func shortened(_ text: String, to limit: Int) -> String {
        text.count > limit ? "\(text.prefix(limit - limit / 3 - 1))…\(text.suffix(limit / 3))" : text
    }
}

/// A review tab: the surface of one worktree, with the worktrees it can switch to.
struct ReviewTab: View {
    let session: ReviewSession
    let space: WorkspaceFileLocation?
    let panes: [ReviewWorktrees.Pane]
    var focused = true
    var commandTarget: ReviewCommandTarget?
    var noteContext: ReviewNoteSendContext?
    var unsavedTabs: [(machine: String?, absolute: String)] = []
    /// Files an action wrote, so the window can reload the clean editor tabs of them.
    var onFilesChanged: ([ReviewChangedFile]) -> Void = { _ in }
    var onOpenWorktree: (String) -> Void = { _ in }
    var onOpenFile: (String) -> Void = { _ in }
    /// Return in the diff table: the file at the selected line.
    var onOpenFileAtLine: (String, Int) -> Void = { _, _ in }
    @State private var worktrees: [ReviewWorktreeEntry] = []

    var body: some View {
        ReviewSurfaceView(session: session, worktrees: worktrees, onSwitchWorktree: onOpenWorktree, onOpenFile: onOpenFile,
                          isFocused: focused, commandTarget: commandTarget, noteContext: noteContext,
                          unsavedTabs: unsavedTabs)
            .onAppear {
                session.didChangeFiles = onFilesChanged
                session.openFileAtLine = onOpenFileAtLine
            }
            .task(id: space?.identity) {
                guard let space else { return }
                worktrees = await ContentCommands.reviewWorktreeEntries(at: space, panes: panes, focusedDirectory: nil).entries
            }
    }
}
