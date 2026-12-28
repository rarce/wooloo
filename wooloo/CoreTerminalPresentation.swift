import Foundation
import WoolooTerminalEngine

/// Live terminals for a herdr-core connection (docs/proposals/herdr-core-backend.md, Phases 4
/// and 5). Core streams each terminal's raw output, so this attaches to every terminal of the
/// tab the window shows, emulates each with libghostty-vt (`VTTerminal`) and composes them,
/// laid out by wooloo's pane tree (`CoreStructure`), into the same `HerdrSurface` values the
/// Herdr TUI sends, with borders and draggable splits, which `TerminalPaneView` draws
/// unchanged. Keys, pastes and text are encoded here for each program's modes.
///
/// One thread runs `run`: it reads the tab's tree, attaches, feeds the emulators and builds
/// surfaces. Input and split drags arrive from the main thread under the same lock. A dragged
/// ratio shows at once and is written to the `wooloo` document once the drag rests. The tree
/// is read again when Core reports a terminal or document event on this connection's own
/// subscription, so other windows' and clients' changes show without polling. A zoomed pane
/// (this window's own, kept by the backend) is shown alone, and the others are detached.
final class CoreTerminalPresentation: TerminalPresentation, @unchecked Sendable {
    private let backend: CoreSessionBackend
    private let lock = NSLock()
    private let wake = DispatchSemaphore(value: 0)
    private static let focusedViewers = FocusedViewers()

    /// Each window has its own backend and stream. Share only the active panes of focused
    /// wooloo windows, so two windows on the same endpoint can tell that they share a pane
    /// even when Core has no reason to emit a size event.
    private final class FocusedViewers: @unchecked Sendable {
        private let lock = NSLock()
        private var windows: [ObjectIdentifier: (target: CoreTarget, terminals: Set<String>)] = [:]

        func update(_ window: ObjectIdentifier, on target: CoreTarget, terminals: Set<String>) {
            lock.withLock { windows[window] = terminals.isEmpty ? nil : (target, terminals) }
        }

        func hasPeer(of window: ObjectIdentifier, on target: CoreTarget, showing terminal: String) -> Bool {
            lock.withLock {
                windows.contains { $0.key != window && $0.value.target == target && $0.value.terminals.contains(terminal) }
            }
        }
    }
    /// How often the tab's tree is read again while no event asks for it: a safety net for a
    /// lost event, since events already report every change.
    static let refreshInterval: TimeInterval = 30
    static let ratioWriteDelay: TimeInterval = 0.4
    /// Lines of a terminal's scrollback Core replays on attach (main screen only); older
    /// output stays in the core.
    static let attachHistory = CoreHistoryTurn.lines
    /// At most this many wheel reports or arrow keys for one wheel event.
    static let maxWheelRepeat = 10
    /// The largest terminal size taken from Core for an observer, as `HerdrStore.resizeSurface`
    /// caps the window's: another viewer can set any size a RESIZE frame holds.
    static let maxTerminalSide = 1000
    private static let nonStructuralEventTypes: Set<String> = ["size", "title", "status", "turn", "keep", "foreground"]

    // Guarded by `lock`.
    private var connection: CoreConnection?
    private var cancelled = false
    private var wantedTab: String?
    private var tab: (id: String, root: CoreStructure.Node)?
    private var needsTree = false
    private var lastTreeRead = Date.distantPast
    private var cachedStructure: CoreSessionBackend.Arrangement?
    private var treeGeneration: UInt64 = 0
    private var attachments: [String: Attachment] = [:]
    private var focusedPane: String?
    private var pendingRatio: (tab: String, path: [Bool], ratio: Double, due: Date)?
    private var tabBootID = "core-\(UUID().uuidString)"
    private var emittedBootID: String?
    private var revision: UInt64 = 0
    private var visualRevision: UInt64 = 0
    var visualGeneration: UInt64 { lock.withLock { visualRevision } }
    private var dirty = false
    /// An open search still has rows to read, and a wake-up is scheduled for its next step.
    private var followTimerScheduled = false
    /// How many times that wake-up fired (tests).
    private(set) var followTimerWakes = 0
    private var nextComposeDeadline: TimeInterval?
    private var pendingPriorityPane: String?
    private var priorityExpiresAt: TimeInterval = 0
    private var priorityProgress = false
    private var uncomposedBytes = 0
    private var uncomposedRows = 0
    private var uncomposedDataAt: UInt64?
    private static let composeInterval: TimeInterval = 0.016

    /// One response from this pane may bypass visual pacing; unrelated output cannot.
    private func expectInputReply(from pane: String) {
        pendingPriorityPane = pane
        priorityExpiresAt = ProcessInfo.processInfo.systemUptime + 0.05
        priorityProgress = false
    }
    private var cols = 80
    private var rows = 24
    private var cellWidth = 8
    private var cellHeight = 16
    private var theme: (foreground: TerminalRGB, background: TerminalRGB, cursor: TerminalRGB, ansi: [TerminalRGB])?
    /// The colours of a search match and of the selected one, from the theme.
    private var findColors = FindColors(nil)
    /// Nil until the window says whether it is active: nothing attaches before then, so a window
    /// restored behind others never takes the terminal's size, even for a moment.
    private var windowFocused: Bool?
    #if WOOLOO_PROBES
    private var probePromoted = false
    #endif
    private var isTerminalPanelVisible = true
    /// Clipboard writes from the programs this window types into, set by `run`.
    private var onClipboard: ((String) -> Void)?
    private var pendingDrainClosed: [(attachment: Attachment, discardAt: TimeInterval)] = []
    /// Every access to the kitty images kept for the terminals this window left goes through one
    /// locked call on the backend's box: an older presentation tearing down and a newer one
    /// running share it.
    private func imageStore<R>(_ body: (inout CoreImageStore) -> R) -> R { backend.imageBox.withStore(body) }
    /// When the store last dropped what is too old.
    private var lastImageExpiry: TimeInterval = -.infinity
    /// Identifies the core this connection talks to: images are never carried to another one.
    private var coreID = ""
    /// Whether terminals the window left are watched for images (docs/proposals/herdr-core-backend.md).
    var watchesImages = true
    /// Tests hold the drain to leave output in the inbox, as a busy machine does.
    var drainHeld: @Sendable () -> Bool = { false }
    /// Likewise for starting the watchers, to leave a request waiting.
    var watchersHeld: @Sendable () -> Bool = { false }
    private var watchers: [String: Watch] = [:]
    private var watchRequests: [WatchRequest] = []
    private var terminalInfo: [String: CoreTerminal] = [:]
    /// The clock the image store ages by; tests replace it before `run`.
    var imageClock: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    /// Called with `lock` held. Closes `attachment`'s stream on this side: its last bytes still go
    /// to its emulator for a while, and its kitty images are taken after its pending output.
    /// They go into the store, unless `handingOff` (the same terminal attaches again at once),
    /// when the caller gives them to the new attachment. Nothing is kept once the window closes.
    @discardableResult
    private func retire(_ attachment: Attachment, handingOff: Bool = false) -> TerminalImageSet? {
        let now = ProcessInfo.processInfo.systemUptime
        var retired = attachments[attachment.terminal].flatMap { $0.id == attachment.id ? $0 : nil } ?? attachment
        if !retired.inbox.isEmpty {
            retired.ingest(retired.inbox, now: now)
            retired.inbox = Data()
        }
        // Images still waiting for their restore are the terminal's images: its emulator has none yet.
        var images = retired.pendingImages
            ?? (retired.pendingWatcher == nil
                ? retired.emulator.snapshotImages().trimmed(toBytes: Int(KittyImageBudget.storageLimit)) : TerminalImageSet(images: []))
        if let watcher = retired.pendingWatcher { images = images.merging(watcher.images()) }
        pendingDrainClosed.append((retired, now + 0.5))
        // The search lives in the emulator: the replacement starts it again after its paint.
        if retired.emulator.isSearching { retired.emulator.endSearch() }
        // The window's search stays on the pane (a zoom that hides it, the panel toggled, another tab) and starts
        // again at its next attach; it ends with the bar, a find in another pane, or the terminal leaving the tree.
        if activeFind?.paneID == retired.terminal { findRestartPane = retired.terminal }
        // While the window is away, a watcher keeps the terminal's images (the one that already
        // does goes on). Its old stream stays open until the watcher is attached.
        if !handingOff, watchesImages, connection != nil, retired.pendingWatcher == nil, watchers[retired.terminal] == nil,
           !watchRequests.contains(where: { $0.terminal == retired.terminal }),
           !images.isEmpty || isClaudeCode(retired.terminal) {
            watchRequests.append(WatchRequest(terminal: retired.terminal, channel: retired.channel,
                                              generation: retired.channelGeneration, seed: images,
                                              cols: retired.rect.width, rows: retired.rect.height,
                                              detachedAt: imageClock()))
        }
        guard !images.isEmpty else { return nil }
        if !handingOff { imageStore { $0.put(images, core: coreID, terminal: retired.terminal, now: imageClock()) } }
        return images
    }

    // MARK: Image watchers

    /// Whether a terminal is worth watching with nothing in its snapshot: Claude Code draws images.
    private func isClaudeCode(_ terminal: String) -> Bool {
        guard let info = terminalInfo[terminal] else { return false }
        if let app = info.status?.app { return app == "claude-code" }
        return info.foreground?.argv?.first.map { ($0 as NSString).lastPathComponent == "claude" } == true
    }

    private struct WatchRequest {
        let terminal: String
        /// The window's own stream, closed once the watcher is attached.
        let channel: UInt32
        let generation: UUID?
        let seed: TerminalImageSet
        let cols: Int
        let rows: Int
        let detachedAt: TimeInterval
        /// What that stream still delivered meanwhile.
        var tail = Data()
        /// The watcher's attach is under way: the request stays listed (for its tail) until it ends.
        var started = false
    }

    /// Called with `lock` held: the tail the request's stream delivered so far.
    private func tail(of request: WatchRequest) -> Data {
        watchRequests.first { $0.channel == request.channel && $0.generation == request.generation }?.tail ?? request.tail
    }

    private struct Watch {
        let watcher: CoreImageWatcher
        let channel: UInt32
        let generation: UUID?
        /// The window's old stream, whose last output still feeds the watcher until it closes.
        let tailChannel: UInt32
    }

    /// Called with `lock` held: nothing of this terminal's images is kept or restored.
    private func dropWatching(_ terminal: String) {
        attachments[terminal]?.pendingImages = nil
        // Nothing of it is wanted: abandoning does not wait for the watcher's queue.
        attachments[terminal]?.pendingWatcher?.abandon()
        attachments[terminal]?.pendingWatcher = nil
        watchers[terminal]?.watcher.abandon()
        watchRequests.removeAll { $0.terminal == terminal }
    }

    private static let maximumWatchers = 8
    private static let maximumTail = 8 << 20

    /// Closes a retired stream, unless a watcher is still to attach: that closes it afterwards,
    /// so no image drawn in between is missed by both.
    private func discardStream(_ attachment: Attachment, on connection: CoreConnection?) {
        let waiting = lock.withLock {
            watchRequests.contains { $0.channel == attachment.channel && $0.generation == attachment.channelGeneration }
        }
        if waiting { wake.signal(); return }
        connection?.discard(channel: attachment.channel, ifActiveGeneration: attachment.channelGeneration)
    }

    /// Starts the watchers asked for, then retires the ones that are over. Runs on the presentation's thread.
    private func serviceWatchers(on connection: CoreConnection) {
        // Starting one waits for Core, and what is shown comes first.
        if watchersHeld() || !attaching.isEmpty { return }
        let (requests, cell) = lock.withLock { () -> ([WatchRequest], (Int, Int)) in
            var due: [WatchRequest] = []
            for index in watchRequests.indices where !watchRequests[index].started {
                watchRequests[index].started = true
                due.append(watchRequests[index])
            }
            return (due, (cellWidth, cellHeight))
        }
        for request in requests { startWatcher(request, cell: cell, on: connection) }
        // Which watchers are over is decided under the lock; collecting their images (which may wait
        // for the watchers' queue) is not.
        enum End { case expired, overloaded, ended }
        let ending = lock.withLock { () -> [(terminal: String, watch: Watch, end: End)] in
            let now = imageClock()
            var found: [(String, Watch, End)] = []
            for (terminal, watch) in watchers {
                let watcher = watch.watcher
                if now - watcher.detachedAt >= CoreImageStore.retention { found.append((terminal, watch, .expired)) }
                else if watcher.isOverloaded { found.append((terminal, watch, .overloaded)) }
                else if watcher.isFinished { found.append((terminal, watch, .ended)) }
            }
            return found
        }
        for (terminal, watch, end) in ending {
            switch end {
            case .expired:
                // Too old to restore: no snapshot, and no wait for the queue.
                watch.watcher.abandon()
            case .overloaded:
                // Its backlog is dropped: what it applied so far is kept.
                watch.watcher.finish(discardBacklog: true)
            case .ended:
                // The stream ended: its last image may still be queued, and finishing takes no lock.
                watch.watcher.finish()
            }
            lock.withLock {
                guard watchers[terminal]?.watcher === watch.watcher else { return }
                watchers[terminal] = nil
                // A terminal that returned meanwhile took the watcher over (handed over): nothing to store.
                if !watch.watcher.isHandedOver {
                    imageStore { $0.put(watch.watcher.images(), core: coreID, terminal: terminal, now: watch.watcher.detachedAt) }
                }
            }
            connection.discard(channel: watch.channel, ifActiveGeneration: watch.generation)
        }
        lock.withLock {
            let others = watchers.values.reduce(0) { $0 + $1.watcher.estimatedBytes }
            imageStore { $0.evict(otherBytes: others) }
        }
    }

    private func deliverTail(of request: WatchRequest, cell: (Int, Int)) {
        let tail = lock.withLock { self.tail(of: request) }
        guard !tail.isEmpty,
              let transient = try? CoreImageWatcher(terminal: request.terminal, core: coreID, cols: request.cols, rows: request.rows,
                                                    cellWidth: max(cell.0, 1), cellHeight: max(cell.1, 1),
                                                    seed: request.seed, detachedAt: request.detachedAt, clock: imageClock)
        else { return }
        transient.feedTail(tail)
        let images = transient.finish(handedOver: true)
        guard !images.isEmpty else { return }
        lock.withLock {
            guard attachments[request.terminal] != nil else { return }
            let merged = attachments[request.terminal]?.pendingImages.map { $0.merging(images) } ?? images
            attachments[request.terminal]?.pendingImages = merged
            // Already restored: the next drain finds the images pending and restores them at the next ground point.
            dirty = true
        }
        wake.signal()
    }

    private func startWatcher(_ request: WatchRequest, cell: (Int, Int), on connection: CoreConnection) {
        defer {
            lock.withLock { watchRequests.removeAll { $0.channel == request.channel && $0.generation == request.generation } }
            connection.discard(channel: request.channel, ifActiveGeneration: request.generation)
        }
        let state = lock.withLock { () -> (open: Bool, returned: Bool) in
            (!cancelled && self.connection === connection, attachments[request.terminal] != nil)
        }
        guard state.open else { return }
        if state.returned {
            // The terminal came back before the watcher started: what its old stream still said
            // after the snapshot goes to its new attachment, which restores it with the rest.
            deliverTail(of: request, cell: cell)
            return
        }
        // An observer that never asks for resize notifications and sends nothing: the window's
        // own stream, or whoever is active, keeps the terminal's size.
        let params: [String: Any] = ["terminal": request.terminal, "cols": request.cols, "rows": request.rows,
                                     "history": 0, "observe": true]
        guard let (result, generation) = try? connection.open("terminal.attach", params, as: CoreAttachResult.self) else { return }
        guard let watcher = try? CoreImageWatcher(
            terminal: request.terminal, core: coreID,
            cols: min(max(result.terminal.cols, 1), Self.maxTerminalSide),
            rows: min(max(result.terminal.rows, 1), Self.maxTerminalSide),
            cellWidth: cell.0, cellHeight: cell.1, seed: request.seed,
            detachedAt: request.detachedAt, clock: imageClock) else {
            connection.discard(channel: result.channel, ifActiveGeneration: generation)
            return
        }
        var evicted: [(terminal: String, watch: Watch)] = []
        let installed = lock.withLock { () -> Bool in
            guard !cancelled, self.connection === connection, attachments[request.terminal] == nil else { return false }
            while watchers.count >= Self.maximumWatchers,
                  let oldest = watchers.min(by: { $0.value.watcher.detachedAt < $1.value.watcher.detachedAt }) {
                // The oldest detach gives way; it is finished below, once the lock is free.
                evicted.append((oldest.key, oldest.value))
                watchers[oldest.key] = nil
            }
            watcher.feedTail(tail(of: request))
            watchers[request.terminal] = Watch(watcher: watcher, channel: result.channel, generation: generation,
                                               tailChannel: request.channel)
            // The watcher owns the images now.
            imageStore { $0.drop(terminal: request.terminal) }
            return true
        }
        for (terminal, watch) in evicted {
            // What it kept goes to the store, whose budget decides.
            let kept = watch.watcher.finish(handedOver: true, discardBacklog: true)
            lock.withLock { imageStore { $0.put(kept, core: coreID, terminal: terminal, now: watch.watcher.detachedAt) } }
            connection.discard(channel: watch.channel, ifActiveGeneration: watch.generation)
        }
        guard installed else {
            connection.discard(channel: result.channel, ifActiveGeneration: generation)
            return
        }
        // Only the watcher's own lock is taken from here on, and the bytes are credited back as
        // soon as they are scanned.
        connection.route(channel: result.channel, ifActiveGeneration: generation, onData: { watcher.receive($0) },
                         onClose: { watcher.markEnded() })
    }
    private var lastEventSeq: UInt64 = 0
    private var eventsOpen = true
    var inputError: String? { lock.withLock { heldMessage } }
    private var layoutErrorHandler: (@Sendable (String) -> Void)?
    /// Told why the layout refused a dragged ratio, on the presentation's thread. Set before `run`.
    var onLayoutError: (@Sendable (String) -> Void)? {
        get { lock.withLock { layoutErrorHandler } }
        set { lock.withLock { layoutErrorHandler = newValue } }
    }
    /// Sizes Core reported in `size` events since the last arrangement: one that differs from an
    /// active stream's means another viewer took the terminal.
    private var reportedSizes: [String: (cols: Int, rows: Int)] = [:]
    /// Set when the window becomes active: its streams send their sizes again, since a window
    /// that was in the background may have left the terminal at another window's size.
    private var reassertSize = false
    private var shownZoom: String?
    private var shownMouseReporting: Set<String> = []
    /// Bumped by each find and by ending one, so an older find that is still searching stops
    /// before it moves the viewport or the highlight.
    private var findGeneration: UInt64 = 0
    /// The newest find request begun: an older one that begins later does nothing.
    private var newestFindRequest: UInt64 = 0
    /// The search the window has open: it goes on in a replacement attachment, once that one is painted.
    private var activeFind: (paneID: String, query: String)?
    /// The pane whose attachment was replaced while `activeFind` was on it, waiting for the new paint.
    private var findRestartPane: String?
    /// A deeper attach of a pane being tried beside the displayed one (#483, D7): fed by the drain, never drawn, never
    /// typed into, never answering Core. It moves no per-pane state until it replaces the displayed attachment.
    private var widening: [String: Attachment] = [:]
    /// An attach that Core has not answered yet (#561). The pane goes on as it is meanwhile, and so do the others.
    private struct PendingAttach {
        enum Reason {
            /// The pane has no stream.
            case shown
            /// The window became active, or watches only from now on.
            case changedMode
            /// The first picture is late.
            case latePicture
        }
        let call: CoreConnection.PendingCall
        let terminal: String
        let rect: HerdrRect
        let cell: (Int, Int)
        let colors: (foreground: TerminalRGB, background: TerminalRGB, cursor: TerminalRGB, ansi: [TerminalRGB])?
        let observe: Bool
        let history: Int
        let reason: Reason
        let start: UInt64

        func report(_ outcome: String, channel: UInt32? = nil, cols: Int = 0, rows: Int = 0) {
            TerminalPipelineMetrics.shared?.span("core-attach", start: start,
                detail: "result=\(outcome),observe=\(observe),history=\(history),candidate=false,channel=\(channel.map(String.init) ?? "none"),cols=\(cols),rows=\(rows),rect=\(rect.x):\(rect.y):\(rect.width):\(rect.height)")
        }
    }
    // Only the presentation's thread uses these.
    /// By terminal, one each: another waits until this one is answered.
    private var attaching: [String: PendingAttach] = [:]
    /// Panes whose attach Core refused, and when they may ask again.
    private var refused: [String: TimeInterval] = [:]
    /// Panes that were being attached when the window became active, each with the attachment it had then, if any. They take
    /// their size again once Core has answered.
    private var reassertLater: [String: UInt64?] = [:]
    /// Questions how far Core's events are, each for an attachment that waits to be typed into.
    private var barriers: [(terminal: String, attachment: UInt64, call: CoreConnection.PendingCall)] = []
    /// Until when a pane without a stream keeps the tab from being drawn, so that panes that come together show together.
    private var panesDeadline: TimeInterval = 0
    private var waitsForPanes = false

