import Foundation

/// A folder on a machine. Two Spaces, sessions or windows with the same one get the same answers from Git.
struct SpaceGitKey: Hashable, Sendable {
    /// The connection of an SSH machine (`SSHEndpoint.connectionKey`); nil for this Mac.
    let machine: String?
    let folder: String

    init(machine: HerdrMachineProfile?, folder: String) {
        self.init(connection: machine.map { WorkspaceFiles.SSHEndpoint($0.target).connectionKey }, folder: folder)
    }

    private init(connection: String?, folder: String) {
        machine = connection
        self.folder = folder
    }

    /// Another folder of the same machine.
    func at(_ folder: String) -> SpaceGitKey { SpaceGitKey(connection: machine, folder: folder) }

    var text: String { "\(machine ?? "")|\(folder)" }
}

/// What one read brings. Each half can fail alone, as when only the index is damaged.
struct SpaceGitReading {
    let status: Result<WorkspaceBranchStatus, Error>
    let repository: Result<WorkspaceRepositoryListing, Error>
}

/// The last known state of a worktree.
struct SpaceGitValue: Equatable {
    var status: WorkspaceBranchStatus?
    var repository: WorkspaceRepositoryListing?
}

/// Whether the branch status can be trusted, and if not, when it was read.
enum SpaceGitFreshness: Equatable {
    case current
    /// It should have been replaced already.
    case late(since: Date)
    /// The last read failed; nothing was ever read when there is no date.
    case failed(String, since: Date?)
}

/// When to read. Foundation-only and without a clock of its own, like `ReviewThrottle`.
struct SpaceGitPace: Sendable {
    enum Trigger: Equatable, Sendable {
        /// A person or one of wooloo's operations waits for it.
        case now
        /// HEAD, refs, the last fetch or the configuration changed.
        case repository
        /// Files or the index changed: what is shown rarely depends on it.
        case files
    }

    /// Lets the requests of one moment, such as those of several windows, share a read.
    static let together: TimeInterval = 0.02
    static let repositoryWait: TimeInterval = 0.1
    static let pollInterval: TimeInterval = 10
    /// More than the time limits let a batch run.
    static let longestBatch: TimeInterval = 60

    private let pollInterval: TimeInterval
    private var asked: TimeInterval?
    private var repository: TimeInterval?
    private var files = ReviewThrottle()
    private var lastEnd: TimeInterval?
    private var lastCost: TimeInterval = 0

    /// Written out: Xcode 26 gives a structure with private properties no other one.
    init(pollInterval: TimeInterval = Self.pollInterval) { self.pollInterval = pollInterval }

    mutating func note(_ trigger: Trigger, at now: TimeInterval) {
        switch trigger {
        case .now: asked = asked ?? now
        case .repository: repository = repository ?? now
        case .files: files.note(now)
        }
    }

    /// When the next read is due; nil with nothing noted.
    var deadline: TimeInterval? {
        // A rebase moves refs many times a second: its reads leave room between them.
        let rested = lastEnd.map { $0 + min(1, max(0.5, 2 * lastCost)) } ?? -.infinity
        return [asked.map { $0 + Self.together },
                repository.map { max($0 + Self.repositoryWait, rested) },
                files.deadline.map { max($0, rested) }].compactMap { $0 }.min()
    }

    /// When a machine whose files can't be watched is due without anything noted.
    var pollDeadline: TimeInterval? { lastEnd.map { $0 + max(pollInterval, 3 * lastCost) } }

    /// A read starts: it serves what was noted so far, and what comes later needs another one.
    mutating func served() {
        asked = nil
        repository = nil
        files.served()
    }

    mutating func didRead(until end: TimeInterval, cost: TimeInterval) {
        lastEnd = end
        lastCost = cost
    }

    /// The last read was also of another worktree's entry.
    mutating func didRead(like other: SpaceGitPace) {
        lastEnd = other.lastEnd
        lastCost = other.lastCost
    }
}

/// The Git state of every worktree on screen, once for the whole app (#606, `docs/space-git-state.md`).
@MainActor
final class SpaceGitStore {
    typealias Read = @Sendable (WorkspaceFileLocation, _ reusingRecent: Bool) async -> SpaceGitReading

