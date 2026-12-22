import Foundation

/// What waits to be typed into one terminal, and what becomes of it (#559). Foundation only, with the time as an argument:
/// `CoreTerminalPresentation` asks it, and holds its lock meanwhile.
///
/// What reaches a terminal is whole runs of keys, never the end of a command without its beginning. A run ends with a `pause`. The one
/// exception is a sending that was cut, whose beginning has gone already: then the message says so (`partSent`).
///
/// It is open (keys go straight on), or it holds what waits, or it refuses. Text waits for `limit` from its first key, wherever the person
/// is meanwhile, and is then dropped as a whole. If the person was still typing it, the rest of the run is refused: until the terminal has
/// its screen (`ready`) and no key came for a `pause`.
///
/// Text that is lost for another reason (`lose`: the connection or the program ended) follows the same rule, and the message names it (#562).
struct HeldTerminalInput<Item> {
    private struct Entry {
        let id: UInt64
        let item: Item
        let typed: Bool
        let at: TimeInterval
    }

    let times: HeldTerminalInputTimes
    private var entries: [Entry] = []
    private var nextID: UInt64 = 0
    /// Something of what waited has gone, and the rest waits still.
    private var begun = false
    /// The service thread is sending: nothing is too old until it stops.
    private var sending = false
    /// When the last key that reached the terminal was typed.
    private var lastReached: TimeInterval?
    /// `lastKey`: the last one that was dropped or refused. `awaitsScreen`: the pause counts from when the screen is there, since keys may
    /// have been typed meanwhile that wooloo never saw. `silent`: nobody is known to have typed, so there is nothing to say.
    private var refusal: (lastKey: TimeInterval, partSent: Bool, reason: HeldTerminalInputLoss, awaitsScreen: Bool, silent: Bool)?
    private var notice: (start: TimeInterval, partSent: Bool, reason: HeldTerminalInputLoss)?
    /// No click waits that is older than this.
    private var oldestClick: TimeInterval?

    init(times: HeldTerminalInputTimes = .init()) { self.times = times }

    var isWaiting: Bool { !entries.isEmpty }
    var waitsWithTyping: Bool { entries.contains(where: \.typed) }
    var isRefusing: Bool { refusal != nil }

    /// Whether a key would be refused now, without telling it that one came.
    func refuses(at now: TimeInterval, ready: Bool) -> Bool {
        guard let refusal else { return false }
        return !ready || refusal.awaitsScreen || now - refusal.lastKey < times.pause
    }

    /// A key came. False: it is refused. True: it goes on, to be held or written, and the caller says which (`hold`, `wrote`).
    mutating func takesKey(at now: TimeInterval, ready: Bool) -> Bool {
        if entries.isEmpty && refusal == nil && notice == nil { return true }
        endRefusal(at: now, ready: ready)
        if refusal == nil, !sending, isTooOld(at: now) {
            // Before the new key joins it. After a pause the key begins another run, which waits with its own time.
            drop(at: now, refusing: isCut)
        } else if let notice, now >= notice.start + times.noticeMinimum {
            // Not before: whoever types without pause is the one who loses text, and would never see it.
            self.notice = nil
        }
        dropOldClicks(at: now)
        guard refusal == nil else {
            refusal?.lastKey = now
            refusal?.silent = false
            return false
        }
        return true
    }

    /// A key came that can't go for `reason`, and neither can the rest of its run.
    mutating func refuse(_ reason: HeldTerminalInputLoss, at now: TimeInterval) {
        lose(reason, at: now, withSent: true, awaitsScreen: true)
        refusal = (now, refusal?.partSent ?? false, refusal?.reason ?? reason, true, false)
        notice = nil
    }

    /// Without a connection the window shows no terminal, so nobody sees what is typed at it: a key in the first `pause` after the screen
    /// may be the end of a command, and is refused.
    mutating func mayMissKeys(at now: TimeInterval) {
        if refusal == nil { refusal = (now, false, .connection, true, true) }
    }

    /// What waits is for a connection or a program that is gone: all of it goes, and the rest of its run is refused. `withSent`: a run that
    /// went straight on is broken too. Nothing happens if nobody typed.
    mutating func lose(_ reason: HeldTerminalInputLoss, at now: TimeInterval, withSent: Bool, awaitsScreen: Bool = false) {
        let sentKey = withSent ? lastReached.flatMap { now - $0 < times.pause ? $0 : nil } : nil
        let lastKey = entries.last(where: \.typed)?.at ?? sentKey
        let partSent = isCut || (sending && waitsWithTyping) || sentKey != nil
        entries = []
        begun = false
        if refusal != nil {
            // Lost events say less than what is known already, and a program that is gone stays gone whichever connection is back first.
            if reason != .events, refusal?.reason != .program { refusal?.reason = reason }
            if awaitsScreen { refusal?.awaitsScreen = true }
        } else if let lastKey {
            refusal = (lastKey, partSent, reason, awaitsScreen, false)
            notice = nil
        }
    }

    /// The terminal is another program's now: what was typed at the one before says nothing about its line.
    mutating func changedProgram(at now: TimeInterval) {
        lose(.program, at: now, withSent: true)
        refusal?.partSent = false
        notice = nil
    }

    /// The key went to the terminal.
    mutating func wrote(at now: TimeInterval) { lastReached = now }

    mutating func hold(_ item: Item, typed: Bool, at now: TimeInterval) {
        entries.append(Entry(id: nextID, item: item, typed: typed, at: now))
        if !typed, oldestClick == nil { oldestClick = now }
        nextID += 1
    }