    /// Panes with their history that a new find asked a candidate for, taken by the layout pass.
    private var wideningRequests: [String] = []
    /// Candidates whose attach Core has not answered yet, each with a number of its own: an answer to one that is no longer
    /// here is closed.
    private var wideningAttaches: [String: (attach: UInt64, lines: Int)] = [:]
    /// What decides when a pane whose screen came first gets its history (`CoreHistoryTurn`, #561).
    private var lastKeyAt: TimeInterval = 0
    private var recentBytes = CoreRecentBytes()
    private var lineSpeed = CoreLineSpeed()
    /// The rows in which the window has text selected.
    private var selection: TerminalSelectedRows?
    /// Streams of dropped candidates and of displayed attachments a switch replaced, closed outside the lock.
    private var wideningDiscards: [(channel: UInt32, generation: UUID?, retiresInput: Bool)] = []
    /// Streams that took a pane's place, paid outside the lock what was held back of their credit (#561).
    private var shownCandidates: [(channel: UInt32, generation: UUID?)] = []
    /// Asked, outside the lock, to run the search again on a pane whose attachment was replaced.
    var onFindRestart: (@Sendable (String, String) -> Void)? {
        get { lock.withLock { findRestartHandler } }
        set { lock.withLock { findRestartHandler = newValue } }
    }
    private var findRestartHandler: (@Sendable (String, String) -> Void)?
    /// Monotonic identifier for each installed `Attachment` so selection generations never collide
    /// across re-attaches even when a core reuses a stream channel number.
    private var nextAttachmentID: UInt64 = 0
    /// Kept by the backend, which outlives this connection. It has a lock of its own, taken inside `lock`: work out the arguments of a
    /// call on it first.
    private var held: HeldTerminalInputs { backend.heldInputs }
    private var heldByPane: [String: HeldTerminalInputs.Pane] {
        get { held.panes }
        _modify { yield &held.panes }
    }
    private var shownHeldMessage: String?

    private static func heldClock() -> TimeInterval { HeldTerminalInputs.clock() }

    /// Called with `lock` held.
    private func hold(_ input: HeldTerminalInputs.Item, typed: Bool = true, for paneID: String) {
        let times = held.times
        heldByPane[paneID, default: .init(times: times)].hold(input, typed: typed, at: Self.heldClock())
    }

    private func isWaiting(_ paneID: String) -> Bool { heldByPane[paneID]?.isWaiting == true }
    private func takesTyping(_ paneID: String) -> Bool { attachments[paneID]?.initialModesReady == true && held.isConnected }

    private struct Attachment {
        let id: UInt64
        let terminal: String
        let channel: UInt32
        var channelGeneration: UUID? = nil
        let emulator: VTTerminal
        var rect: HerdrRect
        /// Watching only: Core keeps the size another viewer set, and takes no input from here.
        var observing = false
        var retryModeChangeAfter: TimeInterval = 0
        /// A watching stream whose core sends no RESIZE frames: it takes the size from `size`
        /// events instead.
        var followsSizeEvents = false
        /// The sizes this stream last asked for: a `size` event that reports one of them, late, is
        /// this window's own, not another viewer's.
        var sizesSent: [(cols: Int, rows: Int)] = []
        /// Keys held for this stream are still being sent: newer ones wait behind them.
        var draining = false
        /// A press only returned to the live screen: its drags and release stay here too.
        var swallowsClick = false
        var awaitingInitialPaint = true
        var initialComposeDeadline = ProcessInfo.processInfo.systemUptime + 0.025
        var receivedInitialBytes = false
        var seam: CoreHistorySeam
        var paint = CoreInitialPaintScanner()
        var initialModesReady = false
        /// Neither attach got its picture in time. It still counts when it comes; until then what is typed waits (`HeldTerminalInput`).
        var paintIsLate = false
        var paintDeadline = ProcessInfo.processInfo.systemUptime + 0.2
        var history = CoreTerminalPresentation.attachHistory
        /// Attached with its screen alone: the history that it is owed.
        var debt: CoreHistoryDebt?
        /// A new find has tried (or is trying) a deeper attach for this attachment, and one a switch made is born so:
        /// opening the bar again never starts another replay (#483).
        var findTried = false
        /// Whether the whole path takes AUTOMATIC_INPUT frames: the replies of a candidate that took the pane's place.
        var automatic = false
        /// For a candidate (`widening`): the id of the displayed attachment it would replace, when it began, and the
        /// time its paint may stay quiet until.
        var replacesID: UInt64 = 0
        var candidateStartedAt: TimeInterval = 0
        var candidateLimits = CoreFindWidening.Limits.find
        var candidateQuietUntil: TimeInterval = 0
        /// Since when the candidate could take the pane's place: its paint is complete, and holds more.
        var candidateReadySince: TimeInterval?
        /// When its rows are looked for again, after they were not where they should be.
        var candidateNextLook: TimeInterval = 0
        /// How long both streams must be quiet to be at the same output.
        var candidateSettling = CoreFindWidening.settling.lowerBound
        /// What this stream brought while there is a second one. For the attachment shown, with the queries it had answered then.
        var output: CoreOutputTail?
        var repliesBefore = 0
        /// For an attachment that took another's place unseen: where that one's rows are here.
        var move: HerdrHistoryMove?
        /// The scrollback generation `move` was made for: a clear or the other screen since makes its rows meaningless.
        var moveGeneration: UInt64?
        var barrierSeq: UInt64 = 0
        var remotelyClosed = false
        /// Kitty images of an earlier attach, restored where the new paint ends.
        var pendingImages: TerminalImageSet?
        /// The watcher that kept this terminal's images while the window was away: it stays open
        /// until this attachment's paint is over, then its images go in with `pendingImages`.
        var pendingWatcher: CoreImageWatcher?
        var hasPendingImages: Bool { pendingImages != nil || pendingWatcher != nil }

        /// Takes the watcher's images in, once it is time to restore them.
        private mutating func resolveWatcher() {
            guard let watcher = pendingWatcher else { return }
            pendingWatcher = nil
            let set = watcher.finish(handedOver: true)
            pendingImages = pendingImages.map { $0.merging(set) } ?? set
            if pendingImages?.isEmpty == true { pendingImages = nil }
        }

        func sent(_ size: (cols: Int, rows: Int)) -> Bool {
            sizesSent.contains { $0.cols == size.cols && $0.rows == size.rows }
        }

        mutating func recordSent(_ rect: HerdrRect) {
            sizesSent = Array((sizesSent + [(rect.width, rect.height)]).suffix(4))
        }
        var grid: [[HerdrCell]]
        var cursor: TerminalCursor?
        var images: [TerminalImage] = []
        /// The search match shown, in viewport cells (both ends included).
        var highlight: (start: (column: Int, row: Int), end: (column: Int, row: Int))?
        /// Every match in the viewport, per row: sorted column ranges (both ends included), built after a
        /// step of the search. Empty rows have none.
        var matchSpans: [[ClosedRange<Int>]] = []
        /// The emulator's step count when `matchSpans` was built: every step reads the viewport's matches again.
        var matchesStep = -1

        /// Builds `matchSpans` from the emulator's viewport matches and this attachment's grid: a match that
        /// ends on a wide character also covers its second cell.
        mutating func refreshMatches() {
            guard emulator.isSearching else {
                matchSpans = []
                matchesStep = -1
                return
            }
            matchesStep = emulator.searchStepCount
            var rows = [[ClosedRange<Int>]](repeating: [], count: grid.count)
            let width = grid.first?.count ?? 0
            for match in emulator.viewportMatches() where match.start.row < rows.count && width > 0 {
                for row in match.start.row...min(match.end.row, rows.count - 1) {
                    let from = row == match.start.row ? match.start.column : 0
                    var to = row == match.end.row ? match.end.column : width - 1
                    if row == match.end.row, to + 1 < width, grid[row][to + 1].skip { to += 1 }
                    guard from <= to, from < width else { continue }
                    rows[row].append(from...min(to, width - 1))
                }
            }
            for row in rows.indices where rows[row].count > 1 {
                var merged: [ClosedRange<Int>] = []
                for span in rows[row].sorted(by: { $0.lowerBound < $1.lowerBound }) {
                    if let last = merged.last, span.lowerBound <= last.upperBound + 1 {
                        merged[merged.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
                    } else {
                        merged.append(span)
                    }
                }
                rows[row] = merged
            }
            matchSpans = rows
        }
        var inbox = Data()
        var firstDataAt: UInt64?
        var measurementConnection: CoreConnection?
        var measurementGeneration: UUID?

        func send(_ frame: CoreFrame, on connection: CoreConnection?) {
            guard let connection, let channelGeneration else { return }
            try? connection.send(frame, ifActiveGeneration: channelGeneration)
        }

        func writePTY(_ data: Data) {
            guard !data.isEmpty else { return }
            measurementConnection?.recordPresentationDrain(data.count, channel: channel, generation: measurementGeneration)
            emulator.write(data)
        }

        /// Feeds output to the emulator and the paint scanner. Images waiting for their restore go
        /// in at the end of the paint, before anything the terminal prints after it: the parser is
        /// between sequences there, and the same pass draws the frame.
        mutating func ingest(_ data: Data, now: TimeInterval) {
            guard !data.isEmpty else {
                // A paint that never ends (past its deadline) and then goes quiet:
                // the images wait for no byte, they go in at the next point between sequences.
                if hasPendingImages, now >= paintDeadline {
                    restoreImagesWhenBetweenSequences(data)
                }
                return
            }
            let wasComplete = paint.isComplete
            let (data, dropped) = seam.filter(data)
            if dropped > 0 { measurementConnection?.recordPresentationDrain(dropped, channel: channel, generation: measurementGeneration) }
            let end = paint.append(data)
            if paint.isComplete { initialModesReady = true }
            if output != nil {
                if paint.isPainting || !paint.isComplete {
                    output?.restart(now: now)
                } else if let end = paint.pictureEnd {
                    output?.restart(now: now)
                    output?.append(Data(data.dropFirst(end)), now: now)
                } else {
                    output?.append(data, now: now)
                }
            }
            guard hasPendingImages else { return writePTY(data) }
            if let end {
                writePTY(data.prefix(end))
                restoreImagesWhenBetweenSequences(Data(data.dropFirst(end)))
            } else if wasComplete || now >= paintDeadline {
                // No paint end to go by: the next place between sequences.
                restoreImagesWhenBetweenSequences(data)
            } else {
                writePTY(data)
            }
        }

        /// Writes `data` after restoring the pending images at the first point between sequences,
        /// which is its start unless the parser is inside one. Without such a point in `data`,
        /// everything is written and the images wait.
        private mutating func restoreImagesWhenBetweenSequences(_ data: Data) {
            let (consumed, reached) = writePTYToGround(data)
            guard reached else {
                writePTY(data.dropFirst(consumed))
                return
            }
            resolveWatcher()
            if let images = pendingImages {
                pendingImages = nil
                emulator.restoreImages(images)
            }
            writePTY(data.dropFirst(consumed))
        }

        func writePTYToGround(_ data: Data) -> (consumed: Int, reached: Bool) {
            let result = emulator.writeToGround(data)
            if result.consumed > 0 {
                measurementConnection?.recordPresentationDrain(result.consumed, channel: channel, generation: measurementGeneration)
            }
            return result
        }

        func scrollback() -> HerdrPaneScrollback {
            let state = emulator.scrollbackState
            let generation = (id << 32) | (state.generation & 0xffff_ffff)
            return HerdrPaneScrollback(generation: generation, topRow: state.topRow, minRow: state.minRow,
                                       totalRows: state.totalRows, cols: state.cols,
                                       viewportRows: state.viewportRows, isAlternateScreen: state.isAlternateScreen,
                                       move: moveGeneration == generation ? move : nil,
                                       isLoadingHistory: debt?.isAsked == true && !state.isAlternateScreen)
        }

        /// Whether this stream, which is shown, and the one of `candidate` are at the same output, as far as can be told now.
        func isLevel(with candidate: Attachment, now: TimeInterval) -> Bool {
            guard let output, let theirs = candidate.output, !paint.isPainting else { return false }
            var settling = candidate.candidateSettling
            switch CoreOutputTail.relation(shown: output, second: theirs) {
            case .apart: return false
            case .same: return true
            case .whenQuiet: break
            case .unknown:
                // What came may be in the picture, or still on its way there. The screens tell, but not for a query: a second
                // answer to it would reach the program as typed text.
                if emulator.replyCount != repliesBefore { settling = CoreFindWidening.settling.upperBound }
                let end = emulator.prunedRows + emulator.scrollPosition.total, screen = end - emulator.rows..<end
                guard emulator.cursorPosition == candidate.emulator.cursorPosition,
                      move(to: candidate, finding: [screen]).rows.contains(integersIn: screen) else { return false }
            }
            return now >= quietSince(candidate) + settling
        }

        func quietSince(_ candidate: Attachment) -> TimeInterval {
            max(output?.changedAt ?? 0, candidate.output?.changedAt ?? 0, candidate.candidateReadySince ?? 0)
        }

        /// Where this attachment's rows are in `other`, when both have brought the same output, with those of `wanted` whose text
        /// is there. After a resize it may not be: Core paints a wrapped line as separate rows, which wrap anew here.
        func move(to other: Attachment, finding wanted: [Range<Int>]) -> HerdrHistoryMove {
            let here = scrollback(), there = other.scrollback()
            var move = HerdrHistoryMove(from: here.generation, shift: there.minRow + there.totalRows - here.minRow - here.totalRows)
            let held = there.minRow..<there.minRow + there.totalRows
            for rows in wanted {
                let rows = rows.clamped(to: here.minRow..<here.minRow + here.totalRows)
                guard !rows.isEmpty else { continue }
                let places = (move.row(rows.lowerBound)..<move.row(rows.upperBound - 1) + 1).clamped(to: held)
                let theirs = other.emulator.rowTexts(places)
                for (row, text) in zip(rows, emulator.rowTexts(rows)) {
                    let place = move.row(row)
                    if places.contains(place), theirs[place - places.lowerBound] == text { move.rows.insert(row) }
                }
            }
            return move
        }
    }

    init(backend: CoreSessionBackend) {
        self.backend = backend
        backend.heldInputs.claim(self)
    }

    // MARK: TerminalPresentation

    func run(cols: Int, rows: Int, cellWidth: Int, cellHeight: Int,
             onReady: () -> Void, onSurface: (HerdrSurface) -> Void,
             onAgents: ((HerdrAgentProjection) -> Void)?,
             onClipboard: ((String) -> Void)?) throws {
        do {
            try runConnected(cols: cols, rows: rows, cellWidth: cellWidth, cellHeight: cellHeight,
                             onReady: onReady, onSurface: onSurface, onAgents: onAgents, onClipboard: onClipboard)
        } catch {
            // `cancel()` closes the connection, so a request in flight, or the closed check right
            // after the wait, ends with "connection ended" when it races the cancellation. That is
            // the caller's own stop, not a failure to report.
            if lock.withLock({ cancelled }) { return }
            held.failed(self)
            throw error
        }
    }

    private func runConnected(cols: Int, rows: Int, cellWidth: Int, cellHeight: Int,
                              onReady: () -> Void, onSurface: (HerdrSurface) -> Void,
                              onAgents: ((HerdrAgentProjection) -> Void)?,
                              onClipboard: ((String) -> Void)?) throws {
        let connection = try backend.connect()
        let proceed = lock.withLock { () -> Bool in
            self.connection = connection
            invalidateTree()
            self.cols = max(cols, 1)
            self.rows = max(rows, 1)
            self.cellWidth = max(cellWidth, 1)
            self.cellHeight = max(cellHeight, 1)
            self.onClipboard = onClipboard
            self.coreID = connection.hello?.core.id ?? ""
            imageStore { $0.drop(coreOtherThan: coreID) }
            held.connected(self, coreID: coreID)
            return !cancelled
        }
        guard proceed else { connection.close(); return }
        defer {
            connection.close()
            var ended: [String: Watch] = [:]
            lock.withLock {
                self.connection = nil
                self.onClipboard = nil
                // The connection is gone: what the window showed stays for the same core's next one.
                for attachment in attachments.values { retire(attachment) }
                ended = watchers
                watchers = [:]
                watchRequests = []
                widening = [:]
                wideningRequests = []
                wideningAttaches = [:]
                wideningDiscards = []
                shownCandidates = []
                attaching = [:]
                refused = [:]
                reassertLater = [:]
                barriers = []
                for entry in pendingDrainClosed where !entry.attachment.inbox.isEmpty { entry.attachment.writePTY(entry.attachment.inbox) }
                invalidateTree()
                attachments = [:]
                pendingDrainClosed = []
                tab = nil
                updateFocusedViewers()
            }
            // The watchers' streams went with the connection; what they saw stays for the next one.
            // Collected here, with no lock held, since it may wait for the watchers' queue.
            for (terminal, watch) in ended {
                watch.watcher.finish()
                if !watch.watcher.isHandedOver {
                    let images = watch.watcher.images()
                    lock.withLock { imageStore { $0.put(images, core: coreID, terminal: terminal, now: watch.watcher.detachedAt) } }
                }
            }
        }
        try subscribe(on: connection)
        onReady()
        while true {
            let deadline = lock.withLock { () -> DispatchTime in
                let now = ProcessInfo.processInfo.systemUptime
                var deadlines = attachments.values.filter(asksForPaint).map(\.paintDeadline)
                // Never later than the loop would look anyway.
                deadlines += (attaching.values.map(\.call.deadline) + barriers.map(\.call.deadline)).map { min($0, now + 0.25) } + refused.values
                if waitsForPanes { deadlines.append(panesDeadline) }
                if !heldByPane.isEmpty {
                    let heldNow = Self.heldClock()
                    // Never later than the loop would look anyway.
                    deadlines += heldByPane.compactMap { pane, held in
                        held.nextTick(ready: takesTyping(pane), waitsForScreen: attachments[pane].map(awaitsPaint) ?? false)
                    }.map { now + min($0 - heldNow, 0.25) }
                }
                deadlines += attachments.values.filter(\.awaitingInitialPaint).map(\.initialComposeDeadline)
                deadlines += widening.values.compactMap {
                    var times = [$0.candidateNextLook]
                    if let ready = $0.candidateReadySince, let quiet = attachments[$0.terminal]?.quietSince($0) {
                        times += [ready + CoreFindWidening.levelLimit, ready + CoreFindWidening.hardLimit,
                                  quiet + $0.candidateSettling, quiet + CoreFindWidening.settling.upperBound]
                    }
                    return CoreFindWidening.nextCheck(quietUntil: $0.candidateQuietUntil, started: $0.candidateStartedAt,
                                                      painted: $0.initialModesReady, times: times, now: now, limits: $0.candidateLimits)
                }
                if let nextComposeDeadline, !waitsForPanes, !attachments.values.contains(where: \.awaitingInitialPaint) { deadlines.append(nextComposeDeadline) }
                return .now() + max(0, (deadlines.min() ?? (now + 0.25)) - now)
            }
            _ = wake.wait(timeout: deadline)
            if lock.withLock({ cancelled }) { return }
            if connection.isClosed || lock.withLock({ !eventsOpen }) { throw CoreProtocolError.closed }
            try autoreleasepool {
                let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                // Reading the tree waits for Core: what is here already does not wait for that.
                if lock.withLock({ tab?.id == wantedTab }) { try finishAttaches(on: connection) }
                guard try readTreeIfNeeded(on: connection) else {
                    if let surface = drain() { onSurface(surface) }
                    flushWideningDiscards(on: connection)
                    return
                }
                writeRatioIfDue()
                try finishAttaches(on: connection)
                finishBarriers(on: connection)
                try arrange(on: connection)
                startCandidates(on: connection)
                if let surface = drain() { onSurface(surface) }
                flushWideningDiscards(on: connection)
                try recoverInitialPaint(on: connection)
                serviceWatchers(on: connection)
                let channels = lock.withLock { attachments.map { ($0.key, $0.value.channel) } }
                for (terminal, channel) in channels { sendHeldInput(terminal, channel: channel, on: connection) }
                TerminalPipelineMetrics.shared?.record("core-cpu", fields: [
                    "nanos": String(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuStart)])
            }
        }
    }

    var ptyByteCounts: (received: Int, drained: Int) {
        lock.withLock { (connection?.presentationBytesReceived ?? 0, connection?.presentationBytesDrained ?? 0) }
    }

    var isReady: Bool { lock.withLock { connection?.isClosed == false && !attachments.isEmpty } }

    func cancel() {
        let current = lock.withLock { () -> CoreConnection? in
            cancelled = true
            updateFocusedViewers()
            return connection
        }
        current?.close()
        wake.signal()
    }