    static let shared = SpaceGitStore()
    /// Worktrees nobody shows any more whose state is kept, for the way back.
    static let kept = 16
    /// Reads of one SSH machine at a time, of the slots `BlockingWork` gives it. This Mac has only the limit of `BlockingWork`:
    /// a read that hangs for good, as on a dead network volume, must not hold those of other folders.
    static let readsPerMachine = 2
    /// Without an answer for this long, the state says how old it is.
    nonisolated static let patience: TimeInterval = 5

    fileprivate let read: Read
    fileprivate let clock: ReviewClock
    fileprivate let patience: TimeInterval
    fileprivate let pollInterval: TimeInterval
    /// By worktree, once a read told it; until then by the folder asked about.
    private var entries: [SpaceGitKey: SpaceGitEntry] = [:]
    /// The worktree of each folder that isn't the top one or is spelled another way.
    private var worktrees: [SpaceGitKey: SpaceGitKey] = [:]
    /// Entries without leases, oldest first.
    private var released: [SpaceGitKey] = []
    private var slots: [String: BlockingWorkLimit] = [:]
    private let notifications: NotificationCenter
    /// Written only in `init`, so `deinit` can read it from any thread.
    private nonisolated(unsafe) var observer: NSObjectProtocol?

    init(read: @escaping Read = { await SpaceGitStore.readGit(at: $0, reusingRecent: $1) }, clock: ReviewClock = SystemReviewClock(),
         patience: TimeInterval = SpaceGitStore.patience, pollInterval: TimeInterval = SpaceGitPace.pollInterval,
         notifications: NotificationCenter = .default) {
        self.read = read
        self.clock = clock
        self.patience = patience
        self.pollInterval = pollInterval
        self.notifications = notifications
        // Posted on any thread after a Git operation of wooloo or an explicit refresh, which can change every worktree of the
        // repository. With an object, it is about the files or the index of one Space.
        observer = notifications.addObserver(forName: WorkspaceFiles.repositoryDidChange, object: nil, queue: nil) { [weak self] in
            guard $0.object == nil else { return }
            Task { @MainActor [weak self] in self?.changedEverywhere() }
        }
    }

    deinit { observer.map(notifications.removeObserver) }

    /// The state of `location`'s worktree for as long as the lease is kept. `onChange` is called after what the lease shows
    /// changed. A lease that only watches never causes a read.
    func lease(_ location: WorkspaceFileLocation, isVisible: Bool = true, onlyWatches: Bool = false,
               onChange: @escaping () -> Void = {}) -> SpaceGitLease {
        let key = worktrees[location.gitKey] ?? location.gitKey
        let entry = entries[key] ?? SpaceGitEntry(key: key, store: self)
        entries[key] = entry
        released.removeAll { $0 == key }
        let lease = SpaceGitLease(location, of: entry, isVisible: isVisible, onlyWatches: onlyWatches, onChange: onChange)
        entry.add(lease)
        return lease
    }

    /// Something changed at `location`. It is read when a window that can be seen shows it, or else when one does.
    func changed(at location: WorkspaceFileLocation, _ trigger: SpaceGitPace.Trigger, reusingRecent: Bool = false) {
        guard let entry = entry(of: location) else { return }
        if reusingRecent { entry.answerArrived() }
        entry.ask(trigger, for: location.gitKey, reusingRecent: reusingRecent)
    }

    /// A batch that brings the state of `location` started. `changed` follows when it ends, and until then the state may get late.
    func expectsAnswer(at location: WorkspaceFileLocation) { entry(of: location)?.expectsAnswer() }

    private func changedEverywhere() { entries.values.forEach { $0.ask(.now) } }

    private func entry(of location: WorkspaceFileLocation) -> SpaceGitEntry? {
        entries[worktrees[location.gitKey] ?? location.gitKey]
    }

    fileprivate func slot(for machine: String?) -> BlockingWorkLimit? {
        guard let machine else { return nil }
        let limit = slots[machine] ?? BlockingWorkLimit(Self.readsPerMachine)
        slots[machine] = limit
        return limit
    }

