import AppKit
import SwiftUI
import UserNotifications

/// The two alerts Herdr defines: an agent finished, or an agent needs input.
enum HerdrAlertKind: String {
    case done
    case request

    var icon: String { self == .done ? "checkmark.circle.fill" : "bell.badge.fill" }
    var label: String { self == .done ? "Done" : "Needs input" }
}

struct HerdrToast: Identifiable, Equatable {
    let id = UUID()
    let kind: HerdrAlertKind
    let paneID: String
    let title: String
    let body: String
    var contextID: String = ""
}

/// Herdr's `[ui.sound]` and `[ui.toast]` settings from config.toml.
struct HerdrNotificationSettings {
    enum Delivery: String, CaseIterable {
        case off, herdr, terminal, system
    }

    var soundEnabled = true
    var soundPath: String?
    var donePath: String?
    var requestPath: String?
    /// Per-agent override: "default", "on", or "off".
    var agentSounds: [String: String] = [:]
    /// Herdr defaults to off; wooloo shows system notifications unless config.toml says otherwise.
    static let defaultDelivery = Delivery.system
    var delivery = defaultDelivery
    var delaySeconds = 1
    var toastPosition = "bottom-right"

    /// Agents Herdr detects, for per-agent sound overrides.
    static let knownAgents = ["claude", "codex", "gemini", "cursor", "copilot", "opencode", "amp", "cline",
                              "devin", "droid", "grok", "hermes", "kilo", "kimi", "kiro", "letta", "maki",
                              "pi", "qodercli", "qwen"]
    /// Herdr mutes these unless configured otherwise.
    static let mutedByDefault: Set<String> = ["droid"]

    static func load() -> HerdrNotificationSettings {
        let document = HerdrConfigDocument(text: (try? HerdrConfigFile.read(at: HerdrConfigFile.url)) ?? "")
        var settings = HerdrNotificationSettings()
        settings.soundEnabled = document.bool(section: "ui.sound", key: "enabled", default: true)
        settings.soundPath = document.string(section: "ui.sound", key: "path", default: "")
        settings.donePath = document.string(section: "ui.sound", key: "done_path", default: "")
        settings.requestPath = document.string(section: "ui.sound", key: "request_path", default: "")
        for agent in knownAgents {
            let value = document.string(section: "ui.sound.agents", key: agent, default: "default")
            if value != "default" { settings.agentSounds[agent] = value }
        }
        settings.delivery = Delivery(rawValue: document.string(section: "ui.toast", key: "delivery",
                                                                default: defaultDelivery.rawValue)) ?? defaultDelivery
        settings.delaySeconds = max(0, document.integer(section: "ui.toast", key: "delay_seconds", default: 1))
        settings.toastPosition = document.string(section: "ui.toast.herdr", key: "position", default: "bottom-right")
        return settings
    }

    func playsSound(for agent: String?) -> Bool {
        guard ProcessInfo.processInfo.environment["HERDR_DISABLE_SOUND"] == nil else { return false }
        // Core agents report their own names, such as "claude-code" for Herdr's "claude".
        let name = agent.map(AgentProvider.canonicalKind) ?? ""
        switch agentSounds[name] {
        case "on": return true
        case "off": return false
        default: return soundEnabled && !Self.mutedByDefault.contains(name)
        }
    }

    func soundURL(for kind: HerdrAlertKind) -> URL? {
        let specific = kind == .done ? donePath : requestPath
        guard let path = [specific, soundPath].compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return nil }
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded) }
        return HerdrConfigFile.url.deletingLastPathComponent().appendingPathComponent(expanded)
    }
}