    /// The terminal can take what waits. False: nothing of it may go. The age counts now, and no more until `endSending`.
    mutating func beginSending(at now: TimeInterval) -> Bool {
        dropOldClicks(at: now)
        if isTooOld(at: now) {
            drop(at: now, refusing: isCut)
            endRefusal(at: now, ready: true)
        }
        sending = isWaiting
        return sending
    }

    var first: (id: UInt64, item: Item)? { entries.first.map { ($0.id, $0.item) } }

    /// `first` has gone. It may have been discarded meanwhile (`discard`).
    mutating func sent(_ id: UInt64) {
        guard let entry = entries.first, entry.id == id else { return }
        entries.removeFirst()
        if entry.typed { lastReached = entry.at; begun = true }
        if !waitsWithTyping { begun = false }
    }

    mutating func endSending() { sending = false }

    /// Time went by. `waitsForScreen`: the terminal is in front and takes typing as soon as its screen comes. `isLate`: that is late, so
    /// that what is dropped now was typed at a terminal that does not answer.
    mutating func tick(at now: TimeInterval, ready: Bool, waitsForScreen: Bool, isLate: Bool) {
        endRefusal(at: now, ready: ready)
        if let notice, now >= notice.start + times.notice { self.notice = nil }
        guard waitsForScreen, !sending else { return }
        dropOldClicks(at: now)
        if isTooOld(at: now) { drop(at: now, refusing: isLate || isCut) }
    }

    /// When `tick` has something to do next.
    func nextTick(ready: Bool, waitsForScreen: Bool) -> TimeInterval? {
        [ready ? refusal.map { $0.awaitsScreen ? $0.lastKey : $0.lastKey + times.pause } : nil, notice.map { $0.start + times.notice },
         waitsForScreen ? firstTyped.map { $0.at + times.limit } : nil].compactMap { $0 }.min()
    }

    func message(ready: Bool, connected: Bool = true) -> HeldTerminalInputMessage? {
        if let refusal {
            if refusal.silent { return nil }
            guard connected else { return .noConnection(partSent: refusal.partSent) }
            return ready ? .pause(partSent: refusal.partSent, reason: refusal.reason) : .noScreen(partSent: refusal.partSent, reason: refusal.reason)
        }
        // "Typing works again" is not true now.
        guard connected else { return nil }
        return notice.map { .discarded(partSent: $0.partSent, reason: $0.reason) }
    }

    private var firstTyped: Entry? { entries.first(where: \.typed) }

    private func isTooOld(at now: TimeInterval) -> Bool {
        firstTyped.map { now - $0.at >= times.limit } ?? false
    }

    /// The beginning of what waits has gone already, from here or straight on.
    private var isCut: Bool {
        guard let first = firstTyped else { return false }
        return begun || lastReached.map { first.at - $0 < times.pause } ?? false
    }

    private mutating func drop(at now: TimeInterval, refusing: Bool) {
        guard let last = entries.lastIndex(where: \.typed) else { return }
        let partSent = isCut
        if refusing || now - entries[last].at < times.pause {
            refusal = (entries[last].at, partSent, .tooLate, false, false)
            notice = nil
            entries = []
        } else {
            // A click made since then belongs to what the person does now.
            entries.removeSubrange(...last)
            notice = (now, partSent, .tooLate)
        }
        begun = false
    }

    /// A click counts by itself, and goes without a word.
    private mutating func dropOldClicks(at now: TimeInterval) {
        // Asked on every key: it must not look through all that waits.
        guard !sending, let oldestClick, now - oldestClick >= times.limit else { return }
        entries.removeAll { !$0.typed && now - $0.at >= times.limit }
        self.oldestClick = entries.first { !$0.typed }?.at
    }

    private mutating func endRefusal(at now: TimeInterval, ready: Bool) {
        if ready, let waiting = refusal, waiting.awaitsScreen {
            refusal?.awaitsScreen = false
            refusal?.lastKey = max(waiting.lastKey, now)
        }
        guard let refusal, !refuses(at: now, ready: ready) else { return }
        self.refusal = nil
        if refusal.silent { return }
        // The screen does not take the news with it: the person gets the time to read that text was lost.
        notice = (now, refusal.partSent, refusal.reason)
    }
}

/// Why text was lost.
enum HeldTerminalInputLoss: Equatable {
    case tooLate
    /// Nobody knows whether the last keys before it arrived.
    case connection
    /// The program ended or restarted, or the terminal is another one.
    case program
    /// The core lost events, or can't say which it sent: what waits may be for a program that is gone.
    case events
}

/// What the window says of text that was lost. `partSent`: its beginning had gone already, or may have.
enum HeldTerminalInputMessage: Equatable {
    /// Typing is refused, and there is no connection.
    case noConnection(partSent: Bool)
    /// Typing is refused, and the screen has not come.
    case noScreen(partSent: Bool, reason: HeldTerminalInputLoss = .tooLate)
    /// Typing is refused until the person pauses.
    case pause(partSent: Bool, reason: HeldTerminalInputLoss = .tooLate)
    /// Typing works again.
    case discarded(partSent: Bool, reason: HeldTerminalInputLoss = .tooLate)
}

struct HeldTerminalInputTimes {
    /// Text that lands later than this, in whatever the terminal asks by then, is worse than text that is lost.
    var limit: TimeInterval = 5
    /// What separates one command from the next.
    var pause: TimeInterval = 1
    /// How long the window says that text was lost, once typing works again. A key typed after the minimum ends it before.
    var notice: TimeInterval = 8
    var noticeMinimum: TimeInterval = 2
}
