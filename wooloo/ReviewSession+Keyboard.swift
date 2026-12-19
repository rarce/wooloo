import AppKit

/// The review's keyboard (issue #394): which keyed commands apply, what each does, and where "and Go to Next" lands.
extension ReviewSession {
    /// How long a "go to next" waits for the touched file's patch before giving up.
    static let pendingNextTimeout = Duration.seconds(10)
    static let selectFirst = "Select lines or go to a change first"

    func configureKeyboard() {
        controller.onKeyboardChange = { [weak self] has in
            self?.tableHasKeyboard = has
            self?.keyedCommandsMayHaveChanged()
        }
        controller.onSelectionChanged = { [weak self] origin in
            // Only a person moving on drops the "and Next" being waited for: the review's own selection of the next change
            // is not that, and neither is VoiceOver reaching a row through a rotor.
            if origin.dropsPendingNext { self?.pendingNext = nil }
            self?.keyedCommandsMayHaveChanged()
            self?.updatePosition()
        }
        controller.onTopRowChanged = { [weak self] file, hunk in self?.topRowChanged(file: file, hunk: hunk) }
        controller.onContentChanged = { [weak self] in
            self?.keyedCommandsMayHaveChanged()
            self?.resolvePendingNext()
            self?.applyPendingReveal()
        }
        controller.onActionKey = { [weak self] action in self?.explainActionKey(action) }
        controller.onOpenAtLine = { [weak self] key, line in
            guard let self, let path = self.diff.files.first(where: { $0.key == key })?.path else { return }
            self.openFileAtLine(path, line)
        }
    }

    // MARK: Availability

    func isKeyedCommandAvailable(_ command: ReviewCommand) -> Bool { keyedCommands.contains(command) }

    /// Recomputes which keyed commands apply and tells the window when that changed, so the menu and the palette
    /// are rebuilt; the check is on events (keyboard, selection, diff), not on every pass of the window.
    func keyedCommandsMayHaveChanged() {
        let now = computeKeyedCommands()
        let files = computeFileCommands()
        guard now != keyedCommands || files != fileCommands else { return }
        keyedCommands = now
        fileCommands = files
        onKeyedCommandsChanged()
    }

    // MARK: Commands that act on the session alone (#416)

    /// Whether Expand All Files, Collapse All Files, the four copy commands and Branch apply now; nil for any other
    /// command, which the view decides. Copy applies as the table's own menu does: the selection has that copy.
    func availability(of command: ReviewCommand) -> Bool? {
        switch command {
        case .expandAllFiles: controller.canFoldAllFiles(collapsed: false)
        case .collapseAllFiles: controller.canFoldAllFiles(collapsed: true)
        case .copyLines: controller.availability(of: .lines).isAvailable
        case .copyOldSide: controller.availability(of: .oldSide).isAvailable
        case .copyNewSide: controller.availability(of: .newSide).isAvailable
        case .copyPatch: controller.availability(of: .patch).isAvailable
        case .scopeBranch: branchNote == nil
        default: nil
        }
    }

    /// Runs one of the commands of `availability(of:)`; false for any other.
    @discardableResult
    func run(_ command: ReviewCommand) -> Bool {
        switch command {
        case .expandAllFiles: controller.foldAllFiles(collapsed: false)
        case .collapseAllFiles: controller.foldAllFiles(collapsed: true)
        case .copyLines: controller.copy(.lines)
        case .copyOldSide: controller.copy(.oldSide)
        case .copyNewSide: controller.copy(.newSide)
        case .copyPatch: controller.copy(.patch)
        case .scopeBranch: select(.branch)
        default: return false
        }
        return true
    }

    // MARK: File commands (no key)

    private static let fileActions: [ReviewCommand: DiffAction] = [.stageFile: .stage, .unstageFile: .unstage, .discardFile: .discard]

    /// The file Stage File and its siblings act on: the selection's head.
    var selectedFileKey: DiffFileKey? { controller.selection.head?.file }

    private func computeFileCommands() -> Set<ReviewCommand> {
        guard let key = selectedFileKey else { return [] }
        let current = actions
        return Set(Self.fileActions.filter { current.availability(of: $0.value, for: .file(key)).isAvailable }.keys)
    }

    func performFileCommand(_ command: ReviewCommand) {
        guard let action = Self.fileActions[command], let key = selectedFileKey else { return }
        perform(action, on: .file(key))
    }

    private func computeKeyedCommands() -> Set<ReviewCommand> {
        guard tableHasKeyboard else { return [] }
        var result: Set<ReviewCommand> = []
        let hasChanges = !diff.files.isEmpty
        if hasChanges { result.formUnion([.nextChange, .previousChange, .nextFile, .previousFile]) }
        if !state.files.isEmpty { result.insert(.markViewedAndNextFile) }
        let lines = controller.selectedLines
        if !lines.isEmpty {
            let current = self.actions
            if current.availability(of: .stage, for: .lines(lines)).isAvailable { result.insert(.stageAndNext) }
            if current.availability(of: .unstage, for: .lines(lines)).isAvailable { result.insert(.unstageAndNext) }
            if current.availability(of: .discard, for: .lines(lines)).isAvailable { result.insert(.discard) }
        }
        if !lines.isEmpty {
            result.insert(.openAtLine)
            // ⌥⌘N notes the selected lines; the note's own rules decide (not under whitespace, not for nothing).
            if canAddNote(for: .lines(lines)).isAvailable { result.insert(.addNote) }
        }
        if controller.canExpandContext { result.insert(.expandContext) }
        if controller.canCollapseContext { result.insert(.collapseContext) }
        return result
    }

    // MARK: Perform

