import Foundation

/// What makes the review refresh by itself (epic #385, D7 and design 6): a local worktree through the same
/// file-event stream as the explorer, throttled; an SSH worktree through a cheap signature poll. Nothing is read
/// while the review is hidden or its window is inactive; what happened meanwhile is read once when it is shown.
@MainActor
final class ReviewLiveUpdates {
    /// A local change. `paths` are relative to the Space's folder (`location.root`), which is not the repository's top
    /// level when the Space is a folder of it: the listing's paths are (`ReviewRepositoryPaths`). Nil when events said to
    /// rescan everything.
    var onChange: (_ paths: [String]?) -> Void = { _ in }
    /// One poll; returns whether it found a change (and has refreshed the review).
    var onPoll: () async -> Bool = { false }

    /// Folders, relative to the worktree, whose churn is not a change to review: ignored folders (`node_modules`,
    /// `build`) and nested repositories such as other worktrees. An event on the folder itself, or on a nested
    /// repository's `.git`, still counts, as in the explorer.
    var quietFolders: Set<String> = []

    var isVisible = false { didSet { if isVisible, !oldValue { becameShown() } } }
    var windowIsActive = true { didSet { if windowIsActive, !oldValue { becameShown() } } }

    private let location: WorkspaceFileLocation
    private let clock: ReviewClock
    private var watcher: WorkspaceFileWatcher?
    private var throttle = ReviewThrottle()
    private var poll = ReviewPoll()
    private var pendingPaths: Set<String> = []
    private var rescan = false
    private var held = false
    private var flushTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var token = UUID()

    init(location: WorkspaceFileLocation, clock: ReviewClock = SystemReviewClock()) {
        self.location = location
        self.clock = clock
    }

    deinit {
        flushTask?.cancel()
        pollTask?.cancel()
    }

    func start() {
        stop()
        let token = UUID()
        self.token = token
        if location.isLocal {
            startWatching(token: token)
        } else {
            poll.reset(at: clock.now)
            pollTask = Task { [weak self] in await self?.pollLoop(token: token) }
        }
    }

    func stop() {
        token = UUID()
        watcher?.stop()
        watcher = nil
        flushTask?.cancel()
        pollTask?.cancel()
        flushTask = nil
        pollTask = nil
    }

    /// A manual or user-caused refresh happened: the next poll is soon, and the interval starts over.
    func didRefresh() { poll.reset(at: clock.now) }

    // MARK: Local events

    private func startWatching(token: UUID) {
        let location = location
        Task { [weak self] in
            let gitPaths = (try? await WorkspaceFiles.blocking(at: location, priority: .utility) {
                WorkspaceFiles.localGitWatchPaths(at: location).map(WorkspaceFileWatcher.canonicalPath)
            }) ?? []
            guard let self, self.token == token, !Task.isCancelled else { return }
            let root = WorkspaceFileWatcher.canonicalPath(location.root)
            let next = WorkspaceFileWatcher(paths: [location.root] + gitPaths) { [weak self] events in
                guard let self, self.token == token else { return }
                self.handle(events.map { WorkspaceEventFilter.Event(path: $0.path, requiresRescan: $0.requiresRescan) },
                            root: root, gitPaths: gitPaths)
            }
            self.watcher?.stop()
            self.watcher = next
            // Edits made while the stream was being installed.
            if next != nil { self.note(events: [.init(path: root, requiresRescan: true)], root: root, gitPaths: gitPaths) }
        }
    }

    /// Notes the events that are worth a refresh; the rest are ignored.
    func handle(_ events: [WorkspaceEventFilter.Event], root: String, gitPaths: [String]) {
        let quiet = quietFolders
        let relevant = events.filter { event in
            WorkspaceEventFilter.affects([event], root: root, gitPaths: gitPaths) { relative in
                quiet.contains { folder in relative.hasPrefix(folder + "/") && relative != folder + "/.git" }
            }
        }
        if !relevant.isEmpty { note(events: relevant, root: root, gitPaths: gitPaths) }
    }

    private func note(events: [WorkspaceEventFilter.Event], root: String, gitPaths: [String]) {
        for event in events {
            if event.requiresRescan { rescan = true; continue }
            // A change in Git's own files (index, HEAD, refs) can change any file's status.
            if gitPaths.contains(where: { event.path == $0 || event.path.hasPrefix($0 + "/") }) { rescan = true; continue }
            if event.path == root { rescan = true } else if event.path.hasPrefix(root + "/") {
                pendingPaths.insert(String(event.path.dropFirst(root.count + 1)))
            }
        }
        throttle.note(clock.now)
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard flushTask == nil, let deadline = throttle.deadline else { return }
        let wait = max(0, deadline - clock.now)
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func flush() {
        flushTask = nil
        guard throttle.deadline != nil else { return }
        if !throttle.isDue(clock.now) {
            scheduleFlush()
            return
        }
        guard isVisible, windowIsActive else {
            // Kept for when the review is shown again; the events' throttle starts over then.
            held = true
            throttle.served()
            return
        }
        deliver()
    }

    private func deliver() {
        let paths = rescan ? nil : Array(pendingPaths)
        pendingPaths = []
        rescan = false
        held = false
        throttle.served()
        onChange(paths)
    }

    private func becameShown() {
        guard isVisible, windowIsActive else { return }
        if location.isLocal {
            if held { deliver() }
        } else {
            poll.reset(at: clock.now)
        }
    }

    // MARK: SSH poll

    private func pollLoop(token: UUID) async {
        var inFlight = false
        while !Task.isCancelled, self.token == token {
            let now = clock.now
            guard let at = poll.next(now: now, visible: isVisible, windowActive: windowIsActive, inFlight: inFlight) else {
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            if at > now {
                try? await Task.sleep(for: .seconds(min(at - now, 1)))
                continue
            }
            inFlight = true
            let start = clock.now
            let changed = await onPoll()
            inFlight = false
            guard self.token == token else { return }
            poll.didPoll(at: clock.now, duration: clock.now - start, changed: changed)
        }
    }
}