    /// Keeps the entry for a while once nobody has a lease on it.
    fileprivate func leaseEnded(on entry: SpaceGitEntry) {
        guard entry.leases.isEmpty, entries[entry.key] === entry, !released.contains(entry.key) else { return }
        released.append(entry.key)
        while released.count > Self.kept { forget(released.removeFirst()) }
    }

    private func forget(_ key: SpaceGitKey) {
        entries[key] = nil
        worktrees = worktrees.filter { $0.value != key }
    }

    // MARK: Folders of one worktree

    /// Gives `reading`, of `folder`, to the leases it is about: those whose folder has the same top one. A lease that turns out
    /// to be of another worktree leaves, and those that stay are read again.
    fileprivate func settle(_ reading: SpaceGitReading, of folder: SpaceGitKey, asked entry: SpaceGitEntry, at date: Date) {
        guard entries[entry.key] === entry else { return }
        let others = entry.leases.contains { $0.location.gitKey != folder }
        let worktree: SpaceGitKey
        switch (reading.repository, reading.status) {
        case (.success(let repository), _): worktree = folder.at(repository.root)
        // Only this folder may be gone.
        case (.failure, .failure) where others: worktree = folder
        case (.failure, _): worktree = entry.key
        }
        worktrees[folder] = worktree == folder ? nil : worktree
        guard worktree != entry.key else {
            entry.take(reading, at: date)
            if case .success = reading.repository { entry.confirm(folder) }
            return
        }
        if !others, entries[worktree] == nil {
            released = released.map { $0 == entry.key ? worktree : $0 }
            forget(entry.key)
            entry.key = worktree
            entries[worktree] = entry
            worktrees[folder] = worktree == folder ? nil : worktree
            entry.confirm(folder)
            return entry.take(reading, at: date)
        }
        let target = entries[worktree] ?? SpaceGitEntry(key: worktree, store: self)
        entries[worktree] = target
        // Perhaps the whole machine failed: the folder keeps what it showed.
        if case .failure = reading.repository { target.inherit(from: entry) }
        // It has to be polled too.
        target.didRead(like: entry)
        target.take(reading, at: date)
        for lease in entry.leases where lease.location.gitKey == folder {
            released.removeAll { $0 == worktree }
            entry.move(lease, to: target)
        }
        target.confirm(folder)
        if others { return entry.ask(.now) }
        released.removeAll { $0 == entry.key }
        forget(entry.key)
        entry.handWaiting(to: target)
        leaseEnded(on: target)
    }

    // MARK: The read

    nonisolated static func readGit(at location: WorkspaceFileLocation, reusingRecent: Bool) async -> SpaceGitReading {
        let start = TerminalPipelineMetrics.now()
        let reading: SpaceGitReading? = await WorkspaceFiles.blocking(at: location, priority: .utility) {
            WorkspaceFiles.gitState(at: location, reusingRecent: reusingRecent)
        }
        TerminalPipelineMetrics.spanShown("git-bar", start: start, detail: location.isLocal ? "local" : "ssh")
        return reading ?? SpaceGitReading(status: .failure(CancellationError()), repository: .failure(CancellationError()))
    }
}

/// A view's interest in the state of one folder. Dropping it ends the interest.
@MainActor
final class SpaceGitLease {
    let location: WorkspaceFileLocation
    /// Watches what others read.
    fileprivate let onlyWatches: Bool
    fileprivate let onChange: () -> Void
    fileprivate var entry: SpaceGitEntry
    /// Whether the window that shows it can be seen: nothing is read for the others.
    var isVisible: Bool {
        didSet { if isVisible != oldValue { entry.visibilityChanged(of: self) } }
    }

    fileprivate init(_ location: WorkspaceFileLocation, of entry: SpaceGitEntry, isVisible: Bool, onlyWatches: Bool,
                     onChange: @escaping () -> Void) {
        self.location = location
        self.entry = entry
        self.isVisible = isVisible
        self.onlyWatches = onlyWatches
        self.onChange = onChange
    }

    deinit {
        let entry = entry
        Task { @MainActor in entry.leaseEnded() }
    }

    fileprivate var reads: Bool { isVisible && !onlyWatches }