/// Watches agent status changes, plays Herdr's alert sounds, shows toasts, and keeps
/// unread attention marks until the user looks at the pane.
@MainActor
final class HerdrNotifier: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = HerdrNotifier()
    private struct WindowRegistration {
        let window: () -> NSWindow?
        let watched: () -> (String, String)?
        let open: (String, String) -> Bool
    }
    private var windows: [UUID: WindowRegistration] = [:]
    private var deliveryGeneration = 0
    private var contextBaselines: Set<String> = []
    private var statusScopes: [String: Set<String>] = [:]
    private var contextEpochs: [String: UUID] = [:]

    func register(_ id: UUID, window: @escaping () -> NSWindow?,
                  watched: @escaping () -> (String, String)?, open: @escaping (String, String) -> Bool) {
        windows[id] = WindowRegistration(window: window, watched: watched, open: open)
    }

    func unregister(_ id: UUID) { windows[id] = nil }

    private func key(_ pane: String, context: String) -> String {
        context.isEmpty ? pane : "\(context.utf8.count):\(context)\(pane)"
    }

    private func openDestination(_ context: String, pane: String) {
        guard !context.isEmpty else { onOpenPane(pane); return }
        let ordered = windows.values.sorted { ($0.window()?.isKeyWindow == true ? 0 : 1) < ($1.window()?.isKeyWindow == true ? 0 : 1) }
        // The receiver validates that it still owns this destination and pane.
        for receiver in ordered where receiver.open(context, pane) { break }
    }
    /// Unacknowledged alerts by pane.
    @Published private(set) var attention: [String: HerdrAlertKind] = [:]
    @Published private(set) var toasts: [HerdrToast] = []
    @Published private(set) var settings = HerdrNotificationSettings.load()

    /// wooloo-only preferences, stored in UserDefaults rather than config.toml.
    static let dockBadgeKey = "NotificationDockBadge"
    static let bounceDockKey = "NotificationBounceDock"
    private var showsDockBadge: Bool { UserDefaults.standard.object(forKey: Self.dockBadgeKey) as? Bool ?? true }
    private var bouncesDock: Bool { UserDefaults.standard.object(forKey: Self.bounceDockKey) as? Bool ?? true }

    /// Focuses a pane when a toast or system notification is clicked.
    var onOpenPane: (String) -> Void = { _ in }

    /// System notifications and sounds; tests replace them.
    var notificationStatus: () async -> UNAuthorizationStatus = {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
    var addNotification: (UNNotificationRequest) async throws -> Void = {
        try await UNUserNotificationCenter.current().add($0)
    }
    var play: (NSSound) -> Void = { sound in
        sound.stop()
        sound.play()
    }
    var requestAuthorization: () -> Void = {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }
    /// Whether wooloo is the frontmost app; tests replace it.
    var isAppActive: () -> Bool = { NSApp.isActive }

    private var statuses: [String: AgentState] = [:]
    /// Each agent's last `progress`, so a herdr-core turn that finishes while the previous one
    /// is still unseen (done, then done again) alerts too. TUI progress only rises with a
    /// state change, which already alerts.
    private var progresses: [String: UInt64] = [:]
    /// What each blocked agent asks, as far as it was said since it is blocked: a turn can bring one question right after
    /// another, with no other state between them (#497).
    private var questions: [String: AgentQuestion] = [:]
    private var hasBaseline = false
    /// Questions the person has seen and that still wait: a reconnect's baseline must not mark them again (#497). Kept
    /// through the loss of a destination's connection, and forgotten once the agent stops being blocked.
    /// The agent's `progress` (its turn) and question when the person saw it: a new question, asked while the connection was
    /// down, is marked again. The limit: one within the same turn whose words are not known is not.
    private var seenWaiting: [String: Seen] = [:]
    private struct Seen {
        let progress: UInt64
        let question: AgentQuestion?
    }
    /// The windows that show a herdr-core context, in the order they attached. Each has a store of its own for the one
    /// session, and their snapshots are the same facts a moment apart: only the first one feeds `process`, so a skew
    /// between them gives no double alert and no cleared mark, and the one that detaches does not wipe the others' marks.
    private var feeders: [String: [UUID]] = [:]
    /// The owners of a context whose connection is down (they sent `nil` and have not sent a session since).
    private var disconnected: [String: Set<UUID>] = [:]
    private var sounds: [String: NSSound] = [:]

    override init() {
        super.init()
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
        }
        // The Dock badge toggle lives in UserDefaults; apply it as soon as it changes.
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateDockBadge() }
        }
    }

    /// `requestsAuthorization` is false while setup is on screen, so macOS does not ask about
    /// notifications over it.
    func reloadSettings(requestsAuthorization: Bool = true) {
        settings = HerdrNotificationSettings.load()
        sounds = [:]
        guard requestsAuthorization else { return }
        if settings.delivery == .system || settings.delivery == .terminal { requestAuthorization() }
    }

    /// Clears everything, e.g. when switching sessions.
    func reset() {
        statuses = [:]
        progresses = [:]
        questions = [:]
        hasBaseline = false
        seenWaiting = [:]
        feeders = [:]
        disconnected = [:]
        contextBaselines = []
        contextEpochs = [:]
        statusScopes = [:]
        deliveryGeneration += 1
        attention = [:]
        toasts = []
        updateDockBadge()
    }

    /// Compares agent statuses with the previous snapshot and raises alerts on transitions.
    func process(_ snapshot: HerdrSnapshot?, selectedPaneID: String?, contextID: String = "") {
        process(session: snapshot?.session(backend: .tui(contextID: contextID)), selectedPaneID: selectedPaneID,
                contextID: contextID)
    }

    /// A window starts to show `contextID` (a herdr-core session, whose store each window owns). Idempotent.
    func attach(contextID: String, owner: UUID) {
        guard feeders[contextID]?.contains(owner) != true else { return }
        feeders[contextID, default: []].append(owner)
    }

    /// A window stops showing `contextID`. The next owner takes over feeding; the last one to leave forgets the context
    /// (`forget`), which is what `true` says. When it was the last one connected, those that stay are all down: nobody feeds
    /// until one returns, as when every window loses its connection (`follow`), so the first to return is a silent baseline.
    @discardableResult
    func detach(contextID: String, owner: UUID) -> Bool {
        guard var owners = feeders[contextID], let index = owners.firstIndex(of: owner) else { return false }
        owners.remove(at: index)
        disconnected[contextID]?.remove(owner)
        guard owners.isEmpty else {
            feeders[contextID] = owners
            let down = disconnected[contextID] ?? []
            if owners.allSatisfy({ down.contains($0) }) { dropBaseline(contextID: contextID) }
            return false
        }
        feeders[contextID] = nil
        disconnected[contextID] = nil
        forget(contextID: contextID)
        return true
    }

    /// Nobody follows the context any more: the next session is a baseline and not a change, and an alert still on its way is
    /// not delivered. Unread marks stay.
    private func dropBaseline(contextID: String) {
        contextBaselines.remove(contextID)
        contextEpochs[contextID] = UUID()
    }

    /// Whether a snapshot of `owner` is the one to follow: with several windows on a context, the first feeds (`follow`
    /// puts a window that is up in front of those that are down).
    private func accepts(_ session: WoolooSession?, from owner: UUID?, contextID: String) -> Bool {
        guard let owner, let owners = feeders[contextID], !owners.isEmpty else { return true }
        guard owners.first == owner else { return false }
        return session != nil || owners.count == 1
    }

    private enum Follow { case ignore, reset, process }

    /// Which windows of a context are connected, and what a snapshot (or its loss) of `owner` means.
    /// - A `nil` while another window is still connected changes nothing but the order: if the feeder dropped, the first
    ///   window that is up takes the front, and its next snapshot is compared with the last statuses (a change during the
    ///   gap alerts once). The window that comes back waits its turn.
    /// - A `nil` that leaves every window down is a sole owner's: the baseline goes and the first to return is a silent one.
    /// - A session of a window puts it in front of every window ahead of it that is down.
    private func follow(_ connected: Bool, owner: UUID, contextID: String) -> Follow {
        guard var owners = feeders[contextID], let index = owners.firstIndex(of: owner) else { return .process }
        var down = disconnected[contextID] ?? []
        defer { disconnected[contextID] = down }
        if connected {
            down.remove(owner)
            if index > 0, owners[..<index].allSatisfy({ down.contains($0) }) {
                owners.remove(at: index)
                owners.insert(owner, at: 0)
                feeders[contextID] = owners
            }
            return .process
        }
        down.insert(owner)
        if owners.allSatisfy({ down.contains($0) }) { return .reset }
        if owners.first == owner, let live = owners.first(where: { !down.contains($0) }) {
            owners.removeAll { $0 == live }
            owners.insert(live, at: 0)
            feeders[contextID] = owners
        }
        return .ignore
    }

    /// Compares agent states with the previous session and raises alerts on transitions. `owner` is the window feeding a
    /// context that several windows show (`attach`); the others' snapshots are ignored.
    func process(session: WoolooSession?, selectedPaneID: String?, contextID: String = "", owner: UUID? = nil) {
        // With windows attached, only they are heard, and only the first feeds: a window that detached is no longer followed.
        if let owner, let owners = feeders[contextID], !owners.isEmpty {
            guard owners.contains(owner) else { return }
            switch follow(session != nil, owner: owner, contextID: contextID) {
            case .ignore: return
            case .reset: break
            case .process:
                guard accepts(session, from: owner, contextID: contextID) else { return }
            }
        }
        guard let session else {
            // A disconnected destination retains unread marks; reconnect establishes a baseline.
            if contextID.isEmpty { reset() } else { dropBaseline(contextID: contextID) }
            return
        }
        var next: [String: AgentState] = [:]
        var nextProgress: [String: UInt64] = [:]
        let previousQuestions = questions
        var nextQuestions: [String: AgentQuestion] = [:]
        for agent in session.agents {
            let paneKey = key(agent.paneID, context: contextID)
            next[paneKey] = agent.state
            nextProgress[paneKey] = agent.progress
            // A report that says less than an earlier one leaves what that one said.
            if agent.state.needsYou {
                nextQuestions[paneKey] = agent.question?.filled(from: previousQuestions[paneKey]) ?? previousQuestions[paneKey]
            }
        }
        let previousProgress = progresses
        let scoped = statusScopes[contextID] ?? []
        defer {
            for id in scoped { statuses[id] = nil; progresses[id] = nil; questions[id] = nil }
            questions.merge(nextQuestions) { _, new in new }
            statuses.merge(next) { _, new in new }
            progresses.merge(nextProgress) { _, new in new }
            hasBaseline = true
            contextBaselines.insert(contextID)
            statusScopes[contextID] = Set(next.keys)
            seenWaiting = seenWaiting.filter { pane, _ in
                guard scoped.contains(pane) || next[pane] != nil else { return true }
                return next[pane]?.needsYou == true
            }
            // Drop marks for panes that closed or went back to work.
            let stale = attention.keys.filter { pane in
                guard scoped.contains(pane) || next[pane] != nil else { return false }
                guard let status = next[pane] else { return true }
                return status == .working || (attention[pane] == .request && status != .blocked)
            }
            if !stale.isEmpty {
                for pane in stale { attention[pane] = nil }
                updateDockBadge()
            }
        }
        guard contextID.isEmpty ? hasBaseline : contextBaselines.contains(contextID) else {
            // No alert for what was already there, but a question that waits is not lost either (#497).
            markWaiting(in: session, selectedPaneID: selectedPaneID, contextID: contextID)
            return
        }
        for agent in session.agents {
            let paneKey = key(agent.paneID, context: contextID)
            let status = next[paneKey] ?? .unknown
            guard let previous = statuses[paneKey] else { continue }
            let finishedAnotherTurn = previous == .done && status == .done
                && (nextProgress[paneKey] ?? 0) > (previousProgress[paneKey] ?? .max)
            // Two questions of one turn, or an approval after another: only the words tell them apart. While the mark of the one
            // before is still there the person has not come yet, and a program that keeps changing its words must not go on
            // alerting: so one alert for each visit.
            let asksAnother = attention[paneKey] != .request && previous == .blocked && status == .blocked
                && agent.question?.isKnownToDiffer(from: previousQuestions[paneKey]) == true
            if asksAnother, seenWaiting[paneKey] != nil {
                seenWaiting[paneKey] = isWatching(agent, selectedPaneID: selectedPaneID, contextID: contextID)
                    ? Seen(progress: agent.progress, question: agent.question) : nil
            }
            guard previous != status || finishedAnotherTurn || asksAnother else { continue }
            let kind: HerdrAlertKind
            switch status {
            case .blocked: kind = .request
            case .done: kind = .done
            // Herdr reports idle instead of done when a client was watching the pane.
            case .idle where previous == .working: kind = .done
            default: continue
            }
            raise(kind, agent: agent, session: session, selectedPaneID: selectedPaneID, contextID: contextID)
        }
    }

    /// The first snapshot of a connection: agents that already need the person get the request mark, silently (no sound,
    /// toast or Dock bounce), unless they are the pane being watched. Answering or viewing one clears it as an alert's.
    private func markWaiting(in session: WoolooSession, selectedPaneID: String?, contextID: String) {
        var marked = false
        for agent in session.agents where agent.state.needsYou {
            let paneKey = key(agent.paneID, context: contextID)
            let wasSeen = seenWaiting[paneKey].map {
                $0.progress == agent.progress && agent.question?.isKnownToDiffer(from: $0.question) != true
            } ?? false
            guard attention[paneKey] != .request, !wasSeen,
                  !isWatching(agent, selectedPaneID: selectedPaneID, contextID: contextID) else { continue }
            attention[paneKey] = .request
            marked = true
        }
        if marked { updateDockBadge() }
    }

    /// Whether this agent's pane is in view in the active app, so what happens to it needs no mark.
    private func isWatching(_ agent: WoolooAgent, selectedPaneID: String?, contextID: String) -> Bool {
        let registeredWatch = windows.values.contains { registration in
            guard let watched = registration.watched() else { return false }
            return watched.0 == contextID && watched.1 == agent.paneID
        }
        return isAppActive() && (registeredWatch || (contextID.isEmpty && agent.paneID == selectedPaneID))
    }

    /// The user is looking at this pane, so its alert has been seen.
    func acknowledge(paneID: String?, contextID: String = "") {
        guard let paneID, isAppActive() else { return }
        let id = key(paneID, context: contextID)
        guard let kind = attention[id] else { return }
        if kind == .request { seenWaiting[id] = Seen(progress: progresses[id] ?? 0, question: questions[id]) }
        attention[id] = nil
        updateDockBadge()
    }

    func dismiss(_ toast: HerdrToast) {
        toasts.removeAll { $0.id == toast.id }
    }

    func open(_ toast: HerdrToast) {
        dismiss(toast)
        openDestination(toast.contextID, pane: toast.paneID)
    }

    func forget(contextID: String) {
        let scoped = statusScopes.removeValue(forKey: contextID) ?? []
        for id in scoped { statuses[id] = nil; progresses[id] = nil; questions[id] = nil; attention[id] = nil; seenWaiting[id] = nil }
        contextBaselines.remove(contextID)
        contextEpochs[contextID] = UUID()
        toasts.removeAll { $0.contextID == contextID }
        updateDockBadge()
    }

    func attention(for paneID: String, contextID: String) -> HerdrAlertKind? {
        attention[key(paneID, context: contextID)]
    }

    func attentionCount(inWorkspace workspaceID: String, snapshot: HerdrSnapshot?, contextID: String = "") -> (requests: Int, done: Int) {
        let panes = Set(snapshot?.panes.filter { $0.workspaceID == workspaceID }.map { key($0.paneID, context: contextID) } ?? [])
        return count(attention.filter { panes.contains($0.key) })
    }

    func attentionCount(inTab tabID: String, snapshot: HerdrSnapshot?, contextID: String = "") -> (requests: Int, done: Int) {
        let panes = Set(snapshot?.panes.filter { $0.tabID == tabID }.map { key($0.paneID, context: contextID) } ?? [])
        return count(attention.filter { panes.contains($0.key) })
    }

    func attentionCount(inWorkspace workspaceID: String, session: WoolooSession?, contextID: String = "") -> (requests: Int, done: Int) {
        let panes = Set(session?.panes.filter { $0.spaceID == workspaceID }.map { key($0.id, context: contextID) } ?? [])
        return count(attention.filter { panes.contains($0.key) })
    }

    func attentionCount(inTab tabID: String, session: WoolooSession?, contextID: String = "") -> (requests: Int, done: Int) {
        let panes = Set(session?.panes(in: tabID).map { key($0.id, context: contextID) } ?? [])
        return count(attention.filter { panes.contains($0.key) })
    }

    private func count(_ marks: [String: HerdrAlertKind]) -> (requests: Int, done: Int) {
        (marks.values.filter { $0 == .request }.count, marks.values.filter { $0 == .done }.count)
    }

    private func raise(_ kind: HerdrAlertKind, agent: WoolooAgent, session: WoolooSession,
                       selectedPaneID: String?, contextID: String) {
        HangWatchdog.shared.record("alert raised kind=\(kind) pane=\(agent.paneID) context=\(contextID)")
        // Herdr's terminal UI shows one workspace at a time, so it sounds only for background
        // workspaces. wooloo shows one pane, so any pane out of view counts as background.
        let isWatched = isWatching(agent, selectedPaneID: selectedPaneID, contextID: contextID)
        let paneKey = key(agent.paneID, context: contextID)
        if !isWatched {
            attention[paneKey] = kind
            updateDockBadge()
            if settings.playsSound(for: agent.kind) { playSound(kind) }
        }
        if kind == .request, !isAppActive(), bouncesDock {
            NSApp.requestUserAttention(.informationalRequest)
        }
        guard !isWatched, settings.delivery != .off else { return }

        let workspace = session.spaces.first { $0.id == agent.spaceID }?.label
        let tab = session.tabs.first { $0.id == agent.tabID }?.label
        let toast = HerdrToast(kind: kind, paneID: agent.paneID,
                               title: kind == .done ? "\(agent.name) finished" : "\(agent.name) needs input",
                               body: [workspace, tab.map { "Tab \($0)" }].compactMap { $0 }.joined(separator: " · "), contextID: contextID)
        let delay = settings.delaySeconds
        let generation = deliveryGeneration
        let contextEpoch = contextEpochs[contextID]
        Task {
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000) }
            // Skip alerts the user already handled during the delay.
            guard generation == deliveryGeneration, contextEpochs[contextID] == contextEpoch, attention[paneKey] == kind else { return }
            deliver(toast)
        }
    }

    private func deliver(_ toast: HerdrToast) {
        HangWatchdog.shared.record("alert deliver id=\(toast.id) pane=\(toast.paneID) delivery=\(settings.delivery)")
        switch settings.delivery {
        case .off: return
        case .herdr: showToast(toast)
        case .system, .terminal:
            // wooloo has no outer terminal, so terminal delivery goes to the OS as well.
            guard Bundle.main.bundleIdentifier != nil else { showToast(toast); return }
            let content = UNMutableNotificationContent()
            content.title = toast.title
            content.body = toast.body
            content.userInfo = ["paneID": toast.paneID, "contextID": toast.contextID]
            let request = UNNotificationRequest(identifier: toast.id.uuidString, content: content, trigger: nil)
            let generation = deliveryGeneration
            let epoch = contextEpochs[toast.contextID]
            Task {
                // Without permission macOS drops the alert silently, so show it in the app instead.
                let status = await notificationStatus()
                guard generation == deliveryGeneration, contextEpochs[toast.contextID] == epoch,
                      attention[key(toast.paneID, context: toast.contextID)] == toast.kind else { return }
                guard status == .authorized || status == .provisional else { showToast(toast); return }
                do {
                    try await addNotification(request)
                    HangWatchdog.shared.record("alert submitted id=\(toast.id)")
                } catch {
                    HangWatchdog.shared.record("alert submission failed id=\(toast.id)")
                    showToast(toast)
                }
            }
        }
    }

    private func showToast(_ toast: HerdrToast) {
        toasts.removeAll { $0.paneID == toast.paneID && $0.contextID == toast.contextID }
        toasts.append(toast)
        if toasts.count > 4 { toasts.removeFirst(toasts.count - 4) }
        Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            dismiss(toast)
        }
    }

    private func playSound(_ kind: HerdrAlertKind) {
        let key = kind.rawValue
        if sounds[key] == nil {
            sounds[key] = settings.soundURL(for: kind).flatMap { NSSound(contentsOf: $0, byReference: true) }
                ?? NSSound(named: kind == .done ? "Glass" : "Ping")
        }
        guard let sound = sounds[key] else { return }
        play(sound)
    }

    private func updateDockBadge() {
        let count = attention.count
        NSApp.dockTile.badgeLabel = showsDockBadge && count > 0 ? String(count) : nil
    }

    func refreshDockBadge() { updateDockBadge() }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        openNotification(userInfo: response.notification.request.content.userInfo,
                         completionHandler: completionHandler)
    }

    /// Opens the pane named in a clicked notification's userInfo, then reports back to macOS.
    nonisolated func openNotification(userInfo: [AnyHashable: Any],
                                      completionHandler: @escaping () -> Void) {
        let paneID = userInfo["paneID"] as? String
        let contextID = userInfo["contextID"] as? String ?? ""
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
            if let paneID { self.openDestination(contextID, pane: paneID) }
            completionHandler()
        }
    }

    /// Brings wooloo forward on the pane a clicked system notification is about.
    func openNotification(paneID: String?) {
        NSApp.activate(ignoringOtherApps: true)
        if let paneID { onOpenPane(paneID) }
    }
}