    func resize(cols: Int, rows: Int, cellWidth: Int, cellHeight: Int) {
        guard cols > 0, rows > 0 else { return }
        lock.withLock {
            self.cols = max(cols, 1)
            self.rows = max(rows, 1)
            self.cellWidth = max(cellWidth, 1)
            self.cellHeight = max(cellHeight, 1)
            dirty = true
        }
        wake.signal()
    }

    func updateHost(theme: WoolooTheme, focused: Bool) {
        #if WOOLOO_PROBES
        let mode = ProcessInfo.processInfo.environment["WOOLOO_CORE_E2E_MODE"]
        let focused = mode == "active" ? true : (mode == "observer" || (mode == "promotion" && !probePromoted) ? false : focused)
        #endif
        let colors = (foreground: TerminalRGB(theme.foreground), background: TerminalRGB(theme.background),
                      cursor: TerminalRGB(theme.cursor), ansi: theme.ansi.map(TerminalRGB.init))
        lock.withLock {
            self.theme = colors
            self.findColors = FindColors(theme)
            if focused && windowFocused == false {
                reassertSize = true
                for terminal in attachments.keys { attachments[terminal]?.retryModeChangeAfter = 0 }
            }
            windowFocused = focused
            updateFocusedViewers()
            for attachment in attachments.values { Self.apply(colors, to: attachment.emulator) }
            dirty = true
        }
        sendFocusAndFacts()
        wake.signal()
    }

    #if WOOLOO_PROBES
    func resetProbePromotion() {
        lock.withLock {
            probePromoted = false
            windowFocused = false
            dirty = true
            updateFocusedViewers()
        }
        sendFocusAndFacts()
        wake.signal()
    }
    #endif

    func discardPendingInput() { held.lose(.connection, by: self, withSent: false) }

    func setTerminalPanelVisible(_ visible: Bool) {
        let retired = lock.withLock { () -> [Attachment] in
            isTerminalPanelVisible = visible
            if visible { reassertSize = true; dirty = true; return [] }
            let retired = Array(attachments.values)
            for attachment in retired { retire(attachment) }
            attachments = [:]
            updateFocusedViewers()
            return retired
        }
        for attachment in retired {
            connection?.retireInput(generation: attachment.channelGeneration)
            attachment.send(CoreFrame(channel: attachment.channel, kind: .focus, payload: Data([0])), on: connection)
            discardStream(attachment, on: connection)
        }
        wake.signal()
    }

    func focus(tabID: String) {
        reconcileSelection(tabID: tabID, paneID: nil)
    }

    func reconcileSelection(tabID: String, paneID: String?) {
        let retired = lock.withLock { () -> [Attachment] in
            if wantedTab != tabID {
                visualRevision &+= 1
                wantedTab = tabID
                pendingPriorityPane = nil
                priorityProgress = false
                nextComposeDeadline = nil
                uncomposedBytes = 0
                uncomposedRows = 0
                uncomposedDataAt = nil
                focusedPane = paneID
                needsTree = true
                let retired = Array(attachments.values)
                for attachment in retired { retire(attachment) }
                attachments = [:]
                updateFocusedViewers()
                return retired
            }
            if let paneID, focusedPane != paneID { focusedPane = paneID; dirty = true }
            if let paneID {
                let knownInCurrent = tab?.id == tabID && tab?.root.terminals.contains(paneID) == true
                if !knownInCurrent && !cachedTab(tabID, contains: paneID) {
                    invalidateTree()
                }
            }
            return []
        }
        for attachment in retired {
            connection?.retireInput(generation: attachment.channelGeneration)
            attachment.send(CoreFrame(channel: attachment.channel, kind: .focus, payload: Data([0])), on: connection)
            discardStream(attachment, on: connection)
        }
        sendFocusAndFacts()
        wake.signal()
    }

    @discardableResult
    func focus(paneID: String) -> Bool {
        let known = lock.withLock { () -> Bool in
            guard tab?.root.terminals.contains(paneID) == true else {
                if let wantedTab, cachedTab(wantedTab, contains: paneID) {
                    // A tab just selected whose tree is not installed yet: the cached tree has the
                    // pane, so install it from there instead of reading the tree again.
                    needsTree = true
                } else {
                    // A pane this tab does not show yet, such as one just split off: read the tree,
                    // which focuses it if it is there.
                    invalidateTree()
                }
                focusedPane = paneID
                return false
            }
            if focusedPane != paneID { focusedPane = paneID; dirty = true }
            return true
        }
        if known { sendFocusAndFacts() } else { wake.signal() }
        return known
    }

    func focus(workspaceID: String) {}

    /// Shows a dragged ratio at once; the `wooloo` document gets it once the drag rests.
    @discardableResult
    func setSplitRatio(tabID: String, path: [Bool], ratio: Double) -> Bool {
        let shown = lock.withLock { () -> Bool in
            guard let current = tab, current.id == tabID else { return false }
            tab = (current.id, current.root.settingRatio(ratio, at: path[...]))
            pendingRatio = (tabID, path, ratio, Date().addingTimeInterval(Self.ratioWriteDelay))
            dirty = true
            return true
        }
        wake.signal()
        return shown
    }

    /// Called while the emulator parses output, under `lock`; an attach that was not installed
    /// parses without it, so it has no clipboard.
    private func copyToClipboard(_ text: String) {
        onClipboard?(text)
    }

    /// What decides whether input for a pane is written at once or waits. `sendInput` holds typed
    /// input back on `typedInputWaits`, and `pasteNow` writes only when `writesImmediately`, which
    /// is built on it, so neither can write where the other would wait.
    struct InputGate: Equatable {
        /// Watching only: core takes no input from an observer.
        var observing = false
        var modesReady = true
        /// Nil until the window reports its focus.
        var windowFocused: Bool? = true
        var panelVisible = true
        var onWantedTab = true
        /// The attachment is still behind an event the core sent.
        var barrierBehind = false
        /// Input for the pane is already waiting, which this must not overtake.
        var holdsInput = false
        /// Checked where `sendInput` handles them, outside its typed-input test.
        var refusesInput = false
        var draining = false
        var remotelyClosed = false

        var typedInputWaits: Bool {
            observing || !modesReady || windowFocused != true || !panelVisible || !onWantedTab || barrierBehind || holdsInput
        }
        var writesImmediately: Bool { !typedInputWaits && !refusesInput && !draining && !remotelyClosed }
    }

    /// Called with `lock` held.
    private func inputGate(for paneID: String, _ attachment: Attachment) -> InputGate {
        InputGate(observing: attachment.observing, modesReady: attachment.initialModesReady,
                  windowFocused: windowFocused, panelVisible: isTerminalPanelVisible,
                  onWantedTab: tab?.id == wantedTab, barrierBehind: attachment.barrierSeq > lastEventSeq,
                  holdsInput: isWaiting(paneID),
                  refusesInput: heldByPane[paneID]?.refuses(at: Self.heldClock(), ready: takesTyping(paneID)) == true,
                  draining: attachment.draining,
                  remotelyClosed: attachment.remotelyClosed)
    }

    /// Pastes only if it can be written in this call, as typing would be: nothing is queued, so
    /// a note cannot arrive later over what the person has typed since. `bracketedOnly` refuses
    /// a paste the program has not asked to be bracketed.
    func pasteNow(_ text: String, to paneID: String, bracketedOnly: Bool) -> TerminalPasteOutcome {
        enum Pick {
            case refuse(TerminalPasteOutcome)
            case write(CoreConnection, UInt32, UUID, Data)
        }
        let pick = lock.withLock { () -> Pick in
            guard let connection, let attachment = attachments[paneID],
                  inputGate(for: paneID, attachment).writesImmediately,
                  let generation = attachment.channelGeneration else { return .refuse(.notReady) }
            let emulator = attachment.emulator
            if bracketedOnly && !emulator.mode(2004) { return .refuse(.notBracketed) }
            return .write(connection, attachment.channel, generation, emulator.encodePaste(text))
        }
        switch pick {
        case .refuse(let outcome): return outcome
        case .write(let connection, let channel, let generation, let bytes):
            do {
                try connection.send(CoreFrame(channel: channel, kind: .data, payload: bytes), ifActiveGeneration: generation)
            } catch { return .notReady }
            lock.withLock { lastKeyAt = ProcessInfo.processInfo.systemUptime }
            // What typing does around a write, once it went: back to the live screen, and the
            // answer may bypass visual pacing. A write that failed changes nothing, so a retry
            // does not register it twice.
            let redraw = lock.withLock { () -> Bool in
                let now = Self.heldClock(), times = held.times
                _ = heldByPane[paneID, default: .init(times: times)].takesKey(at: now, ready: true)
                heldByPane[paneID]?.wrote(at: now)
                expectInputReply(from: paneID)
                guard let attachment = attachments[paneID] else { return false }
                var moved = false
                if !attachment.emulator.isAtBottom { attachment.emulator.scrollToBottom(); moved = true }
                if attachment.highlight != nil { attachments[paneID]?.highlight = nil; moved = true }
                if moved { dirty = true }
                return moved
            }
            if redraw { wake.signal() }
            TerminalPipelineMetrics.shared?.inputSent(bytes: bytes.count)
            return .sent
        }
    }

    func sendInput(_ event: HerdrInputEvent, to paneID: String) -> Bool {
        // `accepted`: the pane is attached and took the event, even when it has nothing to send,
        // such as a drag the program's mouse mode does not report.
        let lockStart = TerminalPipelineMetrics.now()
        let (connection, channel, channelGeneration, bytes, accepted, redraw, lockEnd) = lock.withLock { () -> (CoreConnection?, UInt32?, UUID?, Data?, Bool, Bool, UInt64) in
            let lockEnd = TerminalPipelineMetrics.now()
            if event.isTyped { lastKeyAt = ProcessInfo.processInfo.systemUptime }
            guard held.isConnected else {
                if event.isTyped { held.refuse(paneID) }
                return (nil, nil, nil, nil, false, false, lockEnd)
            }
            if event.isTyped {
                let ready = takesTyping(paneID), times = held.times
                let taken = heldByPane[paneID, default: .init(times: times)].takesKey(at: Self.heldClock(), ready: ready)
                guard taken else { return (nil, nil, nil, nil, false, true, lockEnd) }
            } else if heldByPane[paneID]?.isRefusing == true, !takesTyping(paneID) {
                return (nil, nil, nil, nil, false, false, lockEnd)
            }
            guard let attachment = attachments[paneID] else {
                if case .mouse(let mouse) = event {
                    switch mouse.kind {
                    case .scrollUp, .scrollDown, .scrollLeft, .scrollRight:
                        return (nil, nil, nil, nil, false, false, lockEnd)
                    default: break
                    }
                }
                hold(.event(event), for: paneID)
                return (nil, nil, nil, nil, true, true, lockEnd)
            }
            // ⌘C without a selection encodes only under the kitty keyboard protocol, as in
            // Ghostty. Without it the program gets nothing: the key neither waits for nor starts
            // an active attach, and the screen stays where it is.
            if case .key(let name) = event, name.hasPrefix("cmd+"), attachment.initialModesReady,
               attachment.emulator.encodeKey(name)?.isEmpty != false {
                return (nil, nil, nil, nil, true, false, lockEnd)
            }
            if event.isTyped && inputGate(for: paneID, attachment).typedInputWaits {
                if attachment.observing {
                    TerminalPipelineMetrics.shared?.record("core-promotion")
                    #if WOOLOO_PROBES
                    if ProcessInfo.processInfo.environment["WOOLOO_CORE_E2E_MODE"] == "promotion" {
                        probePromoted = true
                        windowFocused = true
                    }
                    #endif
                }
                hold(.event(event), for: paneID)
                return (nil, nil, nil, nil, true, true, lockEnd)
            }
            let emulator = attachment.emulator
            func deliver(_ bytes: Data?, accepted: Bool, redraw: Bool) -> (CoreConnection?, UInt32?, UUID?, Data?, Bool, Bool, UInt64) {
                if attachment.draining {
                    if let bytes, !bytes.isEmpty { hold(.bytes(bytes), typed: event.isTyped, for: paneID) }
                    return (nil, nil, nil, nil, true, redraw, lockEnd)
                }
                if let bytes, !bytes.isEmpty { expectInputReply(from: paneID) }
                return (self.connection, attachment.channel, attachment.channelGeneration, bytes, accepted, redraw, lockEnd)
            }
            let bytes: Data?
            switch event {
            case .mouse(let mouse):
                switch mouse.kind {
                case .drag, .up:
                    if attachment.swallowsClick {
                        if case .up = mouse.kind { attachments[paneID]?.swallowsClick = false }
                        return (nil, nil, nil, nil, true, false, lockEnd)
                    }
                case .down:
                    attachments[paneID]?.swallowsClick = false
                default:
                    break
                }
                // Keep viewport coordinates until the active attach has sized the terminal. While its screen is still coming, the
                // mouse waits behind what was typed, and is encoded with the modes that the screen brings.
                let waitsBehindTyping = !attachment.observing && !attachment.initialModesReady &&
                    (attachment.draining || isWaiting(paneID))
                // The wheel is arrow keys for a full-screen program that does not ask for the mouse.
                let wheelTypes = waitsBehindTyping && emulator.isAlternateScreen && emulator.mode(1007) && mouse.scrollsUpOrDown
                if (attachment.observing || waitsBehindTyping) && emulator.isAtBottom && (emulator.reportsMouse || wheelTypes) {
                    switch mouse.kind {
                    case .scrollUp, .scrollDown, .scrollLeft, .scrollRight:
                        guard waitsBehindTyping else { break }
                        hold(.mouse(mouse), typed: false, for: paneID)
                        return (nil, nil, nil, nil, true, true, lockEnd)
                    case .down, .drag, .up:
                        hold(.mouse(mouse), typed: false, for: paneID)
                        return (nil, nil, nil, nil, true, true, lockEnd)
                    }
                }
                let input = Self.mouseInput(mouse, to: emulator)
                // Past the top of what there is.
                if input.scrolled, case .scrollUp = mouse.kind, emulator.scrollPosition.offset == 0 { askForHistory(of: paneID, deep: false) }
                // A press that returned to the live screen is not reported, nor is the rest of it.
                if case .down = mouse.kind, input.scrolled { attachments[paneID]?.swallowsClick = true }
                if input.scrolled { dirty = true }
                if attachment.observing {
                    // Core takes no input from an observer. A click can come before the window's
                    // activation: it waits for the active attach, which it starts, as keys do.
                    // Wheel reports reach windows in the background too, so they never do.
                    switch mouse.kind {
                    case .down, .up, .drag:
                        if let bytes = input.bytes, !bytes.isEmpty { hold(.bytes(bytes), typed: false, for: paneID) }
                    case .scrollUp, .scrollDown, .scrollLeft, .scrollRight:
                        break
                    }
                    return (nil, nil, nil, nil, true, true, lockEnd)
                }
                return deliver(input.bytes, accepted: true, redraw: input.scrolled)
            case .text(let text): bytes = Data(text.utf8)
            case .paste(let text): bytes = emulator.encodePaste(text)
            case .key(let name):
                bytes = emulator.encodeKey(name)
            }
            if attachment.observing {
                TerminalPipelineMetrics.shared?.record("core-promotion")
                // The window attaches actively once it is active; keys typed meanwhile wait for
                // that. Keys can come before the window's activation reaches here, and typing
                // into a pane makes it active anyway, so held keys also start the active attach.
                if let bytes, !bytes.isEmpty { hold(.bytes(bytes), for: paneID) }
                return (nil, nil, nil, nil, true, true, lockEnd)
            }
            // Typing returns to the live screen, as in other terminals, at once even when the
            // program echoes nothing.
            var moved = false
            if !emulator.isAtBottom { emulator.scrollToBottom(); moved = true }
            if attachment.highlight != nil { attachments[paneID]?.highlight = nil; moved = true }
            if moved { dirty = true }
            return deliver(bytes, accepted: false, redraw: moved)
        }
        let encodeEnd = TerminalPipelineMetrics.now()
        if event.isTyped, let metrics = TerminalPipelineMetrics.shared {
            metrics.interval("core-send-lock", start: lockStart, end: lockEnd)
            metrics.interval("core-encode", start: lockEnd, end: encodeEnd)
        }
        if redraw { wake.signal() }
        guard let connection, let channel, let channelGeneration, let bytes, !bytes.isEmpty else { return accepted }
        do {
            try connection.send(CoreFrame(channel: channel, kind: .data, payload: bytes), ifActiveGeneration: channelGeneration)
            if event.isTyped { heldByPane[paneID]?.wrote(at: Self.heldClock()) }
            TerminalPipelineMetrics.shared?.inputSent(bytes: bytes.count)
            return true
        } catch {
            if case CoreProtocolError.closed = error, !connection.isClosed {
                // Only this stream has closed: the key waits for the next one.
                guard event.isTyped else { return false }
                lock.withLock { hold(.event(event), for: paneID) }
                wake.signal()
                return true
            }
            // The connection is broken, before the thread that reads it knows.
            held.failed(self)
            if event.isTyped { held.refuse(paneID) }
            connection.close()
            wake.signal()
            return false
        }
    }

    /// Searches in bounded steps, letting go of the lock between them so output, drawing and
    /// input go on during a long scrollback search. A newer find or `endFind` stops it.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    func find(_ query: String, in paneID: String, older: Bool, request: UInt64) -> TerminalFindResult? {
        search(query, in: paneID, older: older, request: request, restart: false)
    }

    /// Runs the search again where it was, after its pane was attached again: nothing unless the window's
    /// active search is still this query on this pane when it begins, so a search the bar ended, or a newer
    /// query, is never overtaken by a restart that was put off on its way here.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    func restartFind(_ query: String, in paneID: String, request: UInt64) -> TerminalFindResult? {
        search(query, in: paneID, older: true, request: request, restart: true)
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    private func search(_ query: String, in paneID: String, older: Bool, request: UInt64, restart: Bool) -> TerminalFindResult? {
        let begun = lock.withLock { () -> UInt64? in
            // Finds run on worker threads, which may begin them out of order.
            guard request >= newestFindRequest else { return nil }
            if restart {
                guard let active = activeFind, active.paneID == paneID, active.query == query else { return nil }
            }
            newestFindRequest = request
            findGeneration &+= 1
            activeFind = (paneID, query)
            findRestartPane = nil
            // One search at a time: another pane's would go on following every write.
            for terminal in attachments.keys where terminal != paneID {
                attachments[terminal]?.emulator.endSearch()
                if attachments[terminal]?.highlight != nil {
                    attachments[terminal]?.highlight = nil
                    dirty = true
                }
            }
            return findGeneration
        }
        guard let generation = begun else { return nil }
        var searchingChannel: UInt32?
        var result: TerminalFindResult?
        while true {
            let finished = lock.withLock { () -> Bool in
                guard findGeneration == generation else { return true }
                guard let attachment = attachments[paneID] else {
                    // Not attached yet (the bar moved to a pane of another tab): the search starts once its paint is over.
                    findRestartPane = paneID
                    return true
                }
                // A replacement attachment has its own emulator and search state.
                if searchingChannel != attachment.channel {
                    searchingChannel = attachment.channel
                    guard attachment.emulator.beginFind(query) else {
                        if activeFind?.paneID == paneID { activeFind = nil }
                        attachments[paneID]?.highlight = nil
                        dirty = true
                        return true
                    }
                }
                guard attachment.emulator.continueFind() else { return false }
                dirty = true
                let match = attachment.emulator.selectMatch(older: older)
                if let match {
                    result = TerminalFindResult(index: match.index, total: match.total)
                }
                if let start = match?.start, let end = match?.end {
                    attachments[paneID]?.highlight = (start, end)
                } else {
                    attachments[paneID]?.highlight = nil
                }
                return true
            }
            if finished { break }
            // Give input and rendering threads a turn between bounded searches: at least three times
            // the step, so the lock is held a quarter of the time at most.
            let step = lock.withLock { attachments[paneID]?.emulator.lastFindStepNanoseconds ?? 0 }
            Thread.sleep(forTimeInterval: Self.findPause(afterStepNanoseconds: step))
        }
        wake.signal()
        return result
    }

    /// How many steps long a search rests between two of its steps: the lock is held 1 / (1 + this) of the time at most.
    static let findRestFactor = 3.0

    /// How long `find` sleeps, lock released, after a step that took `step` nanoseconds.
    static func findPause(afterStepNanoseconds step: UInt64) -> TimeInterval {
        max(0.001, Double(step) * findRestFactor / 1e9)
    }

    /// Runs `body` on `paneID`'s emulator under the lock (tests only).
    func withEmulator<T>(_ paneID: String, _ body: (VTTerminal) -> T) -> T? {
        lock.withLock { attachments[paneID].map { body($0.emulator) } }
    }

    /// Whether `paneID`'s emulator has a search open.
    func isSearching(in paneID: String) -> Bool {
        lock.withLock { attachments[paneID]?.emulator.isSearching == true }
    }