    var value: SpaceGitValue? { entry.value }
    var freshness: SpaceGitFreshness { entry.freshness }
    /// Why the branches and worktrees could not be read the last time.
    var repositoryError: String? { entry.repositoryError }
    /// Whether the status was read since someone started to look at the worktree, and the last read didn't fail. Only then may
    /// the repository be changed from what is shown.
    var isConfirmed: Bool {
        if case .failed = entry.freshness { return false }
        return entry.isConfirmed && entry.isOfWorktree(location.gitKey)
    }
    /// The status while a window keeps it up to date.
    var liveStatus: WorkspaceBranchStatus? {
        entry.isLive && entry.isConfirmed && entry.freshness == .current ? entry.value?.status : nil
    }

    /// Reads again, and returns once a read that started at `time` (of the store's clock) or later was published: now, when
    /// there is no time. Also while the window can't be seen.
    func refresh(startedAfter time: TimeInterval? = nil) async { await entry.refresh(startedAfter: time, for: location.gitKey) }

    /// Asks for a read as soon as possible.
    func askAgain() { entry.ask(.now, for: location.gitKey) }

    /// Ends the interest now instead of when the lease is dropped.
    func release() { entry.remove(self) }
}

/// One worktree: its state, who shows it, and the only reader of it.
@MainActor
fileprivate final class SpaceGitEntry {
    private struct Holder { weak var lease: SpaceGitLease? }

    var key: SpaceGitKey
    private weak var store: SpaceGitStore?
    private var holders: [Holder] = []
    private(set) var value: SpaceGitValue?
    private(set) var freshness = SpaceGitFreshness.current
    private(set) var repositoryError: String?
    private(set) var isConfirmed = false
    /// When the read that gave the status started.
    private var readAt: Date?

    private var pace: SpaceGitPace
    /// The folders that asked for the next read, and whether something of a repository changed there. A read tells the worktree
    /// only of the folder it runs in, and a subfolder can become a repository of its own.
    private var askedFolders: [SpaceGitKey: Bool] = [:]
    /// When each folder was read.
    private var folderReads: [SpaceGitKey: TimeInterval] = [:]
    /// The subfolders and links whose worktree was found to be this one since someone looks at them.
    private var ofWorktree: Set<SpaceGitKey> = []
    private var needsFresh = false
    private var timer: Task<Void, Never>?
    /// When the running read started.
    private var reading: TimeInterval?
    private var lastRead: TimeInterval?
    /// Those who wait for a read that started at a time or later.
    private var waiting: [(time: TimeInterval, resume: CheckedContinuation<Void, Never>)] = []
    /// Since when an answer is missing: for the running read, and for the one after it.
    private var servingSince: TimeInterval?
    private var askedSince: TimeInterval?
    /// Since when a batch that will bring the state runs, and what the last one took.
    private var batchSince: TimeInterval?
    private var batchCost: TimeInterval = 0
    private var lateTimer: Task<Void, Never>?

    init(key: SpaceGitKey, store: SpaceGitStore) {
        self.key = key
        pace = SpaceGitPace(pollInterval: store.pollInterval)
        self.store = store
    }

    deinit {
        timer?.cancel()
        lateTimer?.cancel()
        waiting.forEach { $0.resume.resume() }
    }

    var leases: [SpaceGitLease] { holders.compactMap(\.lease) }
    var isLive: Bool { holders.contains { $0.lease?.reads == true } }

    // MARK: Leases

    func add(_ lease: SpaceGitLease) {
        let wasLive = isLive
        holders.append(Holder(lease: lease))
        guard lease.reads else { return }
        if !wasLive {
            // What was read before may be hours old.
            isConfirmed = false
            becameLive(reusingRecent: true, for: lease.location.gitKey)
        } else if freshness != .current || !isOfWorktree(lease.location.gitKey) {
            ask(.now, for: lease.location.gitKey, reusingRecent: true)
        }
    }

    func isOfWorktree(_ folder: SpaceGitKey) -> Bool { folder == key || ofWorktree.contains(folder) }

    /// A read of `folder` found this worktree.
    func confirm(_ folder: SpaceGitKey) {
        guard ofWorktree.insert(folder).inserted, folder != key else { return }
        leases.forEach { if $0.location.gitKey == folder { $0.onChange() } }
    }

    func remove(_ lease: SpaceGitLease) {
        holders.removeAll { $0.lease == nil || $0.lease === lease }
        leaseEnded()
    }

    func leaseEnded() {
        holders.removeAll { $0.lease == nil }
        liveChanged()
        store?.leaseEnded(on: self)
    }

    func move(_ lease: SpaceGitLease, to target: SpaceGitEntry) {
        holders.removeAll { $0.lease == nil || $0.lease === lease }
        lease.entry = target
        target.holders.append(Holder(lease: lease))
        liveChanged()
        target.liveChanged()
    }

    func visibilityChanged(of lease: SpaceGitLease) {
        guard !lease.onlyWatches, holders.contains(where: { $0.lease === lease }) else { return }
        guard lease.isVisible else { return liveChanged() }
        // What was read before may be hours old, unless another window kept it up to date.
        if !holders.contains(where: { $0.lease !== lease && $0.lease?.reads == true }) { isConfirmed = false }
        // What happened while nobody could see it, also where nothing watches the files.
        becameLive(reusingRecent: false, for: lease.location.gitKey)
    }

    private func becameLive(reusingRecent: Bool, for folder: SpaceGitKey) {
        // Nothing was late while nobody looked.
        if servingSince != nil { servingSince = store?.clock.now }
        askedSince = nil
        ask(.now, for: folder, reusingRecent: reusingRecent)
        leases.forEach { $0.onChange() }
    }

    /// Those that only watch show the state only while another lease keeps it up to date.
    private func liveChanged() {
        let shown = Set(leases.filter(\.reads).map(\.location.gitKey))
        ofWorktree.formIntersection(shown)
        folderReads = folderReads.filter { shown.contains($0.key) }
        askedFolders = askedFolders.filter { shown.contains($0.key) }
        schedule()
        watchPatience()
        leases.forEach { $0.onChange() }
    }

    // MARK: Requests

    func ask(_ trigger: SpaceGitPace.Trigger, for folder: SpaceGitKey? = nil, reusingRecent: Bool = false) {
        guard let now = store?.clock.now else { return }
        pace.note(trigger, at: now)
        if let folder { askedFolders[folder] = askedFolders[folder] == true || trigger != .files }
        if !reusingRecent { needsFresh = true }
        askedSince = askedSince ?? now
        watchPatience()
        schedule()
    }

    func expectsAnswer() {
        askedSince = askedSince ?? store?.clock.now
        batchSince = store?.clock.now
        watchPatience()
        schedule()
    }

    /// The batch ended, and the next read takes the state from it.
    func answerArrived() {
        guard let store, let since = batchSince else { return }
        batchSince = nil
        batchCost = store.clock.now - since
    }

    func refresh(startedAfter time: TimeInterval?, for folder: SpaceGitKey) async {
        guard let store else { return }
        let time = time ?? store.clock.now
        if let lastRead, lastRead >= time { return }
        await withCheckedContinuation { continuation in
            waiting.append((time, continuation))
            if reading.map({ $0 < time }) ?? true { ask(.now, for: folder) }
        }
    }

    func handWaiting(to target: SpaceGitEntry) {
        guard !waiting.isEmpty else { return }
        target.waiting += waiting
        waiting = []
        target.ask(.now)
    }

    // MARK: The worker

    private func schedule() {
        timer?.cancel()
        timer = nil
        guard let store, reading == nil, isLive || !waiting.isEmpty else { return }
        var poll = key.machine != nil && isLive ? pace.pollDeadline : nil
        // A poll during a batch would run a second one; but the batch's end may never be told.
        if let since = poll, let batchSince { poll = max(since, batchSince + SpaceGitPace.longestBatch) }
        guard let deadline = [pace.deadline, poll].compactMap({ $0 }).min() else { return }
        let wait = max(0, deadline - store.clock.now)
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            self?.start()
        }
    }

    private func start() {
        guard let store, reading == nil else { return }
        let leases = leases
        let readers = leases.filter(\.reads)
        let asked = readers.filter { askedFolders[$0.location.gitKey] != nil }
        // Subfolders before the top one, which any of them serves; then the one not read for longest.
        let next = (asked.isEmpty ? readers : asked).min {
            let (a, b) = ($0.location.gitKey, $1.location.gitKey)
            if !asked.isEmpty, (a == key) != (b == key) { return b == key }
            return folderReads[a] ?? -.infinity < folderReads[b] ?? -.infinity
        }
        guard let location = (next ?? leases.first)?.location ?? lastLocation else { return }
        lastLocation = location
        let started = store.clock.now
        // By itself, over SSH: nobody ran a batch to share.
        let reusingRecent = !needsFresh && pace.deadline != nil
        let batchCost = reusingRecent ? batchCost : 0
        self.batchCost = 0
        needsFresh = false
        folderReads[location.gitKey] = started
        // The others where a repository may have been made need a read of their own.
        let shown = Set(asked.map(\.location.gitKey))
        askedFolders = askedFolders.filter { $0.value && shown.contains($0.key) && $0.key != key && $0.key != location.gitKey }
        pace.served()
        if !askedFolders.isEmpty { pace.note(.repository, at: started) }
        servingSince = askedSince ?? started
        askedSince = nil
        reading = started
        watchPatience()
        let read = store.read
        let slot = store.slot(for: key.machine)
        let date = Date()
        // Nothing cancels it. What is asked for meanwhile is read after it.
        Task { [self] in
            try? await slot?.acquire()
            let answer = await read(location, reusingRecent)
            slot?.release()
            finish(answer, of: location.gitKey, started: started, batchCost: batchCost, at: date)
        }
    }

    /// For someone who waits after the last lease went.
    private var lastLocation: WorkspaceFileLocation?

    private func finish(_ answer: SpaceGitReading, of folder: SpaceGitKey, started: TimeInterval, batchCost: TimeInterval,
                        at date: Date) {
        reading = nil
        lastRead = started
        servingSince = nil
        let served = waiting.filter { $0.time <= started }
        waiting.removeAll { $0.time <= started }
        if let store {
            pace.didRead(until: store.clock.now, cost: max(batchCost, store.clock.now - started))
            store.settle(answer, of: folder, asked: self, at: date)
        }
        served.forEach { $0.resume.resume() }
        watchPatience()
        schedule()
    }

    // MARK: The state

    func didRead(like other: SpaceGitEntry) { pace.didRead(like: other.pace) }

    /// The state of the entry a folder leaves, for one that has none.
    func inherit(from other: SpaceGitEntry) {
        guard value == nil else { return }
        value = other.value
        readAt = other.readAt
    }

    func take(_ reading: SpaceGitReading, at date: Date) {
        var value = value ?? SpaceGitValue()
        var freshness = SpaceGitFreshness.current
        var repositoryError: String?
        var isConfirmed = isConfirmed
        switch reading.status {
        case .success(let status):
            value.status = status
            readAt = date
            isConfirmed = true
        case .failure(let failure):
            freshness = .failed(failure.localizedDescription, since: value.status == nil ? nil : readAt)
        }
        switch reading.repository {
        case .success(let repository): value.repository = repository
        case .failure(let failure): repositoryError = failure.localizedDescription
        }
        guard value != self.value || freshness != self.freshness || repositoryError != self.repositoryError
                || isConfirmed != self.isConfirmed else { return }
        self.value = value
        self.freshness = freshness
        self.repositoryError = repositoryError
        self.isConfirmed = isConfirmed
        leases.forEach { $0.onChange() }
    }

    /// Says how old the state is once an answer is missing for too long.
    private func watchPatience() {
        lateTimer?.cancel()
        lateTimer = nil
        guard let store, isLive, freshness == .current, value?.status != nil,
              let since = [servingSince, askedSince].compactMap({ $0 }).min() else { return }
        let wait = max(0, since + store.patience - store.clock.now)
        lateTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            guard let self, self.freshness == .current, let readAt = self.readAt else { return }
            self.freshness = .late(since: readAt)
            self.leases.forEach { $0.onChange() }
        }
    }
}
