import Foundation

/// The documents open as tabs in the main area: which one is active, the single preview tab,
/// and loading, saving and closing them. Each Space has its own tabs.
@MainActor
final class WorkspaceDocumentStore: ObservableObject {
    // Worker creates these values, then transfers exclusive ownership to the main actor.
    private enum LoadedContents: @unchecked Sendable {
        case text(WorkspaceFileContents)
        case pdf(WorkspacePDF.Contents)
        case image(WorkspaceImage.Contents)
    }
    /// Every Space's documents; `visibleDocuments` are the shown Space's.
    @Published var documents: [WorkspaceDocument] = [] {
        didSet {
            schedulePersistence()
            watchOpenFiles()
            forgetClosedPreviewScrolls()
        }
    }
    /// Where each open document's preview is scrolled, by backup identity. Not published.
    private var previewScrolls: [UUID: PreviewScrollMemory] = [:]
    /// The active document, or `WorkspaceSearchModel.tabID`; nil shows the terminals.
    private(set) var navigationRevision: UInt64 = 0
    @Published var activeID: String? {
        didSet {
            if oldValue != activeID { navigationRevision &+= 1 }
            if let activeID, let document = document(activeID), Self.jumpKinds.contains(document.kind) {
                lastActiveDocumentIDs[WorkspaceSessionPersistence.key(for: document.space)] = activeID
            }
            if let activeID, let document = document(activeID), document.kind == .file, !document.isUntitled {
                remember(document)
            }
            if !switchingSpace && !applyingRestoration {
                let key = WorkspaceSessionPersistence.key(for: space)
                activeBySpace[key] = activeID.flatMap { document($0)?.backupID }
                if activeID == WorkspaceSearchModel.tabID { searchActiveSpaces.insert(key) } else { searchActiveSpaces.remove(key) }
                selectionChanged.insert(key)
                schedulePersistence()
            }
        }
    }
    /// The jump history of each Space (#453), by `WorkspaceSessionPersistence.key`: not persisted, as a browser tab's isn't.
    private var jumpHistories: [String: EditorJumpHistory] = [:]
    /// The tab that was active last in each Space, which is where the person was while a terminal is shown.
    private var lastActiveDocumentIDs: [String: String] = [:]
    /// The tabs that are places to come back to: files, and the review and change tabs that lead to them.
    private static let jumpKinds: Set<WorkspaceDocumentKind> = [.file, .change, .commit, .review]
    /// Where the last Next/Previous Change step landed: the next step from there is the same walk, not a new jump.
    private var walkLanding: EditorJumpPlace?
    /// Runs when a jump was recorded or the history moved, so the window asks again which editor commands apply.
    var jumpsChanged: (() -> Void)?
    /// Files shown most recently first, for Go to File.
    private var recentFiles: [(space: String?, location: String, path: String)] = []
    /// The Space whose documents are shown and where new ones open.
    @Published private(set) var space: String?
    var preservedTextDrafts: [WorkspaceDocument] { documents.filter(\.canSave) }

    /// Closed connections retain their buffers, without continuing background SSH/file work.
    var permitsBackgroundAccess: (WorkspaceFileLocation) -> Bool = { _ in true }
    private var connectionTokens: [String: HerdrRequestToken] = [:]
    /// Backup identities survive tab moves and cannot be reused by a replacement preview.
    private var deferredInitialLoads: Set<UUID> = []

    private func connectionToken(_ location: WorkspaceFileLocation) -> HerdrRequestToken {
        if let token = connectionTokens[location.identity], token.isValid { return token }
        let token = HerdrRequestToken()
        connectionTokens[location.identity] = token
        return token
    }

    func connectionAccessChanged() {
        for (identity, token) in connectionTokens {
            if let location = documents.first(where: { $0.location.identity == identity })?.location,
               permitsBackgroundAccess(location) { continue }
            token.cancel()
        }
        for (identity, task) in diskChecks {
            guard let location = documents.first(where: { $0.location.identity == identity })?.location,
                  !permitsBackgroundAccess(location) else { continue }
            task.cancel()
            queuedDiskChecks.remove(identity)
        }
        resumeDeferredInitialLoads()
    }

    private func resumeDeferredInitialLoads() {
        deferredInitialLoads.formIntersection(documents.map(\.backupID))
        let pending = documents.filter {
            deferredInitialLoads.contains($0.backupID) && permitsBackgroundAccess($0.location)
                && !loadsInFlight.contains($0.loadRequest)
        }
        for document in pending { load(document.id) }
    }

    /// Recover backed-up text even when its host/profile no longer exists. Do not register
    /// these namespaces for writes or load their clean files until the connection is opened.
    func recoverConnectionDrafts(in spaces: [String]) async {
        guard let persistence else { return }
        var warnings: [String] = []
        for space in spaces {
            do {
                let restored = try await persistence.restore(space, owner: persistenceOwner)
                applyingRestoration = true
                defer { applyingRestoration = false }
                warnings += restored.warnings
                for snapshot in restored.session.documents where snapshot.hasBackup {
                    guard !documents.contains(where: { $0.backupID == snapshot.backupID }) else { continue }
                    do {
                        var document = try snapshot.document()
                        if let number = document.untitledNumber, documents.contains(where: {
                            $0.space == document.space && $0.untitledNumber == number
                        }) {
                            document.untitledNumber = (1...).first { number in
                                !documents.contains { $0.space == document.space && $0.untitledNumber == number }
                            }
                        }
                        if documents.contains(where: { $0.id == document.id }) {
                            document = try recoveredDraft(snapshot)
                            warnings.append("Another buffer for \(snapshot.path) was recovered as \(document.title).")
                        }
                        documents.append(document)
                    } catch { warnings.append(error.localizedDescription) }
                }
            } catch { warnings.append(error.localizedDescription) }
        }
        if !warnings.isEmpty { persistenceError = warnings.joined(separator: "\n") }
    }

    private func recoveredDraft(_ snapshot: WorkspaceDocumentSnapshot) throws -> WorkspaceDocument {
        var recovered = snapshot
        recovered.path = ""
        recovered.originalPath = snapshot.path
        recovered.kind = .file
        recovered.untitledNumber = (1...).first { number in
            !documents.contains { $0.space == snapshot.space && $0.untitledNumber == number }
        }
        recovered.savedText = ""
        recovered.version = nil
        recovered.isPreview = false
        return try recovered.document()
    }

    @Published var diskComparison: WorkspaceDiskComparison? {
        // "View Changes" closed or replaced: the change it showed has been seen.
        didSet { acknowledge(oldValue) }
    }
    /// The clock of "Changed on disk", replaced by tests.
    var clock: () -> Date = Date.init

    /// Capture the buffer now; a late read or a refreshed comparison cannot replace edits or
    /// change the version that Save/Overwrite protects.
    func compareWithDisk(_ id: String) {
        guard let document = document(id), permitsBackgroundAccess(document.location),
              document.isEditable, !document.isUntitled, !document.isLoading else { return }
        let comparison = WorkspaceDiskComparison(documentID: id, location: document.location, path: document.path,
                                                  buffer: document.text, syntaxOverride: document.syntaxOverride)
        diskComparison = comparison
        let access = connectionToken(document.location)
        Task {
            let result = await WorkspaceFiles.blocking(at: document.location, priority: .userInitiated) {
                Result { () throws -> (WorkspaceFileContents, String) in
                    try access.check()
                    let disk = try WorkspaceFiles.read(document.path, at: document.location)
                    let patch = try WorkspaceFiles.comparisonPatch(disk: disk.text, buffer: comparison.buffer, path: document.path)
                    return (disk, patch)
                }
            }
            guard diskComparison?.id == comparison.id else { return }
            diskComparison?.isLoading = false
            switch result {
            case .success(let (disk, patch)):
                diskComparison?.disk = disk.text
                diskComparison?.diskVersion = disk.version
                diskComparison?.patch = patch
            case .failure(let error): diskComparison?.error = error.localizedDescription
            }
        }
    }