    func findStatus(in paneID: String) -> TerminalFindStatus? {
        lock.withLock {
            // A pane that is not shown now (hidden by a zoom, the panel or another tab) answers as having no search:
            // the window's search waits for its next attach, and the bar shows nothing meanwhile.
            guard let attachment = attachments[paneID] else { return nil }
            if let status = attachment.emulator.searchStatus() {
                // The older lines that the find asked for are on their way: this is not all.
                let isPartial = attachment.debt?.isAsked == true && !attachment.emulator.isAlternateScreen
                return TerminalFindStatus(total: status.total, index: status.selected, complete: status.complete && !isPartial)
            }
            // The window's search is on this pane but has not started on this attachment yet (between the
            // attach and the end of its paint): in progress, not "No results".
            if activeFind?.paneID == paneID { return TerminalFindStatus(total: 0, index: nil, complete: false) }
            return nil
        }
    }

    func searchedLines(in paneID: String) -> Int? {
        lock.withLock { attachments[paneID]?.emulator.scrollPosition.total }
    }

    func endFind() {
        lock.withLock {
            findGeneration &+= 1
            activeFind = nil
            findRestartPane = nil
            for terminal in attachments.keys {
                attachments[terminal]?.emulator.endSearch()
                attachments[terminal]?.highlight = nil
            }
            dirty = true
        }
        wake.signal()
    }

    func selectedText(in paneID: String, generation: UInt64,
                      fromRow startRow: Int, column startColumn: Int,
                      toRow endRow: Int, column endColumn: Int) -> String? {
        lock.withLock {
            guard let attachment = attachments[paneID] else { return nil }
            var generation = generation
            var start = (row: startRow, column: startColumn), end = (row: endRow, column: endColumn)
            if attachment.id != generation >> 32 {
                // Selected before the switch, and read before the window has a surface of the new attachment.
                let scrollback = attachment.scrollback()
                guard let move = scrollback.move, move.from == generation, startRow <= endRow else { return nil }
                let isAll = selection.map { $0.isAll && $0.paneID == paneID && $0.generation == generation } ?? false
                guard isAll || move.covers(startRow...endRow) else { return nil }
                if isAll {
                    (start, end) = move.everything(to: end, in: scrollback)
                } else {
                    (start.row, end.row) = (move.row(start.row), move.row(end.row))
                }
                generation = scrollback.generation
            }
            return attachment.emulator.text(fromRow: start.row, column: start.column, toRow: end.row, column: end.column,
                                            generation: generation & 0xffff_ffff)
        }
    }

    func setSelection(_ selection: TerminalSelectedRows?) { lock.withLock { self.selection = selection } }

    func sendPopupInput(_ event: HerdrInputEvent, terminalID: String) -> Bool { false }
    func closePopup() -> Bool { false }

    // MARK: Tree, attaching and drawing

    /// Terminal and document events mean the tab's tree or its terminals may have changed.
    private func subscribe(on connection: CoreConnection) throws {
        let subscribed = try connection.call("events.subscribe", [:], as: CoreSubscribeResult.self)
        lock.withLock { lastEventSeq = subscribed.seq }
        guard let channel = subscribed.channel else { return }
        var lines = CoreEventLines()
        connection.route(channel: channel, onData: { [weak self] data in
            let events = lines.append(data)
            guard !events.isEmpty else { return }
            self?.receive(events)
        }, onClose: { [weak self] in
            self?.eventsEnded()
        })
    }

    // The event handlers stay out of `subscribe`'s closures: inlined there, Swift 6.4
    // (Xcode 27) crashes in AllocBoxToStack while optimizing `subscribe` (-O).
    private func receive(_ events: [CoreEvent]) {
        lock.withLock {
            for event in events {
                if let seq = event.seq {
                    if seq > lastEventSeq + 1 {
                        held.lose(.events, by: self, withSent: false)
                        invalidateTree()
                    }
                    lastEventSeq = max(lastEventSeq, seq)
                }
                if ["lost", "restarted", "finished", "missed"].contains(event.type ?? "") {
                    let affected = event.terminal.map { [$0] } ?? Array(heldByPane.keys)
                    // Lost events don't touch the keys that go straight on.
                    if event.type == "missed" {
                        held.lose(.events, by: self, in: event.terminal, withSent: false)
                    } else {
                        held.programEnded(in: event.terminal, by: self)
                    }
                    for terminal in affected {
                        // The program there is gone or changed: its images are not the next one's.
                        imageStore { $0.drop(terminal: terminal) }
                        dropWatching(terminal)
                    }
                    if event.terminal == nil {
                        imageStore { $0.removeAll() }
                        for terminal in Array(attachments.keys) { dropWatching(terminal) }
                        for terminal in Array(watchers.keys) { dropWatching(terminal) }
                    }
                }
            }
            for event in events where event.type == "size" {
                if let terminal = event.terminal, let cols = event.data?.cols, let rows = event.data?.rows {
                    reportedSizes[terminal] = (cols, rows)
                }
            }
            // Heartbeats and non-structural terminal metadata change no tree.
            if events.contains(where: { event in
                guard let type = event.type else { return false }
                return !Self.nonStructuralEventTypes.contains(type)
            }) { invalidateTree() }
        }
        wake.signal()
    }

    private func eventsEnded() {
        lock.withLock {
            eventsOpen = false
            // `cancel()` closes the connection too: who leaves it has lost nothing.
            if !cancelled { held.lose(.connection, by: self, withSent: true, awaitsScreen: true) }
            invalidateTree()
        }
        wake.signal()
    }

    /// Called only with lock held. Whether the cached tree shows `paneID` in `tabID`.
    private func cachedTab(_ tabID: String, contains paneID: String) -> Bool {
        guard let cached = cachedStructure, let loc = cached.structure.tab(tabID) else { return false }
        return cached.structure.spaces[loc.space].tabs[loc.tab].root.terminals.contains(paneID)
    }

    /// Called only with lock held. Selection changes can reuse the structure; mutations cannot.
    private func invalidateTree() {
        treeGeneration += 1
        cachedStructure = nil
        needsTree = true
    }

    private func readTreeIfNeeded(on connection: CoreConnection) throws -> Bool {
        let request = lock.withLock { () -> (UInt64, String, ObjectIdentifier, CoreLayoutStore)? in
            let layoutStore = backend.currentLayoutStore
            if Date().timeIntervalSince(lastTreeRead) >= Self.refreshInterval ||
                cachedStructure.map({ $0.layoutStore != layoutStore }) == true {
                invalidateTree()
            }
            guard let wanted = wantedTab, pendingRatio == nil else { return nil }
            guard needsTree else { return nil }
            if let cachedStructure {
                if cachedStructure.structure.tab(wanted) != nil {
                    installTree(cachedStructure, wanted: wanted)
                    return nil
                }
                invalidateTree()
            }
            return (treeGeneration, wanted, ObjectIdentifier(connection), layoutStore)
        }
        guard let (generation, wanted, connectionID, layoutStore) = request else { return true }
        let start = TerminalPipelineMetrics.now()
        let arrangement = try backend.arrangement(on: connection)
        TerminalPipelineMetrics.shared?.span(
            "core-read-tree", start: start,
            detail: "spaces=\(arrangement.structure.spaces.count),terminals=\(arrangement.terminals.count)")
        return lock.withLock {
            guard self.connection.map(ObjectIdentifier.init) == connectionID,
                  backend.currentLayoutStore == layoutStore, arrangement.layoutStore == layoutStore,
                  treeGeneration == generation, wantedTab == wanted, pendingRatio == nil else {
                needsTree = true
                wake.signal()
                return false
            }
            cachedStructure = arrangement
            lastTreeRead = Date()
            installTree(arrangement, wanted: wanted)
            return true
        }
    }

