import Foundation

/// Time for the review's schedulers, replaced by a fake in tests. Seconds from any fixed origin.
protocol ReviewClock: Sendable {
    var now: TimeInterval { get }
}

struct SystemReviewClock: ReviewClock {
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// A throttle with a maximum wait, not a debounce: a writer that never pauses still gets a refresh every
/// `maximum` seconds (epic #385, D7). `wait` is the quiet time after the last change that triggers one.
struct ReviewThrottle: Sendable {
    let wait: TimeInterval
    let maximum: TimeInterval
    private var first: TimeInterval?
    private var last: TimeInterval?

    init(wait: TimeInterval = 0.3, maximum: TimeInterval = 2) {
        self.wait = wait
        self.maximum = maximum
    }

    var isPending: Bool { first != nil }

    mutating func note(_ now: TimeInterval) {
        if first == nil { first = now }
        last = now
    }

    /// When a refresh is due, nil with nothing pending.
    var deadline: TimeInterval? {
        guard let first, let last else { return nil }
        return min(last + wait, first + maximum)
    }

    func isDue(_ now: TimeInterval) -> Bool { deadline.map { now >= $0 } ?? false }

    /// The refresh has started: what was noted before it is served; a change during it starts a new wait.
    mutating func served() { first = nil; last = nil }
}

/// The SSH poll: every `fast` seconds, every `slow` after `idleAfter` seconds without a changed signature,
/// never while the tab is hidden, the window is not active or a read is running, and never sooner than
/// `costFactor` times the last read took (design 6).
struct ReviewPoll: Sendable {
    let fast: TimeInterval
    let slow: TimeInterval
    let idleAfter: TimeInterval
    let costFactor: Double
    private var lastPoll: TimeInterval?
    private var lastChange: TimeInterval?
    private var lastDuration: TimeInterval = 0

    init(fast: TimeInterval = 2, slow: TimeInterval = 10, idleAfter: TimeInterval = 60, costFactor: Double = 3) {
        self.fast = fast
        self.slow = slow
        self.idleAfter = idleAfter
        self.costFactor = costFactor
    }

    /// A poll ended at `now` after `duration`; `changed` says its signature differed from the one before.
    mutating func didPoll(at now: TimeInterval, duration: TimeInterval, changed: Bool) {
        lastPoll = now
        lastDuration = duration
        if changed || lastChange == nil { lastChange = now }
    }

    /// The tab was shown again or the window became active: the interval starts over.
    mutating func reset(at now: TimeInterval) {
        lastChange = now
    }

    func interval(at now: TimeInterval) -> TimeInterval {
        guard let lastChange, now - lastChange >= idleAfter else { return fast }
        return slow
    }

    /// When to poll next, nil while nothing may be read. A first poll is immediate.
    func next(now: TimeInterval, visible: Bool, windowActive: Bool, inFlight: Bool) -> TimeInterval? {
        guard visible, windowActive, !inFlight else { return nil }
        guard let lastPoll else { return now }
        return lastPoll + max(interval(at: now), costFactor * lastDuration)
    }
}