    func performKeyed(_ command: ReviewCommand) {
        switch command {
        case .nextChange: moveOrBeep(controller.selectChange(forward: true))
        case .previousChange: moveOrBeep(controller.selectChange(forward: false))
        case .nextFile: moveOrBeep(controller.selectFile(forward: true))
        case .previousFile: moveOrBeep(controller.selectFile(forward: false))
        case .stageAndNext: actAndGoToNext(.stage)
        case .unstageAndNext: actAndGoToNext(.unstage)
        case .discard: actAndGoToNext(.discard)
        case .markViewedAndNextFile: markViewedAndSelectNextFile()
        case .expandContext: moveOrBeep(controller.expandContext())
        case .collapseContext: moveOrBeep(controller.collapseContext())
        case .addNote: beginNote(for: selectedNoteTarget)
        default: break
        }
    }

    private func moveOrBeep(_ moved: Bool) { if !moved { NSSound.beep() } }

    /// A key of stage, unstage or discard reached the table because the menu item is off: say why.
    func explainActionKey(_ action: DiffAction) {
        let lines = controller.selectedLines
        if lines.isEmpty {
            actionMessage = Self.selectFirst
        } else if case .unavailable(let reason?) = actions.availability(of: action, for: .lines(lines)) {
            actionMessage = reason
        }
        NSSound.beep()
    }

    /// Stages, unstages or discards the selected lines and, when the read that follows has landed, selects the
    /// change that is now where this one was.
    private func actAndGoToNext(_ action: DiffAction) {
        let lines = controller.selectedLines
        guard !lines.isEmpty else { return explainActionKey(action) }
        guard !isActing else { return }
        let file = lines.first.flatMap { id in diff.files.first { $0.key == id.file } }
        // The same filter as `resolvePendingNext` applies to the hunks it counts: a hunk with nothing changed in it
        // is not one a person goes on to.
        let changed = file?.hunks.filter { DiffNavigation.changedRange(of: $0) != nil }
        let hunk = lines.first.flatMap { id in changed?.firstIndex { $0.id == id.hunk } } ?? 0
        let fileIndex = file.flatMap { file in state.activeFiles.firstIndex { $0.path == file.path } }
        if let file, let fileIndex { pendingNextCandidate = ReviewPendingNext(path: file.path, fileIndex: fileIndex, hunkIndex: hunk) }
        perform(action, on: .lines(lines))
        // A refused action leaves nothing to go on from; one that is writing took the target when it started, and a
        // discard that asks first keeps it until the sheet is confirmed.
        if !isActing { pendingNextCandidate = nil }
    }

    /// The write has started: the target of "and Go to Next" now waits for what it changes.
    func beginPendingNext() {
        guard let next = pendingNextCandidate else { return }
        pendingNextCandidate = nil
        pendingNext = (next, scope, clock().advanced(by: Self.pendingNextTimeout))
    }

    /// Looks at the list and the patches again for the pending "go to next": it waits while the touched file's
    /// patch is being read, and drops itself on a scope change or after the timeout (a monotonic clock).
    func resolvePendingNext() {
        guard let pending = pendingNext else { return }
        // The patch on screen is the old one until the action's own read has landed (R1): a refresh in between
        // would select the hunk that was just staged.
        guard !isActing else { return }
        guard pending.scope == scope, clock() < pending.deadline else {
            pendingNext = nil
            return
        }
        let files = state.activeFiles.map { entry -> ReviewNextFile in
            switch state.load(entry.path) {
            case .notLoaded, .loading: return ReviewNextFile(path: entry.path, patch: entry.kind.hasHunks ? .pending : .none)
            case .failed: return ReviewNextFile(path: entry.path, patch: .none)
            case .loaded:
                let hunks = diff.files.first { $0.path == entry.path }.map { file in
                    file.hunks.filter { DiffNavigation.changedRange(of: $0) != nil }.map(\.id)
                } ?? []
                return ReviewNextFile(path: entry.path, patch: .loaded(hunks))
            }
        }
        switch ReviewNextTarget.resolve(pending.next, in: files) {
        case .wait: break
        case .none: pendingNext = nil
        case .hunk(let id):
            // The table may not have the new diff yet: it asks again when it does.
            if controller.select(hunk: id, origin: .review) { pendingNext = nil }
        case .file(let path):
            // The next file's patch is not read: show its header and wait for it at its first hunk.
            let index = state.activeFiles.firstIndex { $0.path == path } ?? 0
            pendingNext = (ReviewPendingNext(path: path, fileIndex: index, hunkIndex: 0), pending.scope, pending.deadline)
            updateVisible(visiblePaths.union([path]))
            reveal(path)
        }
    }

    /// Marks the file of the selection (the first visible one with none) viewed and selects the first change of the next
    /// file that is not viewed; at the last such file it only marks.
    private func markViewedAndSelectNextFile() {
        let path = selectedPath ?? state.activeFiles.map(\.path).first { visiblePaths.contains($0) }
        if let path { markViewed(path) }
        guard let next = state.file(after: path, matching: { !isViewed($0) }) else { return }
        let hunk = diff.files.first { $0.path == next }?.hunks.first { DiffNavigation.changedRange(of: $0) != nil }
        if let hunk, controller.select(hunk: hunk.id, origin: .person) { return }
        // Its patch is not read yet: show its header.
        reveal(next)
    }

    // MARK: Announcements

    /// Tells assistive technology what an action did: VoiceOver otherwise hears nothing from a key.
    func announce(_ text: String) {
        if let announcer { return announcer(text) }
        guard let app = NSApp else { return }
        NSAccessibility.post(element: app, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