    private func installTree(_ arrangement: CoreSessionBackend.Arrangement, wanted: String) {
        let found = arrangement.structure.tab(wanted).map { arrangement.structure.spaces[$0.space].tabs[$0.tab].root }
        let existing = Set(arrangement.terminals.map(\.address))
        held.shows(arrangement.terminals, by: self)
        if let active = activeFind, !existing.contains(active.paneID) {
            activeFind = nil
            findRestartPane = nil
        }
        imageStore { $0.drop(notIn: existing) }
        // Terminals no longer in the tree are not watched, and nothing of theirs is restored.
        for terminal in Set(watchers.keys).union(watchRequests.map(\.terminal)).union(attachments.keys) where !existing.contains(terminal) {
            dropWatching(terminal)
        }
        terminalInfo = Dictionary(arrangement.terminals.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
        needsTree = false
        if let found {
            if tab?.id != wanted { tabBootID = "core-\(wanted)-\(UUID().uuidString)" }
            if tab?.id != wanted || tab?.root != found { dirty = true }
            tab = (wanted, found)
        } else {
            tab = nil
        }
        updateFocusedViewers()
    }

    private func writeRatioIfDue() {
        let due = lock.withLock { () -> (tab: String, path: [Bool], ratio: Double)? in
            guard let pending = pendingRatio, pending.due <= Date() else { return nil }
            pendingRatio = nil
            return (pending.tab, pending.path, pending.ratio)
        }
        guard let due else { return }
        do {
            try backend.setSplitRatio(tabID: due.tab, path: due.path, ratio: due.ratio)
            lock.withLock { invalidateTree() }
        } catch {
            // The tree still shows the dragged ratio: read the stored one again at once.
            lock.withLock { invalidateTree() }
            wake.signal()
            if let refusal = error as? CoreLayoutRefusal { onLayoutError?(refusal.localizedDescription) }
        }
    }

    /// Attaches to the tab's terminals that have no stream, closes the streams of terminals it
    /// no longer shows and resizes the rest to their places in the layout.
    private func arrange(on connection: CoreConnection) throws {
        // Until the window says whether it is active, nothing attaches.
        guard lock.withLock({ windowFocused != nil }) else { return }
        let zoom = lock.withLock { tab?.id }.flatMap(backend.zoomedPane(in:))
        let (placed, current, size, colors) = lock.withLock { () -> ([(terminal: String, rect: HerdrRect)], [String: Attachment], (Int, Int), _) in
            let area = HerdrRect(x: 0, y: 0, width: cols, height: rows)
            if zoom != shownZoom { shownZoom = zoom; dirty = true }
            let visible = tab.map { CoreLayout.visible($0.root, zoomed: zoom) }
            return (isTerminalPanelVisible ? visible.map { CoreLayout.panes($0, in: area) } ?? [] : [], attachments, (cellWidth, cellHeight), theme)
        }
        let wanted = Set(placed.map(\.terminal)), inFlight = Set(attaching.keys), now = ProcessInfo.processInfo.systemUptime
        refused = refused.filter { wanted.contains($0.key) && $0.value > now }
        reassertLater = reassertLater.filter { wanted.contains($0.key) }
        for (terminal, attachment) in current where !wanted.contains(terminal) {
            lock.withLock {
                retire(attachment)
                attachments[terminal] = nil
                updateFocusedViewers()
                dirty = true
            }
            connection.retireInput(generation: attachment.channelGeneration)
            attachment.send(CoreFrame(channel: attachment.channel, kind: .focus, payload: Data([0])), on: connection)
            discardStream(attachment, on: connection)
        }
        // A window that becomes active types and sizes its terminals again: attach afresh.
        let (focused, typedInto, reported) = lock.withLock { () -> (Bool, Set<String>, [String: (cols: Int, rows: Int)]) in
            defer { reportedSizes = [:] }
            return (windowFocused == true, Set<String>(), reportedSizes)
        }
        /// Attaches `terminal` afresh. The new attachment replaces the old one in one step once Core
        /// answers, so keys typed meanwhile are held by an observer and sent on the new stream, never
        /// dropped for want of an attachment.
        func replace(_ terminal: String, _ attachment: Attachment, observe: Bool) throws {
            guard attaching[terminal] == nil, let rect = placed.first(where: { $0.terminal == terminal })?.rect else { return }
            let canReplace = lock.withLock {
                guard let live = attachments[terminal], live.channel == attachment.channel,
                      ProcessInfo.processInfo.systemUptime >= live.retryModeChangeAfter else { return false }
                return !observe || windowFocused == false
            }
            guard canReplace else { return }
            try beginAttach(terminal, rect: rect, cell: size, colors: colors, observe: observe, because: .changedMode, on: connection)
        }
        for (terminal, attachment) in current where attachment.observing && focused && wanted.contains(terminal) {
            try replace(terminal, attachment, observe: false)
        }
        // A background window's stream watches instead once Core reports that another viewer
        // resized the terminal: a stream that is not watching hears of no other size, and only
        // the window someone is using sizes the terminal. Without such a report this window may
        // be the only viewer, so it keeps sizing the terminal to its layout.
        for (terminal, attachment) in current where !attachment.observing && !focused && !typedInto.contains(terminal) {
            guard let other = reported[terminal], !attachment.sent(other) else { continue }
            try replace(terminal, attachment, observe: true)
        }
        // Observers whose core sends no RESIZE frames follow the size events instead.
        for (terminal, size) in reported {
            lock.withLock {
                guard let attachment = attachments[terminal], attachment.followsSizeEvents else { return }
                Self.resize(attachment, in: &attachments, to: size, cell: (cellWidth, cellHeight))
                dirty = true
            }
        }
        let (refreshed, reassertAll) = lock.withLock { () -> ([String: Attachment], Bool) in
            defer { if windowFocused == true { reassertSize = false } }
            return (attachments, reassertSize && windowFocused == true)
        }
        if reassertAll {
            for terminal in inFlight.intersection(wanted) { reassertLater.updateValue(current[terminal]?.id, forKey: terminal) }
        }
        for (terminal, rect) in placed where attaching[terminal] == nil {
            let later = reassertLater.removeValue(forKey: terminal)
            let reassert = later != nil && focused || reassertAll
            if let attachment = refreshed[terminal], !attachment.remotelyClosed {
                // A stream that was on its way then has a picture that is new enough: its size will do. One that did not take
                // the pane's place leaves the old stream.
                if !attachment.observing, reassert, reassertAll || later == .some(attachment.id) {
                    try replace(terminal, attachment, observe: false)
                    continue
                }
                if attachment.rect == rect {
                    if reassert && !attachment.observing {
                        attachment.send(CoreFrame.resize(cols: rect.width, rows: rect.height, channel: attachment.channel), on: connection)
                        TerminalPipelineMetrics.shared?.resizeSent(cols: rect.width, rows: rect.height)
                    }
                    continue
                }
                if attachment.observing || (attachment.rect.width == rect.width && attachment.rect.height == rect.height) {
                    // An observer keeps Core's size, and a pane that only moved keeps its own:
                    // only its place in the tab changes.
                    lock.withLock { attachments[terminal]?.rect = rect; dirty = true }
                    if reassert && !attachment.observing {
                        attachment.send(CoreFrame.resize(cols: rect.width, rows: rect.height, channel: attachment.channel), on: connection)
                        TerminalPipelineMetrics.shared?.resizeSent(cols: rect.width, rows: rect.height)
                    }
                    continue
                }
                // A same-size peer might never have emitted a size event. When it is a
                // focused wooloo window already showing this terminal, a resize here would
                // take its size. Keep the current grid if Core refuses the observer attach.
                if lock.withLock({ windowFocused == false && !isWaiting(terminal) &&
                    Self.focusedViewers.hasPeer(of: ObjectIdentifier(self), on: backend.target, showing: terminal) }) {
                    try replace(terminal, attachment, observe: true)
                    continue
                }
                lock.withLock {
                    // Output that came before the resize was laid out at the old size: it goes in first.
                    if let inbox = attachments[terminal]?.inbox, !inbox.isEmpty {
                        attachments[terminal]?.ingest(inbox, now: ProcessInfo.processInfo.systemUptime)
                        attachments[terminal]?.inbox = Data()
                    }
                    try? attachments[terminal]?.emulator.resize(cols: rect.width, rows: rect.height,
                                                                cellWidth: size.0, cellHeight: size.1)
                    attachments[terminal]?.rect = rect
                    attachments[terminal]?.debt?.resized(now: ProcessInfo.processInfo.systemUptime)
                    attachments[terminal]?.recordSent(rect)
                    attachments[terminal]?.grid = Self.blankGrid(cols: rect.width, rows: rect.height)
                    dirty = true
                }
                attachment.send(CoreFrame.resize(cols: rect.width, rows: rect.height, channel: attachment.channel), on: connection)
                TerminalPipelineMetrics.shared?.resizeSent(cols: rect.width, rows: rect.height)
                continue
            }
            guard refused[terminal] == nil else { continue }
            try beginAttach(terminal, rect: rect, cell: size, colors: colors, observe: !focused, because: .shown, on: connection)
        }
    }

    // MARK: More history on a second stream: for a new find (#483), and for a pane whose screen came first (#561)

    /// The bar opened on `paneID` (a new ⌘F, or ⌘F with the bar open): tries once, per attachment, to attach the pane with
    /// `CoreFindWidening.history` lines, beside the one shown. Nothing happens when this attachment was tried, the pane is
    /// watched only, or a candidate is already there. The layout pass starts it. A pane that is owed its history gets all of it.
    func widenHistory(in paneID: String) {
        let asked = lock.withLock { () -> Bool in
            if askForHistory(of: paneID, deep: true) { return true }
            guard connection != nil, !cancelled, windowFocused == true, widening[paneID] == nil,
                  let live = attachments[paneID], !live.observing, !live.findTried, !live.remotelyClosed,
                  live.initialModesReady else { return false }
            attachments[paneID]?.findTried = true
            wideningRequests.append(paneID)
            return true
        }
        if asked { wake.signal() }
    }

    func loadHistory(in paneID: String) {
        if lock.withLock({ askForHistory(of: paneID, deep: false) }) { wake.signal() }
    }

    /// Called with `lock` held: someone waits for the history that `terminal` is owed. False when it is owed none.
    @discardableResult
    private func askForHistory(of terminal: String, deep: Bool) -> Bool {
        guard attachments[terminal]?.debt != nil else { return false }
        attachments[terminal]?.debt?.ask(deep: deep)
        dirty = true
        return true
    }

    /// The bar closed: a candidate still being painted is dropped and its try is spent, because a switch some seconds later
    /// would take someone who is reading or selecting to the bottom of the pane. A history that a pane is owed goes on, the
    /// usual one: it is not the find's.
    func cancelWidening() {
        let changed = lock.withLock { () -> Bool in
            wideningRequests = []
            for (terminal, attachment) in attachments where attachment.debt?.isAsked == true {
                attachments[terminal]?.debt?.withdrawDeep()
                dirty = true
            }
            wideningAttaches = wideningAttaches.filter { $0.value.lines < CoreFindWidening.history }
            let panes = widening.filter { $0.value.history >= CoreFindWidening.history }.keys
            panes.forEach(dropCandidate)
            return dirty || !panes.isEmpty
        }
        if changed { wake.signal() }
    }

    /// Called with `lock` held: output of the stream that is shown for `terminal` reaches its inbox, with what the drain
    /// paces by: the first byte's time, the end of the initial wait and the echo of a key (which composes at once). The
    /// route of every shown stream goes through here, a switched candidate's included.
    private func appendToShown(_ data: Data, terminal: String) {
        if attachments[terminal]?.firstDataAt == nil, TerminalPipelineMetrics.shared != nil {
            attachments[terminal]?.firstDataAt = TerminalPipelineMetrics.now()
        }
        if !data.isEmpty {
            if attachments[terminal]?.receivedInitialBytes == false {
                attachments[terminal]?.receivedInitialBytes = true
                attachments[terminal]?.initialComposeDeadline = ProcessInfo.processInfo.systemUptime + 0.005
            }
            if pendingPriorityPane == terminal {
                if ProcessInfo.processInfo.systemUptime <= priorityExpiresAt { priorityProgress = true }
                pendingPriorityPane = nil
            }
        }
        attachments[terminal]?.inbox.append(data)
        recentBytes.add(data.count, now: ProcessInfo.processInfo.systemUptime)
    }

    /// The pane a key was typed in whose echo has not arrived yet, for tests.
    var inputEchoPending: String? { lock.withLock { pendingPriorityPane } }

    /// Wakes the layout loop, so tests that held the drain see what they released.
    func nudge() { wake.signal() }

    /// The panes with a deeper attach pending, for tests.
    var wideningPanes: Set<String> { lock.withLock { Set(widening.keys) } }

    /// Called with `lock` held: ends the candidate of `terminal`, whose stream is closed outside the lock.
    private func dropCandidate(_ terminal: String) {
        guard let candidate = widening.removeValue(forKey: terminal) else { return }
        // On a slow line someone who changes tabs may see no history whole.
        lineSpeed.ended(candidate.id, droppedAt: ProcessInfo.processInfo.systemUptime)
        wideningDiscards.append((candidate.channel, candidate.channelGeneration, false))
        stopFollowing(terminal, id: candidate.replacesID)
    }

    /// Called with `lock` held: whether nothing deeper is left to try for `terminal`, whose second stream had `lines`. A find that
    /// came while the usual history did wants all of it, and asks again now.
    private func isDeepest(_ terminal: String, having lines: Int, owed debt: CoreHistoryDebt?) -> Bool {
        if lines >= CoreFindWidening.history { return true }
        guard debt?.isDeep == true else { return false }
        wideningRequests.append(terminal)
        return true
    }

    /// Called with `lock` held: the second stream did not bring `terminal` what it was opened for. A pane that is owed its
    /// history gets another try, when `CoreHistoryDebt` says.
    private func candidateFailed(_ terminal: String, _ drop: CoreFindWidening.Drop?) {
        attachments[terminal]?.debt?.failed(drop, now: ProcessInfo.processInfo.systemUptime)
        if attachments[terminal]?.debt != nil { dirty = true }
    }

    /// Called with `lock` held: the output of the attachment shown is no longer kept to compare it.
    private func stopFollowing(_ terminal: String, id: UInt64?) {
        if attachments[terminal]?.id == id, wideningAttaches[terminal] == nil { attachments[terminal]?.output = nil }
    }

    /// Called with `lock` held: a candidate lives only while the attachment it would replace is still the one shown, at the
    /// same size and place, in the visible tab of a focused window and a live connection. A resize or move of the pane, a
    /// focus change that attached it again, another tab, the pane leaving the tree and a dropped connection each end it.
    private func reconcileCandidates() {
        for (terminal, candidate) in widening {
            guard connection != nil, !cancelled, windowFocused == true,
                  let live = attachments[terminal], live.id == candidate.replacesID, !live.observing, !live.remotelyClosed,
                  live.rect == candidate.rect, placedRect(terminal) == candidate.rect else {
                dropCandidate(terminal)
                continue
            }
        }
    }

    /// Closes, outside the lock, the streams of candidates dropped and of attachments a switch replaced, and pays the ones that
    /// took a place.
    private func flushWideningDiscards(on connection: CoreConnection) {
        let (discards, shown) = lock.withLock {
            defer { wideningDiscards = []; shownCandidates = [] }
            return (wideningDiscards, shownCandidates)
        }
        for stream in shown { connection.payHeldBack(channel: stream.channel, generation: stream.generation) }
        for discard in discards {
            if discard.retiresInput { connection.retireInput(generation: discard.generation) }
            connection.discard(channel: discard.channel, ifActiveGeneration: discard.generation)
        }
    }

    /// Called with `lock` held, in the drain: feeds each candidate its own output (the same stream pass, but it composes
    /// nothing), judges it, and switches the ones that hold more. Returns the panes that switched, which the caller draws.
    ///
    /// The switch waits until both streams have brought the same output (`CoreOutputTail`) and the text that has a place, in view,
    /// selected or found, is at its place in the candidate too: then nobody sees it (#561).
    private func serviceCandidates(now: TimeInterval) -> [String] {
        reconcileCandidates()
        var switched: [String] = []
        for terminal in Array(widening.keys) {
            guard var candidate = widening[terminal], let live = attachments[terminal] else { continue }
            let data = candidate.inbox
            candidate.inbox = Data()
            let wasComplete = candidate.initialModesReady
            if !data.isEmpty { candidate.ingest(data, now: now) }
            if !wasComplete, candidate.initialModesReady { lineSpeed.ended(candidate.id) }
            widening[terminal] = candidate
            let verdict = CoreFindWidening.verdict(
                paintCut: candidate.paint.wasCut,
                alternateScreen: candidate.emulator.isAlternateScreen || live.emulator.isAlternateScreen,
                paintComplete: candidate.initialModesReady,
                candidateRows: { candidate.emulator.scrollPosition.total }, candidateColumns: candidate.emulator.cols,
                displayedRows: { live.emulator.scrollPosition.total }, displayedColumns: live.emulator.cols,
                // What is owed may be a few lines.
                margin: live.debt == nil ? live.emulator.scrollPosition.length : 0, now: now, started: candidate.candidateStartedAt,
                quietUntil: candidate.candidateQuietUntil, limits: candidate.candidateLimits)
            switch verdict {
            case .wait: widening[terminal]?.candidateReadySince = nil
            case .drop(let drop):
                dropCandidate(terminal)
                if drop == .notMore {
                    // The pane has as much already.
                    if live.debt != nil {
                        attachments[terminal]?.debt = nil
                        attachments[terminal]?.findTried = isDeepest(terminal, having: candidate.history, owed: live.debt)
                        dirty = true
                    }
                } else {
                    candidateFailed(terminal, drop)
                }
            case .switchToCandidate:
                let since = candidate.candidateReadySince ?? now
                candidate.candidateReadySince = since
                widening[terminal] = candidate
                // The images go in between sequences: with one half received, the switch waits for the rest while bytes may come.
                guard candidate.emulator.isAtGround || now >= candidate.candidateQuietUntil else { continue }
                let shown = live.scrollback(), view = shown.topRow..<shown.topRow + shown.viewportRows
                let selection = selection.flatMap { $0.paneID == terminal && $0.generation == shown.generation ? $0 : nil }
                // Select All takes in the older lines, wherever its text went: only its end is looked for.
                let selected = selection.flatMap { $0.isAll ? nil : $0.rows }
                let end = selection.flatMap { $0.isAll ? $0.rows.upperBound..<$0.rows.upperBound + 1 : nil }
                let match = live.emulator.selectedMatchRow
                // A new search selects the newest match, and shows it: a view that shows it already is not lost. Who went on to an
                // older one looks at that, also on the last screen, where nothing is scrolled.
                let isNewestMatch = live.emulator.searchStatus()?.selected == 1
                let isOnOlderMatch = match != nil && !isNewestMatch
                let isOnNewestMatch = isNewestMatch && match.map(view.contains) == true
                // Who scrolled to the top for this history wants it more than the place.
                let isScrolled = !live.emulator.isAtBottom && !isOnNewestMatch && live.debt?.isScrolledFor != true
                var move: HerdrHistoryMove?, place: FoundPlace?
                let step = CoreFindWidening.step(
                    same: live.isLevel(with: candidate, now: now),
                    keeps: {
                        guard now >= candidate.candidateNextLook else { return false }
                        let found = live.move(to: candidate, finding: [view] + [selected.map { Range($0) }, end, match.map { $0..<$0 + 1 }].compactMap { $0 })
                        move = found
                        let keeps = (live.emulator.isAtBottom || found.rows.contains(integersIn: view))
                            && selected.map(found.covers) != false && match.map(found.rows.contains) != false
                        if !keeps { widening[terminal]?.candidateNextLook = now + 0.25 }
                        return keeps
                    },
                    holds: selected != nil || isOnOlderMatch || isScrolled,
                    follows: {
                        guard selected == nil, isOnOlderMatch, now >= candidate.candidateNextLook else { return false }
                        place = Self.place(ofMatchIn: live.emulator, in: candidate.emulator)
                        if place == nil { widening[terminal]?.candidateNextLook = now + 0.25 }
                        return place != nil
                    },
                    now: now, since: since)
                switch step {
                case .wait: break
                case .drop(let drop):
                    dropCandidate(terminal)
                    candidateFailed(terminal, drop)
                    // The pane still has only the usual history: a new find may ask again.
                    attachments[terminal]?.findTried = false
                case .change(let keeping):
                    switchToCandidate(terminal, move: keeping ? move : nil, place: place, now: now)
                    switched.append(terminal)
                }
            }
        }
        if !switched.isEmpty || !wideningDiscards.isEmpty { wake.signal() }
        return switched
    }

    /// Where the selected match is in rows that end elsewhere, and the first row of the view that shows the same there.
    private typealias FoundPlace = (match: (row: Int, offset: Int), top: Int)

    private static func place(ofMatchIn shown: VTTerminal, in other: VTTerminal) -> FoundPlace? {
        guard let old = shown.selectedMatchRow, let (row, match) = other.placeOfSelectedMatch(in: shown) else { return nil }
        let state = shown.scrollbackState, view = state.topRow..<state.topRow + state.viewportRows
        // They may have scrolled on from it.
        guard view.contains(old) else { return other.place(ofRow: state.topRow, in: shown).map { (match, $0.row) } }
        return (match, row - (old - state.topRow))
    }

    /// Called with `lock` held. The ONLY point where a candidate moves per-pane state: it takes the place of the displayed
    /// attachment in one step (that one retired with its images handed on, its search handed over by D2, its held input going
    /// on through the new channel at the next pass), and is born with its try spent. With `move`, the view, the window's
    /// selection and the selected match stay on their text; with `found`, the match and the view do.
    private func switchToCandidate(_ terminal: String, move: HerdrHistoryMove?, place found: FoundPlace? = nil, now: TimeInterval) {
        guard var candidate = widening.removeValue(forKey: terminal), let live = attachments[terminal] else { return }
        // Without rows it still says whose place this one takes, for what Select All selected.
        let place = move ?? live.move(to: candidate, finding: [])
        candidate.move = place
        candidate.moveGeneration = candidate.scrollback().generation
        let top = live.scrollback().topRow
        if let found {
            // A view at the end follows the output, and stays there: from the middle of a line on, the text can take more rows
            // than here, so the match can then be just above it.
            if !live.emulator.isAtBottom { candidate.emulator.scroll(toRow: found.top) }
        } else if !live.emulator.isAtBottom, place.rows.contains(top) {
            candidate.emulator.scroll(toRow: place.row(top))
        } else if !live.emulator.isAtBottom, live.debt?.isScrolledFor == true {
            // As far from the end as it was.
            candidate.emulator.scroll(toRow: top + place.shift)
        }
        if let found {
            candidate.emulator.continueSearch(of: live.emulator, at: found.match)
        } else if let move {
            candidate.emulator.continueSearch(of: live.emulator) { move.rows.contains($0) ? move.row($0) : nil }
        }
        let carried = retire(live, handingOff: true)
        // The search did not stop: there is nothing to start again.
        if candidate.emulator.isSearching, findRestartPane == terminal { findRestartPane = nil }
        wideningDiscards.append((live.channel, live.channelGeneration, true))
        shownCandidates.append((candidate.channel, candidate.channelGeneration))
        candidate.pendingImages = carried
        candidate.paintDeadline = now
        candidate.awaitingInitialPaint = false
        candidate.receivedInitialBytes = true
        candidate.swallowsClick = live.swallowsClick
        candidate.draining = live.draining
        candidate.sizesSent = live.sizesSent
        candidate.findTried = isDeepest(terminal, having: candidate.history, owed: live.debt)
        candidate.output = nil
        candidate.barrierSeq = max(live.barrierSeq, candidate.barrierSeq)
        for index in barriers.indices where barriers[index].attachment == live.id { barriers[index].attachment = candidate.id }
        candidate.grid = Self.blankGrid(cols: candidate.emulator.cols, rows: candidate.emulator.rows)
        // The candidate answered nothing while it was beside the shown pane. Taking its place, it answers Core's queries and
        // copies for the program, as `attach` sets up for every active attachment.
        if let connection, let generation = candidate.channelGeneration {
            let (channel, automatic) = (candidate.channel, candidate.automatic)
            candidate.emulator.onReply = { [weak connection] reply in
                try? connection?.send(CoreFrame(channel: channel, kind: automatic ? .automaticInput : .data, payload: reply),
                                      ifActiveGeneration: generation)
            }
        }
        candidate.emulator.onClipboard = { [weak self] text in self?.copyToClipboard(text) }
        attachments[terminal] = candidate
        updateFocusedViewers()
        dirty = true
    }

    /// Starts the candidates asked for, and those whose turn it is, outside the lock. A refusal, an error or a change under it
    /// just ends the try: the displayed attachment stays and the tree is not reloaded. Only a pane that is owed its history is
    /// tried again.
    private func startCandidates(on connection: CoreConnection) {
        let asked = lock.withLock { () -> [(id: String, lines: Int)] in
            // A pane that is being attached again asks once the new stream has its picture: the one there is now goes.
            let requests = wideningRequests
            wideningRequests = requests.filter { attaching[$0] != nil || attachments[$0]?.initialModesReady == false }
            let ready = requests.filter { !wideningRequests.contains($0) && !askForHistory(of: $0, deep: true) }
            for pane in ready { attachments[pane]?.findTried = true }
            return ready.map { ($0, CoreFindWidening.history) } + dueHistories()
        }
        for (terminal, lines) in asked { startCandidate(terminal, lines: lines, on: connection) }
    }

    /// Called with `lock` held.
    private func dueHistories() -> [(id: String, lines: Int)] {
        guard attachments.values.contains(where: { $0.debt != nil }), windowFocused == true, isTerminalPanelVisible,
              let tab, tab.id == wantedTab else { return [] }
        let shown = CoreLayout.visible(tab.root, zoomed: shownZoom).terminals
        let panes = (shown.filter { $0 == focusedPane } + shown.filter { $0 != focusedPane }).map { terminal in
            let attachment = attachments[terminal]
            let position = attachment.flatMap { $0.debt == nil ? nil : $0.emulator.scrollPosition }
            return CoreHistoryTurn.Pane(id: terminal, hasPicture: attaching[terminal] == nil && attachment.map { $0.initialModesReady || $0.remotelyClosed } ?? false,
                                        isOnAlternateScreen: attachment?.emulator.isAlternateScreen ?? false,
                                        isLoading: widening[terminal] != nil || wideningAttaches[terminal] != nil,
                                        isReceived: widening[terminal]?.initialModesReady == true,
                                        held: position.map { $0.total - $0.length } ?? 0,
                                        // It can wait on after the picture, for a round trip to core (`askForBarrier`).
                                        hasInputToSend: attachment?.initialModesReady == true && attachment?.remotelyClosed == false && isWaiting(terminal),
                                        debt: attachment?.remotelyClosed == true ? nil : attachment?.debt)
        }
        let now = ProcessInfo.processInfo.systemUptime
        return CoreHistoryTurn.next(panes, lastKey: lastKeyAt, received: recentBytes.total(now: now), lineIsSlow: lineSpeed.isSlow, now: now)
    }

    /// Asks for the attach on a thread of its own: on a slow line the answer takes a while, and the pane shown goes on being
    /// drawn and typed into meanwhile.
    private func startCandidate(_ terminal: String, lines: Int, on connection: CoreConnection) {
        let asked = lock.withLock { () -> (attach: UInt64, liveID: UInt64, rect: HerdrRect)? in
            guard widening[terminal] == nil, let live = replaceable(terminal), live.initialModesReady else { return nil }
            nextAttachmentID &+= 1
            wideningAttaches[terminal] = (nextAttachmentID, lines)
            // From here on: what came before is in the picture the second stream starts with.
            attachments[terminal]?.output = CoreOutputTail()
            attachments[terminal]?.repliesBefore = live.emulator.replyCount
            return (nextAttachmentID, live.id, live.rect)
        }
        guard let asked else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            _ = await BlockingWork.run(priority: .userInitiated, limited: false) { [weak self] in
                self?.attachCandidate(terminal, lines: lines, attach: asked.attach, replacing: asked.liveID, rect: asked.rect, on: connection)
            }
        }
    }

    /// Called with `lock` held: the attachment shown for `terminal`, if a candidate may take its place.
    private func replaceable(_ terminal: String) -> Attachment? {
        guard !cancelled, windowFocused == true, isTerminalPanelVisible, tab?.id == wantedTab,
              let live = attachments[terminal], !live.observing, !live.remotelyClosed, placedRect(terminal) == live.rect else { return nil }
        return live
    }