/// In-app toasts for `delivery = "herdr"`, stacked in Herdr's configured corner.
struct HerdrToastStack: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    @ObservedObject var notifier: HerdrNotifier

    private var alignment: Alignment {
        switch notifier.settings.toastPosition {
        case "top-left": return .topLeading
        case "top-right": return .topTrailing
        case "bottom-left": return .bottomLeading
        default: return .bottomTrailing
        }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(notifier.toasts) { toast in
                Button { notifier.open(toast) } label: {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: toast.kind.icon)
                            .font(.system(size: typography.heading))
                            .foregroundStyle(toast.kind == .request ? theme.warning : theme.success)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(toast.title).font(.system(size: typography.emphasis, weight: .semibold)).lineLimit(1)
                            if !toast.body.isEmpty {
                                Text(toast.body).font(.system(size: typography.body)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        Button { notifier.dismiss(toast) } label: {
                            Image(systemName: "xmark").font(.system(size: typography.caption, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Dismiss")
                        .accessibilityLabel("Dismiss \(toast.title)")
                    }
                    .padding(10)
                    .frame(width: 280, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.12)))
                    .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open this pane")
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .animation(.easeOut(duration: 0.2), value: notifier.toasts)
    }
}

/// A small count badge for sidebar and tab rows.
struct HerdrAttentionBadge: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let requests: Int
    let done: Int

    var body: some View {
        HStack(spacing: 3) {
            // The hues of the agent dots: the same states, the same colors.
            if requests > 0 { mark(requests, icon: "bell.fill", color: theme.agentStateColor(.blocked)) }
            if done > 0 { mark(done, icon: "checkmark", color: theme.agentStateColor(.done)) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spokenCounts(requests: requests, done: done))
        .accessibilityHidden(requests == 0 && done == 0)
    }

    /// "2 requests, 1 finished", for VoiceOver.
    static func spokenCounts(requests: Int, done: Int) -> String {
        [requests > 0 ? "\(requests) \(requests == 1 ? "request" : "requests")" : nil,
         done > 0 ? "\(done) finished" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private func mark(_ count: Int, icon: String, color: Color) -> some View {
        HStack(spacing: 2) {
            Image(systemName: icon)
                .font(.system(size: typography.tiny, weight: .semibold))
                .foregroundStyle(color)
            if count > 1 {
                Text("\(count)")
                    .font(.system(size: typography.caption, weight: .semibold))
                    .foregroundStyle(theme.text)
            }
        }
        .frame(minHeight: typography.metric(14))
    }
}

/// wooloo's macOS notification permission: shows the current state and lets the user
/// request it, open System Settings, or send a test notification.
struct NotificationPermissionView: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    @State private var status: UNAuthorizationStatus?
    @State private var testResult: String?

    private var settingsURL: URL? {
        let id = Bundle.main.bundleIdentifier ?? ""
        return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: statusIcon)
                    .foregroundStyle(statusColor)
                Text(statusText)
                    .font(.system(size: typography.emphasis, weight: .medium))
                Spacer()
                switch status {
                case .notDetermined?:
                    Button("Request Permission") { request() }
                        .buttonStyle(.borderedProminent)
                case .denied?:
                    Button("Open System Settings") { settingsURL.map { _ = NSWorkspace.shared.open($0) } }
                default:
                    EmptyView()
                }
                Button("Send Test") { sendTest() }
                    .disabled(!isAllowed)
                    .help("Post a sample notification")
            }
            Text(statusDetail)
                .font(.system(size: typography.secondary))
                .foregroundStyle(theme.subtext)
                .fixedSize(horizontal: false, vertical: true)
            if let testResult {
                Text(testResult).font(.system(size: typography.secondary)).foregroundStyle(.secondary)
            }
        }
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private var isAllowed: Bool { status == .authorized || status == .provisional }

    private var statusText: String {
        switch status {
        case .authorized?, .provisional?: return "Notifications allowed"
        case .denied?: return "Notifications blocked"
        case .notDetermined?: return "Permission not requested"
        default: return "Checking permission…"
        }
    }

    private var statusDetail: String {
        switch status {
        case .denied?:
            return "macOS blocks wooloo's notifications. Allow them in System Settings > Notifications > wooloo. Until then, alerts appear inside wooloo."
        case .notDetermined?:
            return "macOS asks once. Until wooloo is allowed, System delivery falls back to pop-ups inside wooloo."
        case .authorized?, .provisional?:
            return "Banner style and sounds for wooloo are managed in System Settings > Notifications."
        default:
            return ""
        }
    }

    private var statusIcon: String {
        switch status {
        case .authorized?, .provisional?: return "checkmark.circle.fill"
        case .denied?: return "xmark.octagon.fill"
        default: return "questionmark.circle"
        }
    }

    private var statusColor: Color {
        switch status {
        case .authorized?, .provisional?: return theme.success
        case .denied?: return theme.warning
        default: return .secondary
        }
    }

    private func refresh() async {
        guard Bundle.main.bundleIdentifier != nil else { return }
        status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func request() {
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            await refresh()
        }
    }

    private func sendTest() {
        let content = UNMutableNotificationContent()
        content.title = "wooloo notifications work"
        content.body = "Agents that finish or need input will appear like this."
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task {
            do {
                try await UNUserNotificationCenter.current().add(request)
                testResult = "Test notification sent."
            } catch {
                testResult = "macOS rejected the notification: \(error.localizedDescription)"
            }
        }
    }
}