    @Published var persistenceError: String?
    var backsUpSessions: Bool { persistence != nil }
    private let persistence: WorkspaceSessionPersistence?
    private let backupDelay: UInt64
    private let persistenceOwner = UUID()
    private var persistenceTask: Task<Void, Never>?
    private var restorations: [String: Task<Void, Never>] = [:]
    private var managedSpaces: [String: String?] = [:]
    private var legacyImports: Set<String> = []
    private var failedRestorations: Set<String> = []
    private var activeBySpace: [String: UUID] = [:]
    /// The Spaces whose active tab is Search, which is no document and has no backup ID. Search is
    /// not saved with the session: relaunching shows the terminal.
    private var searchActiveSpaces: Set<String> = []
    private var selectionChanged: Set<String> = []
    private var closedBeforeRestoration: Set<String> = []
    private var discardedBySpace: [String: Set<UUID>] = [:]
    private var applyingRestoration = false
    private var switchingSpace = false
    private var changeRevision: UInt64 = 0

    init(persistence: WorkspaceSessionPersistence? = WoolooApp.isHostingTests ? nil : .shared,
         backupDelay: UInt64 = 500_000_000, watchesOpenFiles: Bool = !WoolooApp.isHostingTests) {
        self.persistence = persistence
        self.backupDelay = backupDelay
        if watchesOpenFiles {
            openFileWatcher = WorkspaceOpenFileWatcher { [weak self] path in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for identity in self.watchedFiles[path] ?? [] { self.checkDisk(at: identity) }
                }
            }
        }
        WorkspaceSessionRegistry.shared.register(self)
        if persistence != nil {
            restoreSpace(nil)
        }
    }

    deinit {
        persistenceTask?.cancel()
        if let persistence {
            let owner = persistenceOwner
            Task { await persistence.release(owner) }
        }
    }

    private func restoreSpace(_ space: String?, legacySpace: String? = nil, machine: HerdrMachineProfile? = nil) {
        guard let persistence else { return }
        let key = WorkspaceSessionPersistence.key(for: space)
        guard !managedSpaces.keys.contains(key) else { return }
        managedSpaces.updateValue(space, forKey: key)
        let owner = persistenceOwner
        restorations[key] = Task { [weak self] in
            do {
                guard let self else { return }
                let restored: (session: WorkspaceSessionSnapshot, warnings: [String])
                if let legacySpace, let machine {
                    restored = try await persistence.restoreDestination(space, legacySpace: legacySpace,
                                                                        machine: machine, owner: owner)
                    self.legacyImports.insert(key)
                } else {
                    restored = try await persistence.restore(space, owner: owner)
                }
                self.applyingRestoration = true
                defer { self.applyingRestoration = false }
                var warnings = restored.warnings
                var reload: [String] = []
                for snapshot in restored.session.documents {
                    // Connections may already have recovered this backup under a draft ID.
                    guard !self.documents.contains(where: { $0.backupID == snapshot.backupID }) else { continue }
                    do {
                        var document = try snapshot.document()
                        if document.space == nil, self.space != nil { document.space = self.space }
                        if let number = document.untitledNumber, self.documents.contains(where: {
                            $0.space == document.space && $0.untitledNumber == number && $0.backupID != document.backupID
                        }) {
                            document.untitledNumber = (1...).first { number in
                                !self.documents.contains { $0.space == document.space && $0.untitledNumber == number }
                            }
                        }
                        guard !self.closedBeforeRestoration.contains(document.id) else { continue }
                        if let existing = self.documents.firstIndex(where: { $0.id == document.id }) {
                            if document.isDirty && !self.documents[existing].isDirty {
                                document.reveal = self.documents[existing].reveal
                                document.focusRequest = self.documents[existing].focusRequest
                                self.documents[existing] = document
                                if self.activeID == document.id { self.activeBySpace[key] = document.backupID }
                            } else if document.isDirty && self.documents[existing].text != document.text {
                                // Two windows edited the same file independently. Preserve both buffers.
                                document = try self.recoveredDraft(snapshot)
                                self.documents.append(document)
                                warnings.append("Another buffer for \(snapshot.path) was recovered as \(document.title).")
                            }
                            continue
                        }
                        self.documents.append(document)
                        if document.isLoading { reload.append(document.id) }
                    } catch { warnings.append(error.localizedDescription) }
                }
                if !self.selectionChanged.contains(key) {
                    self.activeBySpace[key] = restored.session.activeDocument
                    if self.space == space {
                        self.activeID = restored.session.activeDocument.flatMap { id in
                            self.visibleDocuments.first { $0.backupID == id }?.id
                        }
                    }
                }
                if !warnings.isEmpty { self.persistenceError = warnings.joined(separator: "\n") }
                for id in reload { self.load(id) }
            } catch {
                self?.failedRestorations.insert(key)
                self?.persistenceError = error.localizedDescription
            }
        }
    }

    /// Exposed for deterministic restoration/quit checks; ordinary editing need not wait.
    func waitForRestoration() async {
        for task in Array(restorations.values) { await task.value }
    }

    /// A terminal transfer must not remove a Space before its buffers have been restored.
    func canReleaseSpace(_ sourceSpace: String) async -> Bool {
        await waitForRestoration()
        guard !failedRestorations.contains(WorkspaceSessionPersistence.key(for: sourceSpace)),
              !documents.contains(where: { $0.space == sourceSpace }) else { return false }
        do {
            if let persistence, try await persistence.hasPersistedDocuments(in: sourceSpace) { return false }
        } catch { return false }
        // A window can open a document while the disk check is suspended.
        return !documents.contains { $0.space == sourceSpace }
    }

    private func schedulePersistence(immediately: Bool = false) {
        guard persistence != nil else { return }
        changeRevision &+= 1
        guard !applyingRestoration, !switchingSpace else { return }
        persistenceTask?.cancel()
        let delay = immediately ? 0 : backupDelay
        persistenceTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled, let self else { return }
                try await self.flushPersistence()
            } catch is CancellationError {
                // A newer edit owns the next snapshot.
            } catch { self?.persistenceError = error.localizedDescription }
        }
    }

    /// Capture the latest buffer state after restoration, then await ordered disk writes.
    /// A window disappearing also calls this, retaining its store until writes complete.
    func flushPersistence() async throws {
        guard let persistence else { return }
        persistenceTask?.cancel()
        persistenceTask = nil
        await waitForRestoration()
        guard failedRestorations.isEmpty else {
            throw WorkspaceFileError.message(persistenceError ?? "Could not restore editor session")
        }
        while true {
            let revision = changeRevision
            for (key, space) in managedSpaces.sorted(by: { $0.key < $1.key }) {
                let snapshot = WorkspaceSessionSnapshot(space: space, activeDocument: activeBySpace[key],
                    documents: documents.filter { $0.space == space }.map(WorkspaceDocumentSnapshot.init),
                    discardedBackups: discardedBySpace[key] ?? [])
                var scopedSnapshot = snapshot
                if legacyImports.contains(key) { scopedSnapshot.legacyImportCompleted = true }
                try await persistence.save(scopedSnapshot, owner: persistenceOwner)
                discardedBySpace[key]?.subtract(snapshot.discardedBackups)
            }
            // An edit or in-flight file save may finish while disk I/O is running. Quit and
            // window close must wait for that newer state as well, not just the first snapshot.
            if revision == changeRevision { return }
        }
    }

    var visibleDocuments: [WorkspaceDocument] {
        documents.filter { $0.space == space }
    }

    /// The scroll memory of an open document's Markdown or notebook preview.
    func previewScroll(for backupID: UUID) -> PreviewScrollMemory {
        if let memory = previewScrolls[backupID] { return memory }
        let memory = PreviewScrollMemory()
        previewScrolls[backupID] = memory
        return memory
    }

    /// Closing a tab, or a preview tab showing another file, ends its document's memory.
    /// Runs on every change of `documents`, keystrokes included: it allocates nothing, and only
    /// Markdown and notebook documents have a memory.
    private func forgetClosedPreviewScrolls() {
        for id in previewScrolls.keys where !documents.contains(where: { $0.backupID == id }) {
            previewScrolls[id] = nil
        }
    }

    /// Where a document's editor is scrolled; changes the documents only when it moved.
    func recordScroll(_ id: String, position: CGPoint, anchor: EditorScrollAnchor?) {
        guard let index = documents.firstIndex(where: { $0.id == id }),
              documents[index].scrollPosition != position || documents[index].scrollAnchor != anchor else { return }
        documents[index].recordScroll(position, anchor: anchor)
    }

    /// Replaces `range` of a document's text with `text` while its text is still at `revision`,
    /// as undoing an edit made outside its editor does, and returns the new revision; a shown
    /// editor takes the new text as from a reload. Nil when the document is closed or its text
    /// changed since, so an undo never loses later edits.
    @discardableResult
    func replaceText(_ id: String, in range: NSRange, with text: String, ifRevision revision: Int) -> Int? {
        guard let index = documents.firstIndex(where: { $0.id == id }), documents[index].textRevision == revision else {
            return nil
        }
        let current = documents[index].text as NSString
        guard NSMaxRange(range) <= current.length else { return nil }
        documents[index].text = current.replacingCharacters(in: range, with: text)
        documents[index].diskReload = UUID()
        return documents[index].textRevision
    }

    func document(_ id: String) -> WorkspaceDocument? {
        documents.first { $0.id == id }
    }

    /// Where the tab with this `backupID` is. `backupID` is unique among the open tabs (a restore skips one that is open, and
    /// Save keeps it), and a comparison of UUIDs builds nothing, unlike `id`, a string made on each read. `hint` is the
    /// place the caller last knew it at, tried first, so the usual read is one subscript (#492).
    func position(ofBackupID backupID: UUID, hint: Int) -> Int? {
        if documents.indices.contains(hint), documents[hint].backupID == backupID { return hint }
        return documents.firstIndex { $0.backupID == backupID }
    }

    /// The tab that has this `backupID`, as it is now; nil when it is closed. It does not compare `id`, a string built on each
    /// read (on SSH it hashes the machine's profile) while a body reads hundreds of times: a stale view whose tab became
    /// another file reads that tab's current state, which is harmless, and `replace` still rejects its writes.
    func document(backupID: UUID, hint: Int) -> WorkspaceDocument? {
        position(ofBackupID: backupID, hint: hint).map { documents[$0] }
    }

    /// Writes `document` over its tab, whichever place it has now, if that tab is still the one with `id` (the document's
    /// own by default); false, and nothing written, when it is closed or is another file now (never another tab's).
    @discardableResult
    func replace(_ document: WorkspaceDocument, id: String? = nil, hint: Int = -1) -> Bool {
        // Computed once: `id` is a string built on each read (on SSH it hashes the machine's profile).
        let expected = id ?? document.id
        guard let index = position(ofBackupID: document.backupID, hint: hint),
              documents[index].id == expected else { return false }
        documents[index] = document
        return true
    }

    /// Shows another Space's tabs; the previous Space's stay open, hidden, until it is shown
    /// again. Documents opened before any Space was known join the first one shown.
    func showSpace(_ space: String?, legacySpace: String? = nil, machine: HerdrMachineProfile? = nil) {
        if let legacySpace, let machine {
            // Preserve in-memory dirty tabs too; never move a document from another SSH target.
            for index in documents.indices where documents[index].space == legacySpace &&
                documents[index].location.machine?.id == machine.id &&
                documents[index].location.machine?.target == machine.target &&
                documents[index].location.session == machine.session {
                let selected = activeID == documents[index].id
                documents[index].space = space
                if selected { activeID = documents[index].id }
            }
        }
        restoreSpace(space, legacySpace: legacySpace, machine: machine)
        guard space != self.space else { return }
        diskComparison = nil
        switchingSpace = true
        defer { switchingSpace = false; schedulePersistence() }
        if self.space == nil, space != nil {
            for index in documents.indices where documents[index].space == nil {
                let previousID = documents[index].id
                documents[index].space = space
                if activeID == previousID { activeID = documents[index].id }
            }
        }
        self.space = space
        let key = WorkspaceSessionPersistence.key(for: space)
        if let activeID, document(activeID)?.space == space {
            activeBySpace[key] = document(activeID)?.backupID
        } else {
            activeID = activeBySpace[key].flatMap { id in visibleDocuments.first { $0.backupID == id }?.id }
                ?? (searchActiveSpaces.contains(key) ? WorkspaceSearchModel.tabID : nil)
        }
    }

    /// The Search tab was closed: no Space returns to it.
    func forgetSearchTab() {
        searchActiveSpaces.removeAll()
    }

    enum TransitionIntent { case showTerminal, restoreDocument }

    func transition(targetContextID: String, targetSpace: String?, intent: TransitionIntent,
                    legacyContextID: String? = nil, machine: HerdrMachineProfile? = nil) {
        let key = targetSpace.map { "\(targetContextID)|\($0)" }
        let legacy = legacyContextID.flatMap { context in targetSpace.map { "\(context)|\($0)" } }
        showSpace(key, legacySpace: legacy, machine: machine)
        if intent == .showTerminal { activeID = nil }
    }

    /// Opens a document, or activates it when it is already open. A preview replaces the
    /// previous preview unless that one has unsaved edits. `reviewRoot` is the Review a file outside its folder was opened
    /// from (#489): it is part of the tab's identity, so it names the tab, and an open one is not changed by it.
    func open(_ kind: WorkspaceDocumentKind, path: String, at location: WorkspaceFileLocation,
              reveal: WorkspaceDocumentReveal? = nil, commit: String? = nil, originalPath: String? = nil,
              scope: WorkspaceDiffScope? = nil, preview: Bool = false, focus: Bool = false, reviewRoot: String? = nil) {
        // A big jump to a file (Go to File, a symbol, a result, a click in the terminal, Review's open at line) leaves a
        // place to come back to; opening from the explorer passes neither a focus nor a reveal and records nothing (#453).
        if kind == .file, focus || reveal != nil { recordJump() }
        var document = WorkspaceDocument(space: space, location: location, path: path, kind: kind, reviewRoot: reviewRoot)
        document.reveal = reveal
        if focus { document.focusRequest = UUID() }
        if let scope { document.diffScope = scope }
        document.commit = commit
        document.originalPath = originalPath
        document.isPreview = preview
        if let index = documents.firstIndex(where: { $0.id == document.id }) {
            if let reveal { documents[index].reveal = reveal }
            if focus { documents[index].focusRequest = UUID() }
            if let scope, documents[index].diffPatches.isEmpty || documents[index].diffPatches[scope] != nil {
                documents[index].diffScope = scope
            }
            if !preview { documents[index].isPreview = false }
            activeID = document.id
            return
        }
        if preview, let index = documents.firstIndex(where: { $0.isPreview && $0.space == space }) {
            if documents[index].isDirty {
                documents[index].isPreview = false
            } else {
                documents[index] = document
                activeID = document.id
                load(document.id)
                return
            }
        }
        documents.append(document)
        activeID = document.id
        load(document.id)
    }

    /// Find in a diff tab: it is not searched, and a notice says where to search (#454).
    func showFindNotice(_ id: String) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].findNoticeAt = Date()
        EditorAnnouncement.post(EditorFindNotice.reviewText)
    }

    // MARK: Jump history (#453)

    private var jumpKey: String { WorkspaceSessionPersistence.key(for: space) }

    /// Whether a place's tab is open in this Space.
    private func isOpenInSpace(_ id: String) -> Bool {
        document(id).map { $0.space == space && Self.jumpKinds.contains($0.kind) } ?? false
    }

    /// Where the person is: the active tab, or, with a terminal shown, the last tab that was active and is still open, with
    /// the cursor it left. A file has a line and a column; a review, change or commit tab has none.
    func currentPlace() -> EditorJumpPlace? {
        var id: String? = lastActiveDocumentIDs[jumpKey]
        if let activeID, let active = document(activeID), Self.jumpKinds.contains(active.kind) { id = activeID }
        guard let id, isOpenInSpace(id), let document = document(id) else { return nil }
        guard document.kind == .file else { return EditorJumpPlace(documentID: id, line: nil, column: nil) }
        let position = document.metadata.position(at: document.cursorPositions.first?.range.location ?? 0)
        return EditorJumpPlace(documentID: id, line: position.line, column: position.column)
    }

    /// Notes the place the person is at, just before a big jump.
    func recordJump() {
        walkLanding = nil
        guard let place = currentPlace() else { return }
        jumpHistories[jumpKey, default: EditorJumpHistory()].record(origin: place)
        jumpsChanged?()
    }

    /// One step of Next/Previous Change, which lands on `line`: the first step of a walk records where it started, and the
    /// steps that follow from where the last one landed do not add entries of their own.
    func recordWalk(landingOn line: Int) {
        let landing = currentPlace().map { EditorJumpPlace(documentID: $0.documentID, line: line, column: 1) }
        if let walkLanding, let current = currentPlace(), walkLanding.isSame(as: current) {
            self.walkLanding = landing
            return
        }
        recordJump()
        walkLanding = landing
    }

    var canGoBackInHistory: Bool {
        guard let current = currentPlace() else { return false }
        return jumpHistories[jumpKey]?.canGoBack(from: current, isOpen: { isOpenInSpace($0) }) == true
    }

    var canGoForwardInHistory: Bool {
        guard let current = currentPlace() else { return false }
        return jumpHistories[jumpKey]?.canGoForward(from: current, isOpen: { isOpenInSpace($0) }) == true
    }

    /// Shows the previous place of the Space's history: its tab, with the cursor at its line and column. Returns false when
    /// there is none. The move is the history's own and records nothing.
    @discardableResult
    func goBackInHistory() -> Bool {
        guard let current = currentPlace(), var history = jumpHistories[jumpKey],
              let target = history.back(from: current, isOpen: { isOpenInSpace($0) }) else { return false }
        return show(target, in: history)
    }

    @discardableResult
    func goForwardInHistory() -> Bool {
        guard let current = currentPlace(), var history = jumpHistories[jumpKey],
              let target = history.forward(from: current, isOpen: { isOpenInSpace($0) }) else { return false }
        return show(target, in: history)
    }

    private func show(_ target: EditorJumpPlace, in history: EditorJumpHistory) -> Bool {
        guard let index = documents.firstIndex(where: { $0.id == target.documentID }) else { return false }
        jumpHistories[jumpKey] = history
        walkLanding = nil
        // A tab with no line is only shown. A Markdown file in its preview is shown as it is, its mode unchanged, and the
        // cursor is placed only where the source is (a reveal left pending would move it later, out of the blue).
        if let line = target.line, !(documents[index].supportsPreview && documents[index].markdownMode == .preview) {
            // By absolute range, as Go to Line does: `WorkspaceDocumentReveal.line` counts LF lines only. A line the text no
            // longer has goes to the last one, a column past its end to its end.
            let metadata = documents[index].metadata
            let text = documents[index].text as NSString
            let lineNumber = min(max(line, 1), max(metadata.lineStarts.count, 1))
            if let range = metadata.contentRange(ofLine: lineNumber, in: text) {
                let location = range.location + min(max((target.column ?? 1) - 1, 0), range.length)
                documents[index].reveal = WorkspaceDocumentReveal(line: lineNumber, range: nil,
                                                                  absoluteRange: NSRange(location: location, length: 0))
                documents[index].focusRequest = UUID()
            }
        }
        activeID = target.documentID
        jumpsChanged?()
        return true
    }

    /// Opens a new empty file, "Untitled-N", as a regular tab of the current Space and focuses
    /// it. N is the lowest number no untitled tab of the Space uses, as in VS Code. Nothing is
    /// written until it is saved, which asks where (see `saveUntitled`).
    @discardableResult
    func newUntitled(at location: WorkspaceFileLocation) -> String {
        let used = Set(documents.filter { $0.space == space }.compactMap(\.untitledNumber))
        let number = (1...).first { !used.contains($0) }!
        var document = WorkspaceDocument(space: space, location: location, path: "", kind: .file)
        document.untitledNumber = number
        document.isLoading = false
        document.focusRequest = UUID()
        documents.append(document)
        activeID = document.id
        return document.id
    }

    /// The Space-relative path a Save As field names, or why it cannot be saved there. The
    /// field may also hold an absolute path inside the Space root, or start with `./`.
    nonisolated static func untitledSavePath(_ input: String, root: String) -> Result<String, WorkspaceFileError> {
        var path = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let rootPrefix = root.hasSuffix("/") ? root : root + "/"
        if path.hasPrefix(rootPrefix) { path.removeFirst(rootPrefix.count) }
        while path.hasPrefix("./") { path.removeFirst(2) }
        guard !path.isEmpty, !path.hasSuffix("/") else { return .failure(.message("Enter a file name")) }
        do {
            try WorkspaceFiles.validateRelativePath(path)
            try WorkspaceFiles.validateName((path as NSString).lastPathComponent)
        } catch let error as WorkspaceFileError {
            return .failure(error)
        } catch {
            return .failure(.message(error.localizedDescription))
        }
        return .success(path)
    }

    /// Saves an untitled document as a new file at a Space-relative path, local or over SSH,
    /// creating missing folders and refusing a file that already exists. The tab then becomes
    /// that file's regular tab. Returns the error to show, or nil once saved.
    func saveUntitled(_ id: String, as input: String) async -> String? {
        guard let index = documents.firstIndex(where: { $0.id == id }), documents[index].isUntitled else {
            return "The document is no longer open"
        }
        let document = documents[index]
        guard permitsBackgroundAccess(document.location) else { return "Connection closed. Save a copy from Connections instead." }
        let path: String
        switch Self.untitledSavePath(input, root: document.location.root) {
        case .success(let value): path = value
        case .failure(let failure): return failure.localizedDescription
        }
        guard !WorkspacePDF.supports(path) else { return "PDF files can only be previewed; choose a text file extension" }
        guard !WorkspaceImage.supports(path) else { return "Image files can only be previewed; choose a text file extension" }
        let (text, location) = (document.text, document.location)
        let access = connectionToken(location)
        documents[index].isSaving = true
        let result = await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            Result { () throws -> String in
                try access.check()
                try WorkspaceFiles.createFile(path, at: location)
                return try WorkspaceFiles.save(text, path: path, expectedVersion: WorkspaceFiles.gitBlobHash(Data()),
                                               at: location)
            }
        }
        guard let currentIndex = documents.firstIndex(where: { $0.id == id }) else { return nil }
        documents[currentIndex].isSaving = false
        switch result {
        case .success(let version):
            var saved = WorkspaceDocument(space: document.space, location: location, path: path, kind: .file)
            saved.backupID = document.backupID
            saved.cursorPositions = documents[currentIndex].cursorPositions
            saved.scrollPosition = documents[currentIndex].scrollPosition
            saved.scrollAnchor = documents[currentIndex].scrollAnchor
            saved.syntaxOverride = documents[currentIndex].syntaxOverride
            // Edits made while saving stay unsaved.
            saved.text = documents[currentIndex].text
            saved.savedText = text
            saved.version = version
            saved.isLoading = false
            saved.markdownMode = .source
            saved.focusRequest = UUID()
            // A tab left open on a file of that name that had been deleted gives way.
            documents.removeAll { $0.id == saved.id }
            guard let replaced = documents.firstIndex(where: { $0.id == id }) else { return nil }
            documents[replaced] = saved
            if activeID == id { activeID = saved.id }
            schedulePersistence(immediately: true)
            return nil
        case .failure(let failure):
            return failure.localizedDescription
        }
    }

    /// Moves a tab of the current Space to `insertIndex`, a gap between its tabs (0 is before the
    /// first, `count` after the last), as Herdr's `tab.move` places terminal tabs.
    func move(_ id: String, to insertIndex: Int) {
        var visible = visibleDocuments
        guard let from = visible.firstIndex(where: { $0.id == id }), (0...visible.count).contains(insertIndex),
              insertIndex != from, insertIndex != from + 1 else { return }
        let document = visible.remove(at: from)
        visible.insert(document, at: insertIndex > from ? insertIndex - 1 : insertIndex)
        // Other Spaces' tabs keep their places; the shown ones fill their own slots in the new order.
        var next = visible.makeIterator()
        documents = documents.map { $0.space == space ? next.next()! : $0 }
    }

    /// The files at a location shown in the current Space, most recently first.
    func recentPaths(at location: WorkspaceFileLocation) -> [String] {
        recentFiles.filter { $0.space == space && $0.location == location.identity }.map(\.path)
    }

    private func remember(_ document: WorkspaceDocument) {
        recentFiles.removeAll {
            $0.space == document.space && $0.location == document.location.identity && $0.path == document.path
        }
        recentFiles.insert((document.space, document.location.identity, document.path), at: 0)
        if recentFiles.count > 200 { recentFiles.removeLast() }
    }

    /// Turns a preview into a regular tab that later previews do not replace.
    func keepOpen(_ id: String) {
        guard let index = documents.firstIndex(where: { $0.id == id }), documents[index].isPreview else { return }
        documents[index].isPreview = false
    }

    /// Editing a preview keeps it open, so later previews never replace unsaved work.
    func keepEditedPreviewsOpen() {
        for index in documents.indices where documents[index].isPreview && documents[index].isDirty {
            documents[index].isPreview = false
        }
    }

    /// Reads a document's file, diff or commit diff from disk or over SSH.
    @discardableResult
    func load(_ id: String) -> (request: UUID, task: Task<Void, Never>)? {
        guard let initialIndex = documents.firstIndex(where: { $0.id == id }) else { return nil }
        // A review reads its worktree itself (`ReviewSession`); there is no file to open.
        if documents[initialIndex].kind == .review {
            documents[initialIndex].isLoading = false
            documents[initialIndex].version = ""
            return nil
        }
        guard permitsBackgroundAccess(documents[initialIndex].location) else {
            if documents[initialIndex].version == nil && !documents[initialIndex].isUntitled {
                deferredInitialLoads.insert(documents[initialIndex].backupID)
            }
            return nil
        }
        let resuming = deferredInitialLoads.remove(documents[initialIndex].backupID) != nil
        if resuming {
            documents[initialIndex].isLoading = true
            documents[initialIndex].error = nil
        }
        let request = UUID()
        documents[initialIndex].loadRequest = request
        loadsInFlight.insert(request)
        let document = documents[initialIndex]
        let (kind, path, location) = (document.kind, document.path, document.location)
        let access = connectionToken(location)
        let (commit, originalPath) = (document.commit, document.originalPath)
        let isPDF = document.isPDF
        let isImage = document.isImage
        let start = TerminalPipelineMetrics.now()
        let task = Task {
            defer {
                TerminalPipelineMetrics.spanShown("open-\(kind)", start: start, detail: location.isLocal ? "local" : "ssh")
            }
            let result = await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
                Result { () throws -> LoadedContents in
                    try access.check()
                    if kind == .commit, let commit {
                        return .text(WorkspaceFileContents(text: try WorkspaceFiles.commitDiff(
                            commit, path: path, originalPath: originalPath, at: location), version: ""))
                    }
                    if kind == .change {
                        let patches = try WorkspaceFiles.diff(path, originalPath: originalPath, at: location)
                        return .text(WorkspaceFileContents(text: patches[.all] ?? "", version: "", patches: patches))
                    }
                    if isPDF { return .pdf(try WorkspacePDF.read(path, at: location)) }
                    if isImage { return .image(try WorkspaceImage.read(path, at: location)) }
                    return .text(try WorkspaceFiles.read(path, at: location))
                }
            }
            var oversizedBytes: Int?
            if location.isLocal, case .failure(WorkspaceFileError.fileTooLarge) = result {
                oversizedBytes = await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
                    Self.localSize(path, at: location)
                }
            }
            loadsInFlight.remove(request)
            guard let index = documents.firstIndex(where: { $0.id == id && $0.loadRequest == request }) else { return }
            documents[index].isLoading = false
            if case .failure(let failure) = result, failure is CancellationError, !access.isValid,
               documents[index].version == nil, !documents[index].isUntitled {
                deferredInitialLoads.insert(documents[index].backupID)
                documents[index].error = nil
                // Access may have returned while this cancelled read was still queued.
                resumeDeferredInitialLoads()
                return
            }
            if case .success = result {
                documents[index].diskState = .current
                documents[index].asksToOverwrite = false
                documents[index].overwriteVersion = nil
                documents[index].isBinary = false
                documents[index].oversizedFile = nil
                documents[index].diffPlaceholder = nil
            }
            switch result {
            case .success(.pdf(let content)):
                if let pdf = documents[index].pdf {
                    pdf.replace(with: content.document)
                } else {
                    documents[index].pdf = PDFPreviewModel(document: content.document)
                }
                documents[index].version = content.version
                documents[index].error = nil
            case .success(.image(let content)):
                if let image = documents[index].image {
                    image.replace(with: content)
                } else {
                    documents[index].image = ImagePreviewModel(contents: content)
                }
                documents[index].version = content.version
                documents[index].error = nil
            case .success(.text(let content)):
                // A slow local/SSH read must not replace work entered after it started.
                if documents[index].text != document.text, kind == .file, let previous = document.version,
                   previous != content.version {
                    // Typed during the read: the edits start from the previous version, so a save
                    // asks before overwriting the newer file.
                    markChanged(index, version: content.version)
                } else {
                    var replaced: String?
                    if documents[index].text == document.text, documents[index].text != content.text,
                       !(resuming && document.isDirty) {
                        replaced = documents[index].savedText
                        documents[index].text = content.text
                        documents[index].diskReload = UUID()
                    }
                    documents[index].savedText = content.text
                    documents[index].version = content.version
                    // What the person last saw is the text this read replaced: the baseline of "Changed on disk".
                    if let replaced {
                        recordReload(id, backupID: document.backupID, previous: replaced, isFirstRead: document.version == nil)
                    }
                }
                documents[index].diffPatches = content.patches
                documents[index].error = nil
                let length = (documents[index].text as NSString).length
                documents[index].cursorPositions = documents[index].cursorPositions.map { position in
                    guard position.range.location != NSNotFound else { return position }
                    let start = min(max(position.range.location, 0), length)
                    return .init(range: NSRange(location: start, length: min(max(position.range.length, 0), length - start)))
                }
                if content.patches[documents[index].diffScope] == nil { documents[index].diffScope = .all }
            case .failure(WorkspaceFileError.folder) where kind == .file && document.version == nil
                && !documents[index].isDirty:
                // Never read, so nothing is lost: the explorer shows the folder instead.
                close(id, force: true)
                NotificationCenter.default.post(name: WorkspaceFiles.folderOpenedAsFile, object: location.identity,
                                                userInfo: ["path": path])
            case .failure(WorkspaceFileError.binary) where kind == .file && !documents[index].isDirty:
                documents[index].isBinary = true
                documents[index].oversizedFile = nil
                documents[index].report(WorkspaceFileError.binary.localizedDescription, from: .load)
            case .failure(WorkspaceFileError.outputTooLarge) where kind == .change || kind == .commit:
                // The diff is over the read limit: the tab opens on the review's placeholder, not an error.
                documents[index].isBinary = false
                documents[index].oversizedFile = nil
                documents[index].diffPlaceholder = DiffFilePlaceholder.tooLarge(
                    DiffFilePlaceholder.sizeText(bytes: WorkspaceFiles.maximumDiffBytes))
                documents[index].version = ""
                documents[index].report(nil, from: .load)
            case .failure(let failure):
                documents[index].isBinary = false
                documents[index].oversizedFile = (failure as? WorkspaceFileError) == .fileTooLarge
                    ? WorkspaceOversizedFile(bytes: oversizedBytes) : nil
                documents[index].report(failure.localizedDescription, from: .load)
            }
        }
        return (request, task)
    }

    private nonisolated static func localSize(_ path: String, at location: WorkspaceFileLocation) -> Int? {
        guard let url = try? WorkspaceFiles.localFileURL(path, root: location.root),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return (attributes[.size] as? NSNumber)?.intValue
    }

    /// Saves a file with unsaved edits, or recreates one deleted on disk. A file changed on disk
    /// since it was read is not overwritten: the document asks first (`asksToOverwrite`), and
    /// `overwrite` saves over it.
    /// Returns whether a write started: false when the save was refused (one is in flight, the machine cannot be reached, the
    /// tab is not editable or has nothing to save) or stopped to ask about a file that changed on disk. `onSaved` runs only
    /// after a write that succeeded.
    @discardableResult
    func save(_ id: String, onSaved: @escaping () -> Void = {}) -> Bool {
        save(id, overwriting: false, onSaved: onSaved)
    }

    /// `overwriting` writes the buffer even without edits, as Overwrite does for a tab whose
    /// deleted file came back with other contents.
    @discardableResult
    private func save(_ id: String, overwriting: Bool, onSaved: @escaping () -> Void) -> Bool {
        guard let index = documents.firstIndex(where: { $0.id == id }),
              permitsBackgroundAccess(documents[index].location),
              documents[index].isEditable, !documents[index].isUntitled, !documents[index].isSaving,
              let version = documents[index].version,
              documents[index].isDirty || documents[index].isDeletedOnDisk || overwriting else { return false }
        if case .changed(let current) = documents[index].diskState {
            documents[index].asksToOverwrite = true
            documents[index].overwriteVersion = current
            return false
        }
        let document = documents[index]
        let recreate = document.isDeletedOnDisk
        let access = connectionToken(document.location)
        documents[index].error = nil
        documents[index].isSaving = true
        Task {
            let result = await WorkspaceFiles.blocking(at: document.location, priority: .userInitiated) {
                () -> Result<String, any Error> in
                guard access.isValid else { return .failure(CancellationError()) }
                var created = false
                do {
                    if recreate {
                        // Checked first, so a file too large to save does not leave an empty one.
                        guard document.text.utf8.count <= WorkspaceFiles.fileByteLimit(for: document.path) else {
                            throw WorkspaceFileError.message("File is too large")
                        }
                        // Refuses a file something else created meanwhile, which then asks to overwrite.
                        try WorkspaceFiles.createFile(document.path, at: document.location)
                        created = true
                        return .success(try WorkspaceFiles.save(document.text, path: document.path,
                            expectedVersion: WorkspaceFiles.gitBlobHash(Data()), at: document.location))
                    }
                    return .success(try WorkspaceFiles.save(document.text, path: document.path,
                                                            expectedVersion: version, at: document.location))
                } catch {
                    // Whether it failed because the file changed or went away.
                    let disk = WorkspaceFiles.diskVersions([document.path], at: document.location)[document.path]
                    return .failure(SaveFailure(message: error.localizedDescription, disk: disk, created: created))
                }
            }
            guard let currentIndex = documents.firstIndex(where: { $0.id == id && $0.backupID == document.backupID }) else { return }
            documents[currentIndex].isSaving = false
            switch result {
            case .success(let nextVersion):
                documents[currentIndex].version = nextVersion
                documents[currentIndex].savedText = document.text
                // Saving is the person's own write: whatever changed on disk before it has been dealt with.
                documents[currentIndex].unseen = nil
                documents[currentIndex].error = nil
                documents[currentIndex].diskState = .current
                documents[currentIndex].asksToOverwrite = false
                documents[currentIndex].overwriteVersion = nil
                bringCleanTwinsAlong(of: currentIndex)
                schedulePersistence(immediately: true)
                onSaved()
            case .failure(let error):
                let failure = error as? SaveFailure ?? SaveFailure(message: error.localizedDescription, disk: nil, created: false)
                switch failure.disk {
                case .present(let current) where failure.created && current == WorkspaceFiles.gitBlobHash(Data()):
                    // Recreated empty, then the write failed: the edits now stand against that file.
                    documents[currentIndex].version = current
                    documents[currentIndex].savedText = ""
                    documents[currentIndex].diskState = .current
                    documents[currentIndex].report(failure.message, from: .save)
                case .present(let current) where current != version || recreate:
                    if recreate { keepAsUnsaved(currentIndex) }
                    markChanged(currentIndex, version: current)
                    // Overwrite answered about another version: asking the same question again
                    // would read as a missed click, so say why nothing was saved, as `overwrite` does.
                    documents[currentIndex].asksToOverwrite = !overwriting
                    documents[currentIndex].overwriteVersion = overwriting ? nil : current
                    documents[currentIndex].report(overwriting ? Self.changedAgainMessage : nil, from: .changedAgain)
                case .missing:
                    documents[currentIndex].diskState = .deleted
                    documents[currentIndex].report(failure.message, from: .save)
                default:
                    documents[currentIndex].report(failure.message, from: .save)
                }
            }
        }
        return true
    }

    /// The other tabs of the file just saved at `index`, at the same location (a file opened from a Review and from elsewhere is
    /// two tabs, #489), take what was saved when they have no edits of their own: the write is the person's, so it is no
    /// "changed on disk" for them. One with edits is left to the disk check, which marks it changed and offers Keep Mine.
    private func bringCleanTwinsAlong(of index: Int) {
        let saved = documents[index]
        for twin in documents.indices where twin != index {
            let other = documents[twin]
            guard other.kind == .file, !other.isUntitled, other.isEditable, other.path == saved.path,
                  other.location.identity == saved.location.identity, !other.isDirty, !other.isLoading, !other.isSaving,
                  other.version != nil, !loadsInFlight.contains(other.loadRequest) else { continue }
            // A reload that started before the save is not cut short: it lands on its own and finds the file as it is.
            documents[twin].text = saved.savedText
            documents[twin].savedText = saved.savedText
            let length = (saved.savedText as NSString).length
            documents[twin].cursorPositions = other.cursorPositions.map { position in
                guard position.range.location != NSNotFound else { return position }
                let start = min(max(position.range.location, 0), length)
                return .init(range: NSRange(location: start, length: min(max(position.range.length, 0), length - start)))
            }
            documents[twin].version = saved.version
            documents[twin].unseen = nil
            documents[twin].error = nil
            documents[twin].diskState = .current
            documents[twin].asksToOverwrite = false
            documents[twin].overwriteVersion = nil
            documents[twin].diskReload = UUID()
        }
    }

    /// Makes a tab whose file was deleted count as unsaved, so a file that comes back at its
    /// path neither replaces its text nor lets it close without asking.
    private func keepAsUnsaved(_ index: Int) {
        if !documents[index].text.isEmpty && !documents[index].isDirty { documents[index].savedText = "" }
    }

    private struct SaveFailure: Error {
        let message: String
        let disk: WorkspaceDiskVersion?
        let created: Bool
    }

    /// The file on disk is `version`, which the tab did not read: marks it, and records when that was seen unless
    /// it is the version already marked (#451).
    private func markChanged(_ index: Int, version: String) {
        guard documents[index].diskState != .changed(version: version) else { return }
        documents[index].diskState = .changed(version: version)
        documents[index].diskChangedAt = clock()
    }

    /// Keeps the edits of a document whose file changed on disk. The tab stays marked as changed, so its next
    /// save asks before it overwrites that file (`asksToOverwrite`), and the banner is hidden only while the disk
    /// is the version kept over; a further change brings it back. Without edits to keep, it reloads the file
    /// instead.
    func keepEdits(_ id: String) {
        guard let index = documents.firstIndex(where: { $0.id == id }),
              case .changed(let current) = documents[index].diskState else { return }
        documents[index].asksToOverwrite = false
        documents[index].overwriteVersion = nil
        if documents[index].errorSource == .changedAgain { documents[index].error = nil }
        guard documents[index].isDirty else {
            load(id)
            return
        }
        let now = clock()
        documents[index].kept = EditorKeptEdits(overVersion: current, keptAt: now, changedAt: documents[index].diskChangedAt ?? now)
    }

    /// Saves a document over the newer file on disk, as asked by `asksToOverwrite`. Only the
    /// version the question was about is overwritten: when the file changed again while it was
    /// shown, nothing is written, and the next save asks about the newer file.
    func overwrite(_ id: String, onSaved: @escaping () -> Void = {}) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        let asked = documents[index].overwriteVersion
        documents[index].asksToOverwrite = false
        documents[index].overwriteVersion = nil
        if case .changed(let current) = documents[index].diskState {
            if let asked, asked != current {
                documents[index].report(Self.changedAgainMessage, from: .changedAgain)
                return
            }
            documents[index].version = current
            documents[index].diskState = .current
        }
        save(id, overwriting: true, onSaved: onSaved)
    }

    static let changedAgainMessage = "The file changed on disk again while you were asked, so nothing was saved. Save again to decide about the newer file."

    /// Leaves a document unsaved, as Cancel does when its save asked to overwrite a newer file.
    func cancelOverwrite(_ id: String) {
        guard let index = documents.firstIndex(where: { $0.id == id }), documents[index].asksToOverwrite else { return }
        documents[index].asksToOverwrite = false
        documents[index].overwriteVersion = nil
    }

    /// The tabs with unsaved changes, as machine and absolute path: what the review compares with its files.
    var unsavedFiles: [(machine: String?, absolute: String)] {
        documents.filter { $0.kind == .file && $0.isDirty }.map { ($0.location.machine?.id, $0.location.absolutePath($0.path)) }
    }

    /// After a review's discard wrote files: a clean tab of one reloads at once, but only if its saved text is exactly
    /// what the discard replaced (`replaced`, from the plan read), so a tab that already shows something else is not
    /// overwritten by a stale guess. Tabs are matched by canonical path, whichever root they were opened through.
    func reloadAfterDiscard(_ files: [ReviewChangedFile], in worktree: WorkspaceFileLocation,
                            resolve: @escaping (String) -> String = ReviewTabPaths.localResolver) {
        for file in files {
            guard let replaced = file.replaced else { continue }
            for document in documents where document.kind == .file && !document.isUntitled && !document.isDirty && document.version != nil {
                let resolver: (String) -> String = document.location.isLocal ? resolve : ReviewTabPaths.standardized
                guard ReviewTabPaths.isSameFile(tab: (document.location.machine?.id, document.location.absolutePath(document.path)),
                                                root: worktree.root, machine: worktree.machine?.id, path: file.path, resolve: resolver),
                      Data(document.savedText.utf8) == replaced else { continue }
                _ = load(document.id)
            }
        }
    }

    /// Reads the file again, discarding unsaved edits. Also Try Again after a failed read.
    func revert(_ id: String) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].asksToOverwrite = false
        documents[index].overwriteVersion = nil
        // The old error goes at once, so a second failure reads as a new one. A closed
        // connection reads nothing, so it keeps what it shows.
        if permitsBackgroundAccess(documents[index].location) {
            if documents[index].version == nil && !documents[index].isUntitled {
                documents[index].isLoading = true
                documents[index].isBinary = false
            }
            documents[index].error = nil
        }
        load(id)
    }

    /// Closes a document. Unsaved edits need `force`; without it nothing closes and this
    /// returns false so the caller can ask first.
    @discardableResult
    func close(_ id: String, force: Bool = false) -> Bool {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return true }
        if documents[index].isDirty && !force { return false }
        let key = WorkspaceSessionPersistence.key(for: documents[index].space)
        deferredInitialLoads.remove(documents[index].backupID)
        discardedBySpace[key, default: []].insert(documents[index].backupID)
        closedBeforeRestoration.insert(id)
        documents.remove(at: index)
        if diskComparison?.documentID == id { diskComparison = nil }
        if activeID == id { activeID = nil }
        schedulePersistence(immediately: true)
        return true
    }

    /// Whether a file has unsaved edits in an open tab.
    func hasUnsavedEdits(at location: WorkspaceFileLocation, path: String) -> Bool {
        documents.contains {
            $0.kind == .file && $0.isDirty && $0.path == path && $0.location.identity == location.identity
        }
    }

    // MARK: Changes made outside the editor

    private var diskChecks: [String: Task<Void, Never>] = [:]
    private var queuedDiskChecks: Set<String> = []
    private typealias RecordReload = (UUID, Task<Void, Never>) -> Void
    /// Reads started by `load` and not finished: a check meanwhile must not start another, which
    /// would supersede it, so that a read slower than the poll would never finish.
    private var loadsInFlight: Set<UUID> = []
    /// When each location was last checked other than by `pollRemoteDisk`, e.g. after the
    /// explorer's own poll of its Space reloaded it.
    private var checkedElsewhere: [String: ContinuousClock.Instant] = [:]
    /// SSH locations whose last checks failed, as an unreachable machine or a refused key do,
    /// with how many failed in a row and when the poll tries again.
    private var unreachable: [String: (failures: Int, retry: ContinuousClock.Instant)] = [:]
    /// The explorer's FSEvents stream can report a change seconds late, so this Mac's open files
    /// are also watched one by one. Absolute paths, with the locations they are open at.
    private var openFileWatcher: WorkspaceOpenFileWatcher?
    private var watchedFiles: [String: Set<String>] = [:]

    /// Runs on every change to `documents`, also per keystroke, so it compares a few paths only.
    private func watchOpenFiles() {
        guard let openFileWatcher else { return }
        var files: [String: Set<String>] = [:]
        for document in documents where document.kind == .file && !document.isUntitled && document.location.isLocal {
            files[document.location.absolutePath(document.path), default: []].insert(document.location.identity)
        }
        guard files != watchedFiles else { return }
        watchedFiles = files
        openFileWatcher.watch(Set(files.keys))
    }

    /// Compares the open files at a location (its `identity`; every location when nil) with the
    /// files on disk, as VS Code and Zed do: a tab without unsaved edits reloads, one with edits
    /// keeps them and is marked `.changed`, and a deleted file keeps its tab, marked `.deleted`.
    /// Each location is checked on its own, so an unreachable machine delays no other; checks
    /// asked for while one of a location runs are made after it.
    @discardableResult
    func checkDisk(at identity: String? = nil) -> Task<Void, Never> {
        let identities = identity.map { [$0] }
            ?? Array(Set(documents.filter { Self.followsDisk($0) && permitsBackgroundAccess($0.location) }.map(\.location.identity)))
        let now = ContinuousClock.now
        for identity in identities { checkedElsewhere[identity] = now }
        let tasks = identities.map { checkDisk(location: $0) }
        return Task { for task in tasks { await task.value } }
    }

    /// No file events come from an SSH machine, and the explorer's poll covers only its own
    /// Space: this compares open files at every SSH location with disk while `isActive`, for as
    /// long as the caller's task runs. Locations with tabs in the shown Space are checked every
    /// `interval`, others every `hiddenInterval`, so a file that keeps changing there, such as a
    /// log, is not read again every few seconds. A location still being checked, as on a slow
    /// machine, or checked otherwise within the last two intervals is skipped; one whose checks keep
    /// failing is tried again after a delay that doubles, up to `maximumRetryDelay`.
    /// On cancellation, waits for the checks and reloads this poll started before returning.
    func pollRemoteDisk(every interval: Duration = .seconds(3), hiddenInterval: Duration = .seconds(30),
                        maximumRetryDelay: Duration = .seconds(60),
                        isActive: @escaping @MainActor () -> Bool) async {
        var polled: [String: ContinuousClock.Instant] = [:]
        var checks: [String: Task<Void, Never>] = [:]
        var reloads: [UUID: Task<Void, Never>] = [:]
        while !Task.isCancelled {
            do { try await Task.sleep(for: interval) } catch { break }
            checks = checks.filter { diskChecks[$0.key] != nil }
            reloads = reloads.filter { loadsInFlight.contains($0.key) }
            guard isActive() else { continue }
            let now = ContinuousClock.now
            let remote = documents.filter { Self.followsDisk($0) && !$0.location.isLocal }
            let shown = Set(remote.filter { $0.space == space }.map(\.location.identity))
            for identity in Set(remote.map(\.location.identity)) where diskChecks[identity] == nil {
                if Task.isCancelled { break }
                // The explorer's poll of its Space checks it after every reload, which takes a while.
                if let checked = checkedElsewhere[identity], now - checked < interval * 2 { continue }
                if !shown.contains(identity), let last = polled[identity], now - last < hiddenInterval { continue }
                if let retry = unreachable[identity]?.retry, now < retry { continue }
                polled[identity] = now
                checks[identity] = checkDisk(location: identity, retryDelay: { failures in
                    min(interval * (1 << min(failures - 1, 16)), maximumRetryDelay)
                }, recordReload: { request, task in
                    reloads[request] = task
                })
            }
        }
        for check in checks.values { await check.value }
        // Checks can start reloads while draining. Keep them separate so a slow read does
        // not prevent another tab at the same location from being checked.
        for reload in reloads.values { await reload.value }
    }

    private func checkDisk(location identity: String,
                           retryDelay: @escaping (Int) -> Duration = { _ in .zero },
                           recordReload: RecordReload? = nil) -> Task<Void, Never> {
        guard let location = documents.first(where: { $0.location.identity == identity })?.location,
              permitsBackgroundAccess(location) else { return Task {} }
        queuedDiskChecks.insert(identity)
        if let running = diskChecks[identity] { return running }
        let task = Task { [weak self] in
            var onReload = recordReload
            while let self, self.queuedDiskChecks.remove(identity) != nil {
                await self.compareWithDisk(at: identity, retryDelay: retryDelay, recordReload: onReload)
                // Requests queued during the first check have their own callers.
                onReload = nil
            }
            self?.diskChecks[identity] = nil
        }
        diskChecks[identity] = task
        return task
    }

    /// Files read from disk and not being read or written right now.
    private static func followsDisk(_ document: WorkspaceDocument) -> Bool {
        document.kind == .file && !document.isUntitled && document.version != nil
            && !document.isLoading && !document.isSaving
    }

    private func compareWithDisk(at identity: String, retryDelay: (Int) -> Duration, recordReload: RecordReload?) async {
        let checked = documents.filter { Self.followsDisk($0) && $0.location.identity == identity }
        guard let location = checked.first?.location, permitsBackgroundAccess(location) else { return }
        let paths = checked.map(\.path)
        let access = connectionToken(location)
        let versions = await WorkspaceFiles.blocking(at: location, priority: .utility) {
            access.isValid ? Optional(WorkspaceFiles.diskVersions(paths, at: location)) : nil
        } ?? [:]
        guard permitsBackgroundAccess(location) else { return }
        // Over SSH, a check that reached the machine has an answer for every valid path.
        if !location.isLocal {
            if versions.isEmpty {
                let failures = (unreachable[identity]?.failures ?? 0) + 1
                unreachable[identity] = (failures, ContinuousClock.now + retryDelay(failures))
            } else {
                unreachable[identity] = nil
            }
        }
        for document in checked {
            // A load or save since the check started knows better.
            guard let disk = versions[document.path],
                  let index = documents.firstIndex(where: { $0.id == document.id && $0.backupID == document.backupID
                      && $0.loadRequest == document.loadRequest && $0.version == document.version }),
                  Self.followsDisk(documents[index]) else { continue }
            switch disk {
            case .present(let current) where current == document.version:
                if documents[index].diskState != .current {
                    documents[index].diskState = .current
                    documents[index].asksToOverwrite = false
                    documents[index].overwriteVersion = nil
                }
            case .present(let current):
                let marked = documents[index].diskState == .changed(version: current)
                // The buffer of a deleted file is the only copy of that text: the other file
                // that came back is no reason to drop it.
                if documents[index].isDeletedOnDisk { keepAsUnsaved(index) }
                if !marked { markChanged(index, version: current) }
                // Also once edits are undone. A reload that failed is not retried until the file
                // changes again.
                if !documents[index].isDirty && !(marked && documents[index].error != nil),
                   !loadsInFlight.contains(documents[index].loadRequest), let reload = load(document.id) {
                    recordReload?(reload.request, reload.task)
                }
            case .missing:
                if documents[index].diskState != .deleted { documents[index].diskState = .deleted }
            }
        }
    }
}