    /// Runs on a thread of its own: anything may have changed when the answer comes, and then its stream is closed.
    private func attachCandidate(_ terminal: String, lines: Int, attach: UInt64, replacing liveID: UInt64, rect: HerdrRect,
                                 on connection: CoreConnection) {
        let attachStart = TerminalPipelineMetrics.now()
        func report(_ outcome: String, channel: UInt32? = nil) {
            TerminalPipelineMetrics.shared?.span("core-attach", start: attachStart,
                detail: "result=\(outcome),observe=false,history=\(lines),candidate=true,channel=\(channel.map(String.init) ?? "none"),cols=\(rect.width),rows=\(rect.height),rect=\(rect.x):\(rect.y):\(rect.width):\(rect.height)")
        }
        func ended() {
            lock.withLock {
                // Unless it was given up before: then nothing failed.
                if wideningAttaches[terminal]?.attach == attach {
                    wideningAttaches[terminal] = nil
                    if attachments[terminal]?.id == liveID, attachments[terminal]?.rect == rect { candidateFailed(terminal, nil) }
                }
                stopFollowing(terminal, id: liveID)
            }
        }
        let (cell, colors) = lock.withLock { ((cellWidth, cellHeight), theme) }
        // `resumed`: this attach must not take the terminal's size back from another viewer, as attaching does otherwise.
        var params: [String: Any] = ["terminal": terminal, "cols": rect.width, "rows": rect.height,
                                     "history": lines, "observe": false, "resumed": true]
        if let colors {
            params["display"] = ["fg": colors.foreground.hex, "bg": colors.background.hex,
                                 "cursor": colors.cursor.hex, "cell": [cell.0, cell.1]]
        }
        let result: CoreAttachResult, opened: UUID?, asked = ProcessInfo.processInfo.systemUptime
        do {
            // Not `attach`: its failure means "the terminal is gone" and reloads the tree. A candidate's failure is its own.
            (result, opened) = try connection.open("terminal.attach", params, as: CoreAttachResult.self, presentation: true)
        } catch {
            report("error")
            return ended()
        }
        let channel = result.channel
        let generation = connection.presentationGeneration(channel: channel)
        guard let channelGeneration = opened,
              // At another size, which another viewer set, its rows are not the ones shown.
              result.terminal.cols == rect.width, result.terminal.rows == rect.height,
              let emulator = try? VTTerminal(cols: rect.width, rows: rect.height) else {
            report("discarded", channel: channel)
            connection.discard(channel: channel, ifActiveGeneration: opened)
            return ended()
        }
        try? emulator.resize(cols: rect.width, rows: rect.height, cellWidth: cell.0, cellHeight: cell.1)
        if let colors { Self.apply(colors, to: emulator) }
        // Before any of it is credited: what is typed must not wait behind a whole window of a stream that nobody sees.
        connection.holdBack(channel: channel, generation: channelGeneration)
        // No `onReply` and no clipboard hook: the displayed attachment answers Core's queries, never the candidate.
        let accepted = lock.withLock { () -> Bool in
            guard wideningAttaches[terminal]?.attach == attach else { return false }
            wideningAttaches[terminal] = nil
            guard self.connection === connection, widening[terminal] == nil,
                  let live = replaceable(terminal), live.id == liveID, live.rect == rect else { return false }
            let now = ProcessInfo.processInfo.systemUptime
            var candidate = Attachment(id: attach, terminal: terminal, channel: channel, channelGeneration: channelGeneration,
                                       emulator: emulator, rect: rect, observing: false, seam: CoreHistorySeam(rows: rect.height), history: lines,
                                       grid: [], measurementConnection: connection, measurementGeneration: generation)
            candidate.findTried = true
            candidate.automatic = connection.hello?.features.contains("automatic_input") == true && result.automaticInput == true
            candidate.replacesID = liveID
            candidate.candidateStartedAt = now
            candidate.candidateLimits = live.debt != nil || backend.target.isRemote ? .history : .find
            candidate.candidateQuietUntil = now + candidate.candidateLimits.quiet
            candidate.candidateSettling = min(max(2 * (now - asked), CoreFindWidening.settling.lowerBound), CoreFindWidening.settling.upperBound)
            candidate.output = CoreOutputTail()
            widening[terminal] = candidate
            lineSpeed.began(attach)
            return true
        }
        report(accepted ? "ok" : "discarded", channel: channel)
        guard accepted else {
            connection.discard(channel: channel, ifActiveGeneration: channelGeneration)
            return ended()
        }
        // The layout loop may drop the candidate before this line, and close its stream: then it is not routed.
        connection.route(channel: channel, ifActiveGeneration: channelGeneration, onData: { [weak self] data in
            guard let self else { return }
            self.lock.withLock {
                let now = ProcessInfo.processInfo.systemUptime
                if let candidate = self.widening[terminal], candidate.channel == channel, candidate.channelGeneration == channelGeneration {
                    self.widening[terminal]?.inbox.append(data)
                    if !candidate.initialModesReady { self.lineSpeed.received(data.count, now: now) }
                    self.widening[terminal]?.candidateQuietUntil = candidate.candidateLimits.quietUntil(
                        now: now, hadBytes: !data.isEmpty, current: candidate.candidateQuietUntil, started: candidate.candidateStartedAt)
                } else if self.attachments[terminal]?.channel == channel, self.attachments[terminal]?.channelGeneration == channelGeneration {
                    // After a switch this stream is the pane's.
                    self.appendToShown(data, terminal: terminal)
                }
            }
            self.wake.signal()
        }, onClose: { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                if self.widening[terminal]?.channelGeneration == channelGeneration {
                    self.dropCandidate(terminal)
                    self.candidateFailed(terminal, nil)
                } else if self.attachments[terminal]?.channelGeneration == channelGeneration {
                    self.attachments[terminal]?.remotelyClosed = true
                    self.invalidateTree()
                    self.updateFocusedViewers()
                }
            }
            self.wake.signal()
        })
    }

    /// Resizes an observer's emulator to the size Core reports. Output that came before the
    /// resize was laid out at the old size, so it goes in first. Called under `lock`.
    private static func resize(_ attachment: Attachment, in attachments: inout [String: Attachment],
                               to size: (cols: Int, rows: Int), cell: (Int, Int)) {
        let terminal = attachment.terminal
        guard size.cols > 0, size.rows > 0 else { return }
        let size = (cols: min(size.cols, maxTerminalSide), rows: min(size.rows, maxTerminalSide))
        // Same size: nothing to lay out again, and a blank grid would stay blank until the
        // program draws.
        if attachment.grid.count == size.rows && attachment.grid.first?.count == size.cols { return }
        if !attachment.inbox.isEmpty {
            attachments[terminal]?.ingest(attachment.inbox, now: ProcessInfo.processInfo.systemUptime)
            attachments[terminal]?.inbox = Data()
        }
        try? attachment.emulator.resize(cols: size.cols, rows: size.rows, cellWidth: cell.0, cellHeight: cell.1)
        attachments[terminal]?.grid = blankGrid(cols: size.cols, rows: size.rows)
    }



    /// Called with `lock`: an in-flight RPC may have outlived a tab, zoom or geometry.
    private func placedRect(_ terminal: String) -> HerdrRect? {
        guard isTerminalPanelVisible, let tab, tab.id == wantedTab else { return nil }
        let area = HerdrRect(x: 0, y: 0, width: cols, height: rows)
        return CoreLayout.panes(CoreLayout.visible(tab.root, zoomed: shownZoom), in: area)
            .first { $0.terminal == terminal }?.rect
    }

    /// Asks Core to attach to a terminal, and goes on: `finishAttaches` installs the stream once it is there. A window that is
    /// not active when it attaches, such as one restored behind others at launch, only watches (`observe`): it does not take the
    /// terminal's size from the window someone is typing in, and follows the size Core reports.
    private func beginAttach(_ terminal: String, rect: HerdrRect, cell: (Int, Int),
                             colors: (foreground: TerminalRGB, background: TerminalRGB, cursor: TerminalRGB, ansi: [TerminalRGB])?,
                             observe: Bool, because reason: PendingAttach.Reason, on connection: CoreConnection) throws {
        // At the end of an SSH line nobody waits for a history to type: it comes after the screen, on a second stream (#561).
        // A window that only watches gets none there: the panes of a tab ask together, and on a slow line every other call would
        // wait behind all their histories. It comes once the window is active, which attaches the pane again.
        let withoutHistory = reason == .latePicture || backend.target.isRemote
        let history = withoutHistory ? 0 : Self.attachHistory
        let start = TerminalPipelineMetrics.now()
        var params: [String: Any] = ["terminal": terminal, "cols": rect.width, "rows": rect.height,
                                     "history": history, "observe": observe]
        if observe {
            params["observe"] = true
            if offersResizes(connection) { params["resize_notifications"] = true }
        }
        // Only the active viewer sets the colours and cell size programs read.
        if let colors, !observe {
            params["display"] = ["fg": colors.foreground.hex, "bg": colors.background.hex,
                                 "cursor": colors.cursor.hex, "cell": [cell.0, cell.1]]
        }
        let (valid, isNew) = lock.withLock {
            (placedRect(terminal) == rect && (observe || windowFocused == true), attachments[terminal] == nil)
        }
        guard valid else { return }
        let call = try connection.begin("terminal.attach", params, timeout: attachTimeout, presentation: true) { [wake] in wake.signal() }
        attaching[terminal] = PendingAttach(call: call, terminal: terminal, rect: rect, cell: cell, colors: colors, observe: observe,
                                            history: history, reason: reason, start: start)
        // The size goes with it.
        if !observe { reassertLater[terminal] = nil }
        if isNew { panesDeadline = ProcessInfo.processInfo.systemUptime + panesWait }
    }

    /// How long panes that come together wait for each other to be drawn; tests replace it before `run`.
    var panesWait: TimeInterval = 0.025
    /// How long an attach may go unanswered; tests replace it before `run`.
    var attachTimeout: TimeInterval = 10

    private func offersResizes(_ connection: CoreConnection) -> Bool {
        connection.hello?.features.contains("resize_notifications") == true
    }

    /// Installs every stream that Core has opened by now, in the order they were asked for, whatever the other panes wait for.
    private func finishAttaches(on connection: CoreConnection) throws {
        for attach in attaching.values.sorted(by: { $0.call.id < $1.call.id }) {
            do {
                guard let (result, generation) = try connection.take(attach.call, as: CoreAttachResult.self) else { continue }
                attaching[attach.terminal] = nil
                try install(attach, result, channelGeneration: generation, on: connection)
            } catch CoreProtocolError.remote, CoreProtocolError.timedOut {
                // An answer that does not come is that pane's trouble alone: where the whole connection hangs, reading the tree
                // ends it. The stream that a late one opens is closed.
                attaching[attach.terminal] = nil
                attach.report("error")
                refused[attach.terminal] = ProcessInfo.processInfo.systemUptime + 0.25
                // The terminal is gone; the next read of the tree drops it.
                lock.withLock {
                    invalidateTree()
                    if attach.reason == .changedMode, attach.observe == (windowFocused == false) {
                        attachments[attach.terminal]?.retryModeChangeAfter = ProcessInfo.processInfo.systemUptime + 2
                    }
                }
            } catch {
                attach.report("error")
                lock.withLock { invalidateTree() }
                throw error
            }
        }
    }

    /// Makes the stream the pane's. Anything may have changed since it was asked for, and then it is closed.
    private func install(_ attach: PendingAttach, _ result: CoreAttachResult, channelGeneration: UUID?, on connection: CoreConnection) throws {
        let (terminal, rect, cell, colors, observe) = (attach.terminal, attach.rect, attach.cell, attach.colors, attach.observe)
        // An observer starts at the terminal's own size, which Core reports in the attach.
        let cols = observe ? min(max(result.terminal.cols, 1), Self.maxTerminalSide) : rect.width
        let rows = observe ? min(max(result.terminal.rows, 1), Self.maxTerminalSide) : rect.height
        let generation = connection.presentationGeneration(channel: result.channel)
        let emulator: VTTerminal
        do {
            emulator = try VTTerminal(cols: cols, rows: rows)
        } catch {
            // Core opened the stream already; nothing would ever read it.
            let dropped = connection.discard(channel: result.channel, ifActiveGeneration: channelGeneration)
            if !dropped.isEmpty { connection.recordPresentationDrain(dropped.count, channel: result.channel, generation: generation) }
            throw error
        }
        try? emulator.resize(cols: cols, rows: rows, cellWidth: cell.0, cellHeight: cell.1)
        if let colors { Self.apply(colors, to: emulator) }
        // Both the core's `hello` and this attach must confirm it: old cores drop unknown kinds.
        let automatic = connection.hello?.features.contains("automatic_input") == true && result.automaticInput == true
        let channel = result.channel
        // Answers to queries Core forwards (kitty graphics, XTGETTCAP) go back as automatic
        // input, which does not count as typing or take the terminal's size.
        // An observer sends nothing: the active viewer answers.
        if !observe {
            emulator.onReply = { [weak connection] reply in
                guard let channelGeneration else { return }
                try? connection?.send(CoreFrame(channel: channel, kind: automatic ? .automaticInput : .data, payload: reply), ifActiveGeneration: channelGeneration)
            }
            // A program copies through the terminal (OSC 52), as Codex does with Copy on select.
            // Only the active viewer copies: an observer is a window in the background.
            emulator.onClipboard = { [weak self] text in self?.copyToClipboard(text) }
        }
        // Without RESIZE frames confirmed by both sides, an observer follows `size` events.
        let followsSizeEvents = observe && !(offersResizes(connection) && result.resizeNotifications == true)
        let (installed, replaced) = lock.withLock { () -> (Bool, Attachment?) in
            let previous = attachments[terminal]
            guard placedRect(terminal) == rect, observe || windowFocused == true else { return (false, nil) }
            // Focus may return while an observer attach is in flight. Keep the active stream.
            if observe, windowFocused == true, previous?.observing == false { return (false, nil) }
            // The late picture came after all.
            if attach.reason == .latePicture, previous?.initialModesReady == true { return (false, nil) }
            // The first pane of the tab waits a moment for the others.
            if attachments.isEmpty { panesDeadline = ProcessInfo.processInfo.systemUptime + panesWait }
            let swallowsClick = previous?.swallowsClick ?? false
            nextAttachmentID &+= 1
            // The images of this terminal: those of the stream this one replaces, or those left
            // when the window last showed it.
            var carried = previous.flatMap { retire($0, handingOff: true) }
            let stored = imageStore { $0.take(core: coreID, terminal: terminal, now: imageClock()) }
            carried = carried.map { (stored ?? TerminalImageSet(images: [])).merging($0) } ?? stored
            var watched: CoreImageWatcher?
            if let watcher = watchers[terminal]?.watcher {
                if !watcher.isFinished && !watcher.isOverloaded {
                    watched = watcher
                } else if !watcher.isHandedOver {
                    // Over (its stream ended, or the rate guard) but not yet closed by the service pass.
                    let kept = watcher.finish(handedOver: true, discardBacklog: watcher.isOverloaded)
                    carried = carried.map { $0.merging(kept) } ?? kept
                }
            }
            attachments[terminal] = Attachment(id: nextAttachmentID, terminal: terminal, channel: channel,
                                               channelGeneration: channelGeneration, emulator: emulator, rect: rect, observing: observe,
                                               followsSizeEvents: followsSizeEvents, swallowsClick: swallowsClick, seam: CoreHistorySeam(rows: rows),
                                               history: attach.history, debt: attach.history == 0 && !observe ? CoreHistoryDebt() : nil, pendingImages: carried, pendingWatcher: watched,
                                               grid: Self.blankGrid(cols: cols, rows: rows), measurementConnection: connection, measurementGeneration: generation)
            if !observe {
                attachments[terminal]?.recordSent(rect)
                // Keys typed from now on wait behind the held ones.
                attachments[terminal]?.draining = isWaiting(terminal)
            }
            updateFocusedViewers()
            dirty = true
            return (true, previous)
        }
        attach.report(installed ? "ok" : "discarded", channel: channel, cols: installed ? cols : 0, rows: installed ? rows : 0)
        guard installed else {
            emulator.onClipboard = nil
            let dropped = connection.discard(channel: channel, ifActiveGeneration: channelGeneration)
            if !dropped.isEmpty {
                emulator.write(dropped)
                connection.recordPresentationDrain(dropped.count, channel: channel, generation: generation)
            }
            return
        }
        if !observe { askForBarrier(terminal, on: connection) }
        connection.route(channel: channel, ifActiveGeneration: channelGeneration, onData: { [weak self] data in
            guard let self else { return }
            // A stream this presentation closed may still deliver; only the current one counts.
            self.lock.withLock {
                if self.attachments[terminal]?.channel == channel && self.attachments[terminal]?.channelGeneration == channelGeneration {
                    self.appendToShown(data, terminal: terminal)
                } else {
                    if let idx = self.pendingDrainClosed.firstIndex(where: { $0.attachment.channel == channel && $0.attachment.channelGeneration == channelGeneration }) {
                        self.pendingDrainClosed[idx].attachment.inbox.append(data)
                    }
                    // What the closing stream still says is the watcher's to see, or its request's.
                    if let request = self.watchRequests.firstIndex(where: { $0.channel == channel && $0.generation == channelGeneration }) {
                        if self.watchRequests[request].tail.count < Self.maximumTail { self.watchRequests[request].tail.append(data) }
                    } else if let watch = self.watchers[terminal], watch.tailChannel == channel {
                        watch.watcher.feedTail(data)
                    }
                }
            }
            self.wake.signal()
        }, onClose: { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                if self.attachments[terminal]?.channel == channel {
                    self.attachments[terminal]?.remotelyClosed = true
                    self.invalidateTree()
                    self.updateFocusedViewers()
                }
            }
            self.wake.signal()
        }, onResize: { [weak self] cols, rows in
            guard let self else { return }
            self.lock.withLock {
                guard let attachment = self.attachments[terminal], attachment.channel == channel, attachment.observing else { return }
                Self.resize(attachment, in: &self.attachments, to: (cols, rows), cell: (self.cellWidth, self.cellHeight))
                self.dirty = true
            }
            self.wake.signal()
        })
        sendFocusAndFacts()
        if let replaced, !replaced.remotelyClosed {
            connection.discard(channel: replaced.channel, ifActiveGeneration: replaced.channelGeneration)
        }
    }

    /// Text that waits for `terminal` goes once the events that Core sent before the stream opened are read: one of them may
    /// say that its program ended.
    private func askForBarrier(_ terminal: String, on connection: CoreConnection) {
        let asked = lock.withLock { () -> UInt64? in
            guard isWaiting(terminal), let id = attachments[terminal]?.id else { return nil }
            attachments[terminal]?.barrierSeq = .max
            return id
        }
        guard let asked else { return }
        do {
            let call = try connection.begin("events.subscribe", [:]) { [wake] in wake.signal() }
            barriers.append((terminal, asked, call))
        } catch { barrierFailed(terminal, asked) }
    }

    private func finishBarriers(on connection: CoreConnection) {
        for barrier in barriers {
            do {
                guard let (said, opened) = try connection.take(barrier.call, as: CoreSubscribeResult.self) else { continue }
                if let channel = said.channel { connection.discard(channel: channel, ifActiveGeneration: opened) }
                lock.withLock {
                    if attachments[barrier.terminal]?.id == barrier.attachment { attachments[barrier.terminal]?.barrierSeq = said.seq }
                }
            } catch { barrierFailed(barrier.terminal, barrier.attachment) }
            barriers.removeAll { $0.call.id == barrier.call.id }
        }
    }

    private func barrierFailed(_ terminal: String, _ attachment: UInt64) {
        let isShown = lock.withLock { () -> Bool in
            // Not when it ended because the window left: what waits is for the next presentation.
            guard !cancelled, attachments[terminal]?.id == attachment else { return false }
            attachments[terminal]?.barrierSeq = 0
            return true
        }
        if isShown { held.lose(.events, by: self, in: terminal, withSent: false) }
    }

    /// Encode only after the fresh paint restored modes. Keep admission and retirement
    /// serialized with each FIFO item so navigation cannot consume an unsent batch.
    private func sendHeldInput(_ terminal: String, channel: UInt32, on connection: CoreConnection) {
        var begun = false
        defer { if begun { lock.withLock { heldByPane[terminal]?.endSending() } } }
        while true {
            let next = lock.withLock { () -> (Data?, UUID, UInt64)? in
                guard let attachment = attachments[terminal], attachment.channel == channel,
                      !attachment.observing, attachment.initialModesReady,
                      !attachment.remotelyClosed, isTerminalPanelVisible, windowFocused == true,
                      tab?.id == wantedTab, attachment.barrierSeq <= lastEventSeq,
                      let generation = attachment.channelGeneration else { return nil }
                if !begun, isWaiting(terminal) {
                    let said = heldMessage
                    begun = heldByPane[terminal]?.beginSending(at: Self.heldClock()) == true
                    // The next pass tells the window that text was lost.
                    if heldMessage != said { wake.signal() }
                }
                guard let (id, event) = heldByPane[terminal]?.first else {
                    attachments[terminal]?.draining = false
                    return nil
                }
                let emulator = attachment.emulator
                let bytes: Data?
                switch event {
                case .bytes(let value): bytes = value
                case .mouse(let mouse):
                    let input = Self.mouseInput(mouse, to: emulator)
                    if input.scrolled { dirty = true }
                    bytes = input.bytes
                case .event(let event):
                    switch event {
                    case .paste(let text): bytes = emulator.encodePaste(text)
                    case .text(let text): bytes = Data(text.utf8)
                    case .key(let key): bytes = emulator.encodeKey(key)
                    case .mouse(let mouse): bytes = Self.mouseInput(mouse, to: emulator).bytes
                    }
                }
                if let bytes, !bytes.isEmpty {
                    expectInputReply(from: terminal)
                    // Typed before, but its echo comes now.
                    lastKeyAt = ProcessInfo.processInfo.systemUptime
                }
                return (bytes, generation, id)
            }
            guard let (bytes, generation, id) = next else { return }
            if let bytes, !bytes.isEmpty {
                do {
                    try connection.send(CoreFrame(channel: channel, kind: .data, payload: bytes), ifActiveGeneration: generation)
                } catch { return }
            }
            let remaining = lock.withLock { () -> Bool in
                // It went, whatever became of the attachment since.
                heldByPane[terminal]?.sent(id)
                guard attachments[terminal]?.channel == channel, attachments[terminal]?.channelGeneration == generation else { return false }
                guard isWaiting(terminal) else {
                    attachments[terminal]?.draining = false
                    return false
                }
                return true
            }
            if !remaining { return }
        }
    }

    static let waitingForScreen = "Waiting for the terminal's screen. What you type is kept."

    /// What the window says of text that was lost (`HeldTerminalInput`).
    static func text(of message: HeldTerminalInputMessage) -> String {
        func lost(_ partSent: Bool, _ reason: HeldTerminalInputLoss) -> String {
            let look = " Look at the line before you press Return."
            switch reason {
            case .tooLate:
                return partSent ? "Only part of what you typed was sent; the rest waited too long." + look
                    : "What you typed was discarded because it waited too long."
            case .connection:
                return partSent ? "The connection ended while you typed. Only part of the text may have been sent." + look
                    : "What you typed was not sent: there was no connection."
            case .program:
                return partSent ? "The terminal's program ended or restarted while you typed. The rest was discarded." + look
                    : "What you typed was discarded: the terminal's program ended or restarted."
            case .events:
                return partSent ? "Only part of what you typed was sent; the rest was discarded because updates from the terminal were lost." + look
                    : "What you typed was discarded because updates from the terminal were lost."
            }
        }
        switch message {
        case .noConnection(let partSent):
            return "Not connected: what you type is not sent."
                + (partSent ? " Part of what you typed before may have been sent. Look at the line before you press Return." : "")
        case .noScreen(let partSent, let reason):
            return (partSent || reason != .tooLate ? lost(partSent, reason) : "The terminal's screen did not come. What you typed was discarded.")
                + " Typing works again when the screen comes."
        case .pause(let partSent, let reason): return lost(partSent, reason) + " Pause for a second to type again."
        case .discarded(let partSent, let reason): return lost(partSent, reason) + " Typing works again."
        }
    }

    /// Called with `lock` held: the attachment takes typing as soon as its first picture is complete, and the window is showing it.
    private func awaitsPaint(_ attachment: Attachment) -> Bool {
        !attachment.observing && !attachment.initialModesReady && !attachment.remotelyClosed &&
            isTerminalPanelVisible && windowFocused == true && tab?.id == wantedTab
    }

    /// Called with `lock` held: its picture is asked for again when `paintDeadline` passes.
    private func asksForPaint(_ attachment: Attachment) -> Bool {
        awaitsPaint(attachment) && !attachment.paintIsLate && attaching[attachment.terminal] == nil && refused[attachment.terminal] == nil
    }

    /// Called with `lock` held: said only while text waits for a late screen, or a shown pane refuses typing or did until just now, so it
    /// ends by itself.
    private var heldMessage: String? {
        let panes = heldByPane, connected = held.isConnected
        if panes.isEmpty { return nil }
        var waits = false
        for (pane, held) in panes {
            if let message = held.message(ready: takesTyping(pane), connected: connected) {
                if placedRect(pane) != nil { return Self.text(of: message) }
            } else if let attachment = attachments[pane], attachment.paintIsLate, awaitsPaint(attachment), held.waitsWithTyping {
                waits = true
            }
        }
        return waits ? Self.waitingForScreen : nil
    }

    /// A first picture that is late is asked for once more, without history. If that one is late too, it is waited for.
    private func recoverInitialPaint(on connection: CoreConnection) throws {
        let now = ProcessInfo.processInfo.systemUptime
        let (expired, says) = lock.withLock { () -> ([Attachment], Bool) in
            let heldNow = heldByPane.isEmpty ? 0 : Self.heldClock()
            for pane in Array(heldByPane.keys) {
                let attachment = attachments[pane], waited = isWaiting(pane), ready = takesTyping(pane)
                let waitsForScreen = attachment.map(awaitsPaint) ?? false
                heldByPane[pane]?.tick(at: heldNow, ready: ready, waitsForScreen: waitsForScreen, isLate: attachment?.paintIsLate == true)
                if waited, !isWaiting(pane) { attachments[pane]?.draining = false }
            }
            let expired = attachments.values.filter { asksForPaint($0) && now >= $0.paintDeadline }
            for attachment in expired where attachment.history == 0 { attachments[attachment.terminal]?.paintIsLate = true }
            // Compared with what the window was last told: what waits may also have been sent, or dropped by an event of the core.
            let message = heldMessage
            let says = message != shownHeldMessage
            if says { shownHeldMessage = message; dirty = true }
            return (expired, says)
        }
        // The window reads the message with the next surface.
        if says { wake.signal() }
        for attachment in expired where attachment.history > 0 {
            let state = lock.withLock { () -> (rect: HerdrRect, cell: (Int, Int), colors: (foreground: TerminalRGB, background: TerminalRGB, cursor: TerminalRGB, ansi: [TerminalRGB])?)? in
                guard let current = attachments[attachment.terminal], current.channel == attachment.channel, awaitsPaint(current)
                else { return nil }
                return (current.rect, (cellWidth, cellHeight), theme)
            }
            guard let state else { continue }
            try beginAttach(attachment.terminal, rect: state.rect, cell: state.cell,
                            colors: state.colors, observe: false, because: .latePicture, on: connection)
        }
    }

    /// Feeds what arrived to each emulator and composes the next surface, when anything changed.
    private func drain() -> HerdrSurface? {
        if drainHeld() { return nil }
        let drainStart = TerminalPipelineMetrics.now()
        let outcome = lock.withLock { () -> (surface: HerdrSurface, bytes: Int, rows: Int, panes: Int, firstDataAt: UInt64?, isFirstForBoot: Bool)? in
            let now = ProcessInfo.processInfo.systemUptime
            waitsForPanes = false
            // Once a second, and only while something is kept.
            if now - lastImageExpiry >= 1 {
                lastImageExpiry = now
                imageStore { if !$0.isEmpty { $0.expire(now: imageClock()) } }
            }
            for idx in pendingDrainClosed.indices where !pendingDrainClosed[idx].attachment.inbox.isEmpty {
                pendingDrainClosed[idx].attachment.writePTY(pendingDrainClosed[idx].attachment.inbox)
                pendingDrainClosed[idx].attachment.inbox = Data()
            }
            pendingDrainClosed.removeAll { $0.attachment.inbox.isEmpty && now >= $0.discardAt }
            var changed = dirty
            var needsFollowTimer = false
            var totalBytes = 0
            var dirtyRows = 0
            var earliestDataAt: UInt64?
            // Feeds one attachment and draws what it shows now: its grid, cursor, matches and images.
            func feed(_ terminal: String) {
                guard var attachment = attachments[terminal] else { return }
                let data = attachment.inbox
                attachment.inbox = Data()
                if let at = attachment.firstDataAt {
                    earliestDataAt = earliestDataAt.map { min($0, at) } ?? at
                    attachment.firstDataAt = nil
                }
                totalBytes += data.count
                if !data.isEmpty || attachment.hasPendingImages { attachment.ingest(data, now: now) }
                // The attachment that replaced one with a search is painted: the search starts again on it.
                if findRestartPane == terminal, attachment.initialModesReady, !attachment.observing,
                   let active = activeFind, active.paneID == terminal {
                    findRestartPane = nil
                    if let handler = findRestartHandler {
                        DispatchQueue.global(qos: .userInitiated).async { handler(active.paneID, active.query) }
                    }
                }
                if let frame = attachment.emulator.frame(), frame.full || !frame.rows.isEmpty || data.count > 0 {
                    dirtyRows += frame.rows.count
                    if attachment.grid.count != frame.rowCount || attachment.grid.first?.count != frame.cols {
                        attachment.grid = Self.blankGrid(cols: frame.cols, rows: frame.rowCount)
                    }
                    for (y, cells) in frame.rows where y < attachment.grid.count {
                        attachment.grid[y] = Self.row(cells, width: frame.cols)
                    }
                    // Older lines on screen hide the live cursor.
                    attachment.cursor = attachment.emulator.isAtBottom ? frame.cursor : nil
                    // A match highlight is in viewport cells: it follows the text that output,
                    // a scroll or a resize moved, and goes once the match is out of view.
                    if attachment.emulator.isSearching { attachment.highlight = attachment.emulator.followMatch() }
                    changed = true
                } else if attachment.emulator.followPending {
                    // Nothing new to draw, but the search still has rows to read.
                    let match = attachment.emulator.followMatch(), before = attachment.highlight
                    if match.map({ [$0.start.column, $0.start.row, $0.end.column, $0.end.row] })
                        != before.map({ [$0.start.column, $0.start.row, $0.end.column, $0.end.row] }) { changed = true }
                    attachment.highlight = match
                }
                // The matches in view, rebuilt only when the list or the cells under it changed.
                if attachment.emulator.isSearching {
                    if attachment.matchesStep != attachment.emulator.searchStepCount {
                        let before = attachment.matchSpans
                        attachment.refreshMatches()
                        if attachment.matchSpans != before { changed = true }
                    }
                } else if !attachment.matchSpans.isEmpty {
                    attachment.matchSpans = []
                    attachment.matchesStep = -1
                    changed = true
                }
                if attachment.emulator.followPending { needsFollowTimer = true }
                if let images = attachment.emulator.imagesIfChanged() {
                    attachment.images = images
                    changed = true
                }
                if attachment.awaitingInitialPaint && (attachment.paint.isComplete || now >= attachment.initialComposeDeadline) {
                    attachment.awaitingInitialPaint = false
                    changed = true
                }
                attachments[terminal] = attachment
            }
            for terminal in Array(attachments.keys) { feed(terminal) }
            // A pane that switched is drawn before the surface below is composed: its new attachment starts with an empty grid
            // and its images still to restore, and would show as a blank pane until the next surface.
            for terminal in serviceCandidates(now: now) {
                feed(terminal)
                changed = true
            }
            // A history that brought nothing changes what the pane says of it, though no output does.
            changed = changed || dirty
            if needsFollowTimer, !followTimerScheduled {
                // Nothing else wakes the drain for the rows a search still has to read: a step of under a millisecond in
                // every 16, so input and output have the lock the rest of the time.
                followTimerScheduled = true
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
                    guard let self else { return }
                    self.lock.withLock { self.followTimerScheduled = false; self.followTimerWakes += 1 }
                    self.wake.signal()
                }
            }
            guard let tab, tab.id == wantedTab else { return nil }
            let reporting = Set(attachments.filter { $0.value.emulator.reportsMouse }.keys)
            if reporting != shownMouseReporting { shownMouseReporting = reporting; changed = true }
            uncomposedBytes += totalBytes
            uncomposedRows += dirtyRows
            if let at = earliestDataAt { uncomposedDataAt = uncomposedDataAt.map { min($0, at) } ?? at }
            dirty = changed
            guard changed, !attachments.isEmpty else {
                // Surplus DATA wakeups may find an already-drained inbox. Keep a future
                // deadline so the next chunk still observes the same pacing window.
                if let deadline = nextComposeDeadline, now >= deadline { nextComposeDeadline = nil }
                return nil
            }
            // Even layout/attach dirtiness must respect the initial replay window.
            guard !attachments.values.contains(where: \.awaitingInitialPaint) else { return nil }
            waitsForPanes = now < panesDeadline && attaching.keys.contains { attachments[$0] == nil && placedRect($0) != nil }
            guard !waitsForPanes else { return nil }
            let isFirstForBoot = emittedBootID != tabBootID
            if !priorityProgress && !isFirstForBoot, let deadline = nextComposeDeadline, now < deadline { return nil }
            priorityProgress = false
            nextComposeDeadline = now + Self.composeInterval
            totalBytes = uncomposedBytes
            dirtyRows = uncomposedRows
            earliestDataAt = uncomposedDataAt
            uncomposedBytes = 0
            uncomposedRows = 0
            uncomposedDataAt = nil
            dirty = false
            revision += 1
            emittedBootID = tabBootID
            let area = HerdrRect(x: 0, y: 0, width: cols, height: rows)
            let visible = CoreLayout.visible(tab.root, zoomed: shownZoom)
            let panes = CoreLayout.panes(visible, in: area)
            // The focused pane may be one just split off, which the tree shown does not have yet:
            // `focus` and `reconcileSelection` asked for a new tree, and falling back to the first
            // pane meanwhile would leave the focus there once the tree arrives.
            let focusWaitsForTree = needsTree && focusedPane != nil
            if !focusWaitsForTree, focusedPane.map({ id in !panes.contains { $0.terminal == id } }) ?? true {
                focusedPane = panes.first?.terminal
            }
            let composingGeneration = visualRevision
            var surface = Self.compose(panes: panes, all: tab.root.terminals, splits: CoreLayout.splits(visible, in: area),
                                       attachments: attachments, mouseReporting: reporting,
                                       focused: focusedPane, area: area, bootID: tabBootID, revision: revision,
                                       border: theme.map { Self.encode($0.ansi.count > 8 ? $0.ansi[8] : $0.foreground) } ?? 0,
                                       findColors: findColors)
            surface.visualGeneration = composingGeneration
            return (surface, totalBytes, dirtyRows, panes.count, earliestDataAt, isFirstForBoot)
        }
        guard let outcome else { return nil }
        if let metrics = TerminalPipelineMetrics.shared {
            let doneAt = TerminalPipelineMetrics.now()
            metrics.received(outcome.surface, isPatch: !outcome.isFirstForBoot, bytes: outcome.bytes,
                             at: outcome.firstDataAt ?? drainStart, decodeNanos: doneAt - drainStart)
            metrics.record("core-compose", fields: ["dirty_rows_composed": String(outcome.rows),
                "surface_bytes_rendered": String(outcome.surface.cells.count * MemoryLayout<HerdrCell>.stride)])
            metrics.span("core-drain", start: drainStart,
                         detail: "bytes=\(outcome.bytes),rows=\(outcome.rows),panes=\(outcome.panes),first=\(outcome.isFirstForBoot)")
        }
        return outcome.surface
    }

    private func sendFocusAndFacts() {
        let (connection, targets, facts) = lock.withLock { () -> (CoreConnection?, [(Attachment, Bool)], [String: Any]) in
            var facts: [String: Any] = ["cell": [cellWidth, cellHeight]]
            if let theme {
                facts["fg"] = theme.foreground.hex
                facts["bg"] = theme.background.hex
                facts["cursor"] = theme.cursor.hex
            }
            let targets = attachments.values.filter { !$0.observing }
                .map { ($0, isTerminalPanelVisible && tab?.id == wantedTab && windowFocused == true && $0.terminal == focusedPane) }
            return (self.connection, targets, facts)
        }
        guard let connection, let payload = try? JSONSerialization.data(withJSONObject: facts) else { return }
        for (attachment, focused) in targets {
            attachment.send(CoreFrame(channel: attachment.channel, kind: .focus, payload: Data([focused ? 1 : 0])), on: connection)
            attachment.send(CoreFrame(channel: attachment.channel, kind: .facts, payload: payload), on: connection)
        }
    }

    /// Called under `lock`. Only published attachments of the selected tab count; a focus
    /// report during a tab switch must not claim panes of the previous tab.
    private func updateFocusedViewers() {
        let terminals: Set<String>
        if !cancelled, isTerminalPanelVisible, windowFocused == true, let tab, tab.id == wantedTab {
            terminals = Set(tab.root.terminals.filter { attachments[$0]?.observing == false })
        } else {
            terminals = []
        }
        Self.focusedViewers.update(ObjectIdentifier(self), on: backend.target, terminals: terminals)
    }

    private static func apply(_ colors: (foreground: TerminalRGB, background: TerminalRGB, cursor: TerminalRGB,
                                         ansi: [TerminalRGB]), to emulator: VTTerminal) {
        emulator.setColors(foreground: colors.foreground, background: colors.background, cursor: colors.cursor)
        emulator.setPalette(colors.ansi)
    }

    /// One surface for a tab: each pane's grid at its place, a line on each split's border,
    /// and Herdr's split records so the window can drag them.
    private static func compose(panes: [(terminal: String, rect: HerdrRect)], all: [String], splits: [CoreLayout.Split],
                                attachments: [String: Attachment], mouseReporting: Set<String>, focused: String?, area: HerdrRect,
                                bootID: String, revision: UInt64, border: UInt32,
                                findColors: FindColors = FindColors(nil)) -> HerdrSurface {
        var grid = blankGrid(cols: area.width, rows: area.height)
        // Panes a zoom hides keep an empty place, so the surface still names every pane of the tab.
        var rects = Dictionary(all.map { ($0, HerdrRect(x: 0, y: 0, width: 0, height: 0)) }, uniquingKeysWith: { a, _ in a })
        for (terminal, rect) in panes {
            rects[terminal] = rect
            guard let pane = attachments[terminal]?.grid else { continue }
            let highlight = attachments[terminal]?.highlight
            let spans = attachments[terminal]?.matchSpans ?? []
            for (dy, row) in pane.prefix(rect.height).enumerated() where rect.y + dy < grid.count {
                let width = min(row.count, rect.width, area.width - rect.x)
                guard width > 0 else { continue }
                for dx in 0..<width { grid[rect.y + dy][rect.x + dx] = row[dx] }
                // Every match in view, then the selected one over it; only the cells of a match are touched.
                if dy < spans.count {
                    for span in spans[dy] where span.lowerBound < width {
                        for dx in span.lowerBound...min(span.upperBound, width - 1) {
                            grid[rect.y + dy][rect.x + dx] = Self.found(row[dx], foreground: findColors.matchForeground,
                                                                        background: findColors.matchBackground)
                        }
                    }
                }
                if let highlight, dy >= highlight.start.row, dy <= highlight.end.row {
                    let from = dy == highlight.start.row ? highlight.start.column : 0
                    var to = dy == highlight.end.row ? highlight.end.column : width - 1
                    if dy == highlight.end.row, to + 1 < width, row[to + 1].skip { to += 1 }
                    if from <= to, from < width {
                        for dx in from...min(to, width - 1) {
                            grid[rect.y + dy][rect.x + dx] = Self.found(row[dx], foreground: findColors.selectedForeground,
                                                                        background: findColors.selectedBackground,
                                                                        adding: findColors.selectedModifier)
                        }
                    }
                }
            }
        }
        var records: [HerdrSplit] = []
        for split in splits {
            let line = HerdrCell(symbol: split.direction == .right ? "│" : "─", foreground: border, background: 0,
                                 modifier: 0, skip: false)
            let hit: HerdrRect
            if split.direction == .right {
                for y in split.area.y..<min(split.area.y + split.area.height, grid.count) where split.position < area.width {
                    grid[y][split.position] = line
                }
                hit = HerdrRect(x: split.position, y: split.area.y, width: 1, height: split.area.height)
            } else {
                if split.position < grid.count {
                    for x in split.area.x..<min(split.area.x + split.area.width, area.width) { grid[split.position][x] = line }
                }
                hit = HerdrRect(x: split.area.x, y: split.position, width: split.area.width, height: 1)
            }
            records.append(HerdrSplit(direction: split.direction == .right ? .horizontal : .vertical,
                                      pos: split.position, area: split.area, hitRect: hit, path: split.path))
        }
        let graphics = panes.flatMap { terminal, rect in
            guard let attachment = attachments[terminal] else { return [HerdrGraphic]() }
            return attachment.images.compactMap { graphic($0, of: terminal, stream: attachment.channel, in: rect) }
        }
        let cursor = focused.flatMap { id -> HerdrCursor? in
            // An observer's terminal can be larger than its pane, which cuts it: a cursor past
            // the pane's edge is not drawn on a neighbour.
            guard let rect = rects[id], let at = attachments[id]?.cursor,
                  at.x < rect.width, at.y < rect.height else { return nil }
            return HerdrCursor(x: rect.x + at.x, y: rect.y + at.y, visible: at.visible, shape: 0)
        }
        let paneScrollback = Dictionary(uniqueKeysWithValues: panes.compactMap { terminal, _ in
            attachments[terminal].map { (terminal, $0.scrollback()) }
        })
        return HerdrSurface(bootID: bootID, projectionRevision: 0, revision: revision,
                            width: area.width, height: area.height,
                            cells: HerdrCellRows(rows: grid, width: area.width), cursor: cursor,
                            paneIDs: all, paneRects: rects, paneInnerRects: rects,
                            mouseReportingPaneIDs: mouseReporting, splits: records, graphics: graphics,
                            focusedPaneID: focused, paneScrollback: paneScrollback)
    }

    /// Single-pane surface composition for `CoreTerminalBenchmarks`, using the exact `compose`
    /// path without exposing `Attachment`.
    static func composeForBenchmark(terminal: String, emulator: VTTerminal, grid: [[HerdrCell]],
                                    cursor: TerminalCursor?, area: HerdrRect,
                                    bootID: String, revision: UInt64,
                                    highlight: (start: (column: Int, row: Int), end: (column: Int, row: Int))? = nil,
                                    findColors: FindColors = FindColors(nil)) -> HerdrSurface {
        var attachment = Attachment(id: 1, terminal: terminal, channel: 1, emulator: emulator,
                                    rect: area, seam: CoreHistorySeam(rows: emulator.rows), grid: grid, cursor: cursor)
        // What the drain does for a searching attachment after a frame: the match list when a feed made a new one.
        if emulator.isSearching { attachment.refreshMatches() }
        attachment.highlight = highlight
        return compose(panes: [(terminal, area)], all: [terminal], splits: [],
                       attachments: [terminal: attachment], mouseReporting: [], focused: terminal,
                       area: area, bootID: bootID, revision: revision, border: 0, findColors: findColors)
    }

    /// What a mouse event in a pane does. A program that asked for mouse reports gets them,
    /// clicks, drags and the wheel alike, encoded for its mode. Otherwise the window keeps
    /// clicks for selecting text, and the wheel moves the scrollback; on the alternate screen,
    /// which has none, it sends arrow keys when the program asked for that (mode 1007), as
    /// pagers expect.
    static func mouseInput(_ mouse: HerdrMouseEvent, to emulator: VTTerminal) -> (bytes: Data?, scrolled: Bool) {
        let column = Int(mouse.column), row = Int(mouse.row), modifiers = UInt16(mouse.modifiers)
        let repeats = min(max(Int(mouse.lines), 1), maxWheelRepeat)
        // wooloo numbers buttons as Herdr does: 0 left, 1 right, 2 middle.
        func button(_ code: UInt64) -> Int { code == 1 ? 2 : code == 2 ? 3 : 1 }
        let wheel: Int?
        switch mouse.kind {
        case .scrollUp: wheel = 4
        case .scrollDown: wheel = 5
        case .scrollLeft: wheel = 6
        case .scrollRight: wheel = 7
        default: wheel = nil
        }
        // Older lines on screen: the wheel moves through them, and a click first returns to the
        // live screen, whose rows the program's reports name, without reaching the program.
        let scrolledBack = !emulator.isAtBottom
        if emulator.reportsMouse && scrolledBack && wheel == nil {
            emulator.scrollToBottom()
            return (nil, true)
        }
        if emulator.reportsMouse && !scrolledBack {
            switch mouse.kind {
            case .down(let code):
                return (emulator.encodeMouse(.press, button: button(code), column: column, row: row, modifiers: modifiers), false)
            case .up(let code):
                return (emulator.encodeMouse(.release, button: button(code), column: column, row: row, modifiers: modifiers), false)
            case .drag(let code):
                return (emulator.encodeMouse(.motion, button: button(code), column: column, row: row, modifiers: modifiers,
                                             anyButtonPressed: true), false)
            default:
                guard let wheel, let report = emulator.encodeMouse(.press, button: wheel, column: column, row: row,
                                                                    modifiers: modifiers) else { return (nil, false) }
                return (Data(Array(repeating: report, count: repeats).joined()), false)
            }
        }
        guard wheel == 4 || wheel == 5 else { return (nil, false) }
        let up = wheel == 4
        if emulator.isAlternateScreen {
            guard emulator.mode(1007), let key = emulator.encodeKey(up ? "up" : "down") else { return (nil, false) }
            return (Data(Array(repeating: key, count: repeats).joined()), false)
        }
        emulator.scroll(by: up ? -Int(max(mouse.lines, 1)) : Int(max(mouse.lines, 1)))
        return (nil, true)
    }

    /// A kitty graphics image of a pane as the surface image `TerminalPaneView` draws: at the
    /// pane's place, and cut to the pane where it runs past an edge, with the matching part
    /// of the source.
    /// `stream` is part of the image's identity: a new attachment has a new emulator, whose image
    /// ids and generations start over, so the view must not take its images for cached ones.
    static func graphic(_ image: TerminalImage, of terminal: String, stream: UInt32 = 0, in rect: HerdrRect) -> HerdrGraphic? {
        guard image.cols > 0, image.rows > 0, image.sourceWidth > 0, image.sourceHeight > 0 else { return nil }
        var column = image.column, row = image.row, cols = image.cols, rows = image.rows
        var sourceX = image.sourceX, sourceY = image.sourceY
        var sourceWidth = image.sourceWidth, sourceHeight = image.sourceHeight
        var offsetX = image.offsetX, offsetY = image.offsetY
        if column < 0 {
            let cut = -column
            guard cut < cols else { return nil }
            sourceX += sourceWidth * cut / cols; sourceWidth -= sourceWidth * cut / cols
            cols -= cut; column = 0; offsetX = 0
        }
        if row < 0 {
            let cut = -row
            guard cut < rows else { return nil }
            sourceY += sourceHeight * cut / rows; sourceHeight -= sourceHeight * cut / rows
            rows -= cut; row = 0; offsetY = 0
        }
        if column + cols > rect.width {
            let keep = rect.width - column
            guard keep > 0 else { return nil }
            sourceWidth = sourceWidth * keep / cols; cols = keep
        }
        if row + rows > rect.height {
            let keep = rect.height - row
            guard keep > 0 else { return nil }
            sourceHeight = sourceHeight * keep / rows; rows = keep
        }
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }
        let key = HerdrGraphicKey(identity: Data("core|\(terminal)|\(stream)|\(image.identity)".utf8), width: image.width,
                                  height: image.height, format: image.format == .rgba ? .rgba : .rgb,
                                  isPopup: false, dataLength: image.pixels.count)
        // The view draws negative z below the text.
        let z = image.belowText ? min(image.z, -1) : max(image.z, 0)
        return HerdrGraphic(key: key, data: image.pixels, x: rect.x + column, y: rect.y + row, cols: cols, rows: rows,
                            sourceX: sourceX, sourceY: sourceY, sourceWidth: sourceWidth, sourceHeight: sourceHeight,
                            xOffset: offsetX, yOffset: offsetY, z: z)
    }

    /// Whether a cell is inside a match that runs from `start` to `end` in reading order.
    static func contains(_ match: (start: (column: Int, row: Int), end: (column: Int, row: Int)), column: Int, row: Int) -> Bool {
        guard row >= match.start.row, row <= match.end.row else { return false }
        if row == match.start.row, column < match.start.column { return false }
        if row == match.end.row, column > match.end.column { return false }
        return true
    }

    /// A cell of a search match: the match colours replace the cell's own (and its reverse video, which would
    /// swap them), and it keeps bold, italic and underline.
    static func found(_ cell: HerdrCell, foreground: UInt32, background: UInt32, adding extra: UInt16 = 0) -> HerdrCell {
        let reverse: UInt16 = 64, faint: UInt16 = 2
        return HerdrCell(symbol: cell.symbol, foreground: foreground, background: background,
                         modifier: cell.modifier & ~(reverse | faint) | extra, skip: cell.skip, hyperlink: cell.hyperlink)
    }

    static func encode(_ rgb: TerminalRGB) -> UInt32 {
        0x0200_0000 | UInt32(rgb.r) << 16 | UInt32(rgb.g) << 8 | UInt32(rgb.b)
    }

    // MARK: Surfaces

    static func blankGrid(cols: Int, rows: Int) -> [[HerdrCell]] {
        Array(repeating: Array(repeating: blank, count: max(cols, 1)), count: max(rows, 1))
    }

    static let blank = HerdrCell(symbol: " ", foreground: 0, background: 0, modifier: 0, skip: false)

    /// One row of emulator cells as Herdr cells, padded or cut to `width`.
    static func row(_ cells: [TerminalCell], width: Int) -> [HerdrCell] {
        var row = cells.prefix(width).map(cell)
        if row.count < width { row += Array(repeating: blank, count: width - row.count) }
        return row
    }

    /// The same encoding Herdr's surfaces use: colour kind 2 is RGB, 0 the default; modifier
    /// bits follow ratatui (bold 1, dim 2, italic 4, underline 8, blink 16, reverse 64, hidden
    /// 128, crossed out 256); a wide character's second column is `skip`.
    static func cell(_ cell: TerminalCell) -> HerdrCell {
        func color(_ rgb: TerminalRGB?) -> UInt32 {
            guard let rgb else { return 0 }
            return 0x0200_0000 | UInt32(rgb.r) << 16 | UInt32(rgb.g) << 8 | UInt32(rgb.b)
        }
        var modifier: UInt16 = 0
        if cell.style.contains(.bold) { modifier |= 1 }
        if cell.style.contains(.faint) { modifier |= 2 }
        if cell.style.contains(.italic) { modifier |= 4 }
        if cell.style.contains(.underline) { modifier |= 8 }
        if cell.style.contains(.blink) { modifier |= 16 }
        if cell.style.contains(.inverse) { modifier |= 64 }
        if cell.style.contains(.invisible) { modifier |= 128 }
        if cell.style.contains(.strikethrough) { modifier |= 256 }
        return HerdrCell(symbol: cell.text.isEmpty ? " " : cell.text, foreground: color(cell.foreground),
                         background: color(cell.background), modifier: modifier, skip: cell.width == .spacer)
    }
}

extension CoreSessionBackend: TerminalPresentationProvider {
    func makePresentation(timeouts: HerdrEndpointTimeouts) -> any TerminalPresentation {
        CoreTerminalPresentation(backend: self)
    }
}

private extension TerminalRGB {
    init(_ color: UInt32) { self.init(UInt8((color >> 16) & 255), UInt8((color >> 8) & 255), UInt8(color & 255)) }
}

/// Where a backend keeps its `CoreImageStore`, behind a lock. Presentations are rebuilt on every
/// reconnect and paused when a window shows another connection, but the backend lives as long as
/// its store (`HerdrStore`): the images outlive them and go when it is released.
final class CoreImageStoreBox: @unchecked Sendable {
    private let lock = NSLock()
    private var store = CoreImageStore()
    func withStore<R>(_ body: (inout CoreImageStore) -> R) -> R { lock.withLock { body(&store) } }
}

/// The kitty images of terminals a window left (`CoreTerminalPresentation.retire`), by core and
/// terminal: what the next attach restores. Not thread-safe (use it through `CoreImageStoreBox`)
/// and memory only: the images are screenshots. The clock is passed in so tests can age it.
/// A paused connection holds at most `KittyImageBudget.presentationLimit` for at most `retention`.
struct CoreImageStore {
    struct Key: Hashable { let core: String; let terminal: String }
    private struct Entry { var set: TerminalImageSet; let detachedAt: TimeInterval }
    private var entries: [Key: Entry] = [:]
    /// How long a detached terminal's images are kept.
    static let retention: TimeInterval = 30 * 60

    var byteCount: Int { entries.values.reduce(0) { $0 + $1.set.byteCount } }
    var terminals: Set<String> { Set(entries.keys.map(\.terminal)) }
    var isEmpty: Bool { entries.isEmpty }

    /// Keeps `set` as `terminal`'s images from `now`. `otherBytes` is what other holders (the image
    /// watchers) use of the presentation's budget: when all of it is over
    /// `KittyImageBudget.presentationLimit`, the oldest detached terminals go first.
    mutating func put(_ set: TerminalImageSet, core: String, terminal: String, now: TimeInterval, otherBytes: Int = 0) {
        let key = Key(core: core, terminal: terminal)
        expire(now: now)
        guard !set.isEmpty else { entries[key] = nil; return }
        entries[key] = Entry(set: set, detachedAt: now)
        evict(otherBytes: otherBytes)
    }

    /// Frees the oldest entries until the store and `otherBytes` fit the budget.
    mutating func evict(otherBytes: Int = 0) {
        while byteCount + otherBytes > KittyImageBudget.presentationLimit,
              let oldest = entries.min(by: { $0.value.detachedAt < $1.value.detachedAt })?.key {
            entries[oldest] = nil
        }
    }

    /// Takes `terminal`'s images out, unless they are older than the retention.
    mutating func take(core: String, terminal: String, now: TimeInterval) -> TerminalImageSet? {
        guard let entry = entries.removeValue(forKey: Key(core: core, terminal: terminal)),
              now - entry.detachedAt < Self.retention else { return nil }
        return entry.set
    }

    mutating func expire(now: TimeInterval) {
        entries = entries.filter { now - $0.value.detachedAt < Self.retention }
    }

    mutating func drop(terminal: String) { entries = entries.filter { $0.key.terminal != terminal } }
    mutating func drop(notIn terminals: Set<String>) { entries = entries.filter { terminals.contains($0.key.terminal) } }
    mutating func drop(coreOtherThan core: String) { entries = entries.filter { $0.key.core == core } }
    mutating func removeAll() { entries = [:] }
}

/// The cell colours (Herdr's encoding) of a search match and of the selected one, from the theme. The text of each
/// is whichever of the theme's foreground and background, black and white reads best on that background (4.5:1 or
/// better, always reachable with black or white); the match background is the theme's yellow mixed into the
/// background until it stands out from it, and the selected one is the theme colour furthest from the match
/// background, with bold and underline besides so colour is not the only cue.
struct FindColors: Equatable {
    var matchForeground: UInt32
    var matchBackground: UInt32
    var selectedForeground: UInt32
    var selectedBackground: UInt32
    /// Added to the modifiers of the selected match's cells: bold and underline.
    var selectedModifier: UInt16 = 1 | 8

    init(_ theme: WoolooTheme?) {
        let theme = theme ?? WoolooTheme.named(WoolooTheme.fallbackID)!
        func rgb(_ color: UInt32) -> UInt32 { 0x0200_0000 | (color & 0xff_ffff) }
        func mixed(_ top: UInt32, over bottom: UInt32, _ share: Double) -> UInt32 {
            func channel(_ shift: UInt32) -> UInt32 {
                let t = Double((top >> shift) & 255), b = Double((bottom >> shift) & 255)
                return UInt32((t * share + b * (1 - share)).rounded())
            }
            return channel(16) << 16 | channel(8) << 8 | channel(0)
        }
        func text(on background: UInt32) -> UInt32 {
            [theme.foreground, theme.background, 0x000000, 0xffffff].max {
                Self.contrast($0, background) < Self.contrast($1, background)
            }!
        }
        var share = 0.4
        var match = mixed(theme.herdr.yellow, over: theme.background, share)
        while Self.contrast(match, theme.background) < 1.5, share < 0.95 {
            share += 0.1
            match = mixed(theme.herdr.yellow, over: theme.background, share)
        }
        let selected = [theme.herdr.peach, theme.herdr.red, theme.herdr.blue, theme.herdr.mauve, theme.herdr.green,
                        theme.herdr.teal].max { Self.contrast($0, match) < Self.contrast($1, match) }!
        matchBackground = rgb(match)
        matchForeground = rgb(text(on: match))
        selectedBackground = rgb(selected)
        selectedForeground = rgb(text(on: selected))
    }

    /// WCAG contrast ratio between two 0xRRGGBB colours.
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ color: UInt32) -> Double {
            func channel(_ shift: UInt32) -> Double {
                let v = Double((color >> shift) & 255) / 255
                return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }
        let (high, low) = (max(luminance(a), luminance(b)), min(luminance(a), luminance(b)))
        return (high + 0.05) / (low + 0.05)
    }
}

/// Joins the history of a first picture and its screen. After the history hc 0.1.23 sends one line feed more than the screen has
/// rows, which leaves a blank row that the program never printed: that one line feed is dropped. A core that sends as many as the
/// screen has rows is left alone, and so is everything after the picture.
struct CoreHistorySeam {
    private static let clear = Array("\u{1b}[H\u{1b}[2J".utf8), end = Array("\u{1b}[?9001".utf8)
    /// Of the screen that the picture was asked for.
    let rows: Int
    private var isOver = false, hasBegun = false
    private var lineFeeds = 0
    /// How much of `clear`, after the line feeds, and of `end` was read.
    private var clearing = 0, ending = 0
    /// The last line feed and what follows it, until it is known whether that is the seam.
    private var held = Data()

    init(rows: Int) { self.rows = rows }

    /// The bytes for the terminal, and how many were dropped.
    mutating func filter(_ data: Data) -> (bytes: Data, dropped: Int) {
        guard !isOver, !data.isEmpty else { return (data, 0) }
        // A picture starts with a CAN or an escape sequence.
        if !hasBegun, let first = data.first, first != 0x18, first != 0x1b { isOver = true; return (data, 0) }
        hasBegun = true
        var bytes = held + data
        // Where the line feed is that may be one too many.
        var extra = held.isEmpty ? nil : 0, at = held.count
        held = Data()
        for byte in data {
            defer { at += 1 }
            ending = byte == Self.end[ending] ? ending + 1 : byte == Self.end[0] ? 1 : 0
            if ending == Self.end.count {
                isOver = true
                return (bytes, 0)
            }
            if byte == 0x0a, clearing == 0 {
                lineFeeds += 1
                extra = lineFeeds == rows + 1 ? at : nil
            } else if extra != nil, byte == Self.clear[clearing] {
                clearing += 1
                if clearing == Self.clear.count, let extra {
                    isOver = true
                    bytes.remove(at: extra)
                    return (bytes, 1)
                }
            } else {
                (lineFeeds, clearing, extra) = (byte == 0x0a ? 1 : 0, 0, nil)
            }
        }
        if let extra {
            held = Data(bytes[extra...])
            bytes = Data(bytes[..<extra])
        }
        return (bytes, 0)
    }
}

/// hc 0.1.23 has no explicit first-paint/overflow frame. Recognize its reset and
/// paint-state trailer at VT sequence boundaries, including across DATA frames.
/// Live bytes that reproduce a complete paint within 200 ms remain indistinguishable
/// from replay until upstream provides an end_of_first_paint/overflow feature.
struct CoreInitialPaintScanner {
    private enum State { case ground, escape, csi, string, stringEscape }
    private var state = State.ground
    private var csi: [UInt8] = []
    private(set) var sawInitialPaintPreamble = false
    private(set) var isComplete = false
    private var pictures = 0
    /// Core painted again, before the end of the first picture or after it: it gives up a viewer that is too far behind, and
    /// paints the screen alone. Output is missing in between.
    var wasCut: Bool { pictures > 1 }
    /// A picture has started and not ended.
    private(set) var isPainting = false
    /// Where, in the bytes of the last `append`, its last picture ended.
    private(set) var pictureEnd: Int?
    private var previousByte: UInt8 = 0, followsCancel = false

    /// Feeds bytes and returns how many of them it took up to and including the final byte of
    /// the paint's `?9001` trailer, when that byte is in `data` (the paint's end: the parser is
    /// between sequences there); nil when this call did not complete it.
    @discardableResult
    mutating func append(_ data: Data) -> Int? {
        let wasComplete = isComplete
        var completedAt: Int?
        pictureEnd = nil
        for (index, byte) in data.enumerated() {
            if byte == 0x1b { followsCancel = previousByte == 0x18 }
            previousByte = byte
            if byte == 0x18 || byte == 0x1a { state = .ground; csi = []; continue }
            switch state {
            case .ground:
                if byte == 0x1b { state = .escape }
            case .escape:
                switch byte {
                case 0x5b: state = .csi; csi = []
                case 0x5d, 0x50, 0x5f, 0x5e, 0x58: state = .string
                case 0x1b: break
                default: state = .ground
                }
            case .csi:
                if byte == 0x1b { state = .escape; csi = []; continue }
                if (0x40...0x7e).contains(byte) {
                    csi.append(byte)
                    if csi == Array("!p".utf8) || csi == Array("?2004l".utf8) {
                        sawInitialPaintPreamble = true
                    }
                    // A program may send this reset too, and Core does before it draws a full-screen program, but only a picture
                    // of Core's has a CAN right before it.
                    if csi == Array("!p".utf8), pictures == 0 || followsCancel {
                        pictures += 1
                        isPainting = true
                    }
                    if sawInitialPaintPreamble && (csi == Array("?9001l".utf8) || csi == Array("?9001h".utf8)) {
                        if !isComplete && !wasComplete && completedAt == nil { completedAt = index + 1 }
                        if isPainting || !isComplete { pictureEnd = index + 1 }
                        isPainting = false
                        isComplete = true
                    }
                    state = .ground; csi = []
                } else if csi.count < 64 { csi.append(byte) }
            case .string:
                if byte == 0x1b { state = .stringEscape }
                else if byte == 7 { state = .ground }
            case .stringEscape:
                if byte == 0x5c { state = .ground }
                else if byte != 0x1b { state = .string }
            }
        }
        return completedAt
    }
}

/// What waits to be typed in each terminal of one window, and what became of it. The backend keeps it, since it outlives the connections.
/// The rule is `HeldTerminalInput`; this knows whether there is a connection, and which program a terminal runs.
final class HeldTerminalInputs: @unchecked Sendable {
    enum Item {
        case bytes(Data)
        case mouse(HerdrMouseEvent)
        case event(HerdrInputEvent)
    }
    typealias Pane = HeldTerminalInput<Item>
    private struct Program: Equatable {
        let pid: Int64?
        let createdMs: UInt64?
    }

    private let lock = NSLock()
    private var storedTimes = HeldTerminalInputTimes()
    private var storedPanes: [String: Pane] = [:]
    /// The presentation that uses it: one that ends late changes nothing for the next.
    private weak var owner: CoreTerminalPresentation?
    /// False from when a connection failed until the next one is there. The first one is not missed: what is typed waits for it.
    private var hasTerminals = true
    private var hasEvents = true
    private var coreID: String?
    private var programs: [String: Program] = [:]

    var times: HeldTerminalInputTimes {
        get { lock.withLock { storedTimes } }
        set { lock.withLock { storedTimes = newValue } }
    }
    /// Its lock is held during a change: nothing in it may ask this object again.
    var panes: [String: Pane] {
        get { lock.withLock { storedPanes } }
        _modify {
            lock.lock()
            defer { lock.unlock() }
            yield &storedPanes
        }
    }
    var isConnected: Bool { lock.withLock { hasTerminals && hasEvents } }

    /// It goes on while the Mac sleeps, unlike `systemUptime`, so a night's sleep makes the text old.
    static func clock() -> TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 }

    /// What waits stays, for this one to send if it is not too old by then: the window left the presentation before. If that one failed,
    /// nothing waits any more.
    func claim(_ presentation: CoreTerminalPresentation) { lock.withLock { owner = presentation } }

    func connected(_ presentation: CoreTerminalPresentation, coreID: String) {
        lock.withLock {
            guard owner === presentation else { return }
            hasTerminals = true
            if let known = self.coreID, known != coreID {
                programs = [:]
                let now = Self.clock()
                for pane in Array(storedPanes.keys) { storedPanes[pane]?.changedProgram(at: now) }
            }
            self.coreID = coreID
        }
    }

    /// Its connection ended, and not because the window left it.
    func failed(_ presentation: CoreTerminalPresentation) {
        lock.withLock {
            guard owner === presentation else { return }
            hasTerminals = false
            loseLocked(.connection, in: nil, withSent: true, awaitsScreen: true)
        }
    }

    /// The window's connection for events and the tree, without which it shows no terminal.
    /// `keyboard`: the terminal that had it until now.
    func setHasEvents(_ value: Bool, keyboard: String? = nil) {
        lock.withLock {
            guard hasEvents != value else { return }
            hasEvents = value
            guard !value else { return }
            loseLocked(.connection, in: nil, withSent: true, awaitsScreen: true)
            if let keyboard { storedPanes[keyboard, default: .init(times: storedTimes)].mayMissKeys(at: Self.clock()) }
        }
    }

    /// Nil: in every terminal.
    func lose(_ reason: HeldTerminalInputLoss, by presentation: CoreTerminalPresentation, in terminal: String? = nil, withSent: Bool,
              awaitsScreen: Bool = false) {
        lock.withLock {
            guard owner === presentation else { return }
            loseLocked(reason, in: terminal, withSent: withSent, awaitsScreen: awaitsScreen)
        }
    }

    func programEnded(in terminal: String?, by presentation: CoreTerminalPresentation) {
        lock.withLock {
            guard owner === presentation else { return }
            if let terminal { programs[terminal] = nil } else { programs = [:] }
            loseLocked(.program, in: terminal, withSent: true, awaitsScreen: false)
        }
    }

    /// The core has these terminals now.
    func shows(_ terminals: [CoreTerminal], by presentation: CoreTerminalPresentation) {
        lock.withLock {
            guard owner === presentation else { return }
            let now = Self.clock()
            var current: [String: Program] = [:]
            for terminal in terminals where terminal.pid != nil || terminal.createdMs != nil {
                let program = Program(pid: terminal.pid, createdMs: terminal.createdMs)
                current[terminal.address] = program
                if let before = programs[terminal.address], before != program { storedPanes[terminal.address]?.changedProgram(at: now) }
            }
            programs = current
            let existing = Set(terminals.map(\.address))
            storedPanes = storedPanes.filter { existing.contains($0.key) }
        }
    }

    /// A key was typed without a connection.
    func refuse(_ pane: String) {
        lock.withLock { storedPanes[pane, default: .init(times: storedTimes)].refuse(.connection, at: Self.clock()) }
    }

    /// What the window says of these terminals while no presentation shows them.
    func message(in shown: Set<String>, connected: Bool) -> String? {
        lock.withLock {
            shown.sorted().lazy.compactMap { self.storedPanes[$0]?.message(ready: false, connected: connected) }.first
        }.map(CoreTerminalPresentation.text(of:))
    }

    private func loseLocked(_ reason: HeldTerminalInputLoss, in terminal: String?, withSent: Bool, awaitsScreen: Bool) {
        let now = Self.clock()
        for pane in terminal.map({ [$0] }) ?? Array(storedPanes.keys) {
            storedPanes[pane]?.lose(reason, at: now, withSent: withSent, awaitsScreen: awaitsScreen)
        }
    }
}
