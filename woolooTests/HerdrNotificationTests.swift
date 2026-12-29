import AppKit
import UserNotifications
import XCTest
@testable import wooloo

/// Points `HERDR_CONFIG_PATH` at a temporary config.toml and silences alert sounds.
final class TemporaryHerdrConfig {
    let directory: String
    var path: String { directory + "/config.toml" }
    private let saved: [String: String?]

    init(_ text: String = "", name: String = UUID().uuidString) throws {
        directory = "/private/tmp/wooloo-tests/" + name
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let keys = ["HERDR_CONFIG_PATH", "HERDR_DISABLE_SOUND"]
        saved = keys.reduce(into: [:]) { $0.updateValue(ProcessInfo.processInfo.environment[$1], forKey: $1) }
        setenv("HERDR_CONFIG_PATH", path, 1)
        setenv("HERDR_DISABLE_SOUND", "1", 1)
        try write(text)
    }

    func write(_ text: String) throws {
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    func restore() {
        for (key, value) in saved {
            if let value { setenv(key, value, 1) } else { unsetenv(key) }
        }
        try? FileManager.default.removeItem(atPath: directory)
    }
}

/// Herdr's `[ui.sound]` and `[ui.toast]` settings.
final class HerdrNotificationSettingsTests: XCTestCase {
    private var config: TemporaryHerdrConfig!

    override func setUpWithError() throws { config = try TemporaryHerdrConfig() }
    override func tearDown() { config.restore() }

    func testDefaultsWithoutConfig() {
        let settings = HerdrNotificationSettings.load()
        XCTAssertTrue(settings.soundEnabled)
        XCTAssertEqual(settings.delivery, HerdrNotificationSettings.defaultDelivery)
        XCTAssertEqual(settings.delaySeconds, 1)
        XCTAssertEqual(settings.toastPosition, "bottom-right")
        XCTAssertTrue(settings.agentSounds.isEmpty)
    }

    func testReadsEverySetting() throws {
        try config.write("""
        [ui.sound]
        enabled = false
        path = "~/sounds/any.aiff"
        done_path = "/System/Library/Sounds/Glass.aiff"
        request_path = "request.aiff"

        [ui.sound.agents]
        claude = "on"
        codex = "off"

        [ui.toast]
        delivery = "herdr"
        delay_seconds = -3

        [ui.toast.herdr]
        position = "top-left"
        """)
        let settings = HerdrNotificationSettings.load()
        XCTAssertFalse(settings.soundEnabled)
        XCTAssertEqual(settings.agentSounds, ["claude": "on", "codex": "off"])
        XCTAssertEqual(settings.delivery, .herdr)
        XCTAssertEqual(settings.delaySeconds, 0, "Negative delays are clamped")
        XCTAssertEqual(settings.toastPosition, "top-left")

        XCTAssertEqual(settings.soundURL(for: .done)?.path, "/System/Library/Sounds/Glass.aiff")
        // Relative paths are relative to config.toml's folder.
        let request = try XCTUnwrap(settings.soundURL(for: .request))
        XCTAssertEqual(request.lastPathComponent, "request.aiff")
        XCTAssertEqual(request.deletingLastPathComponent().resolvingSymlinksInPath().path,
                       URL(fileURLWithPath: config.directory).resolvingSymlinksInPath().path)
        var general = settings
        general.donePath = ""
        XCTAssertEqual(general.soundURL(for: .done)?.path, NSString("~/sounds/any.aiff").expandingTildeInPath)
    }

    func testUnknownDeliveryFallsBackToTheDefault() throws {
        try config.write("[ui.toast]\ndelivery = \"carrier-pigeon\"\n")
        XCTAssertEqual(HerdrNotificationSettings.load().delivery, HerdrNotificationSettings.defaultDelivery)
    }

    func testPerAgentSoundOverrides() {
        unsetenv("HERDR_DISABLE_SOUND")
        var settings = HerdrNotificationSettings()
        settings.agentSounds = ["codex": "off", "droid": "on"]
        XCTAssertTrue(settings.playsSound(for: "Claude"))
        XCTAssertFalse(settings.playsSound(for: "codex"))
        XCTAssertTrue(settings.playsSound(for: "droid"), "An override unmutes an agent Herdr mutes by default")
        settings.agentSounds = [:]
        XCTAssertFalse(settings.playsSound(for: "droid"))
        settings.soundEnabled = false
        XCTAssertFalse(settings.playsSound(for: "claude"))
        settings.agentSounds = ["claude": "on"]
        XCTAssertTrue(settings.playsSound(for: "claude"))

        setenv("HERDR_DISABLE_SOUND", "1", 1)
        XCTAssertFalse(settings.playsSound(for: "claude"))
    }

    /// Core reports the app a program names, and Claude Code names itself "claude-code".
    func testSoundOverridesApplyToTheNamesCoreReports() {
        unsetenv("HERDR_DISABLE_SOUND")
        var settings = HerdrNotificationSettings()
        settings.agentSounds = ["claude": "off", "codex": "off", "my-agent": "off"]
        XCTAssertFalse(settings.playsSound(for: "claude-code"))
        XCTAssertFalse(settings.playsSound(for: "Claude Code"))
        XCTAssertFalse(settings.playsSound(for: "codex-cli"))
        XCTAssertFalse(settings.playsSound(for: "my-agent"), "An unknown name still matches exactly")
        XCTAssertTrue(settings.playsSound(for: "my-agent-2"))
        XCTAssertTrue(settings.playsSound(for: "gemini"))
        settings.agentSounds = ["claude": "on"]
        settings.soundEnabled = false
        XCTAssertTrue(settings.playsSound(for: "claude-code"))
        XCTAssertFalse(settings.playsSound(for: nil))
        XCTAssertEqual(AgentProvider.canonicalKind("Antigravity"), "antigravity")
        XCTAssertEqual(AgentProvider.canonicalKind("/bin/Claude"), "claude")
    }
}

/// `HerdrNotifier` turns agent status changes into attention marks and toasts.
@MainActor
final class HerdrNotifierTests: XCTestCase {
    private var config: TemporaryHerdrConfig!

    override func setUpWithError() throws {
        config = try TemporaryHerdrConfig("[ui.toast]\ndelivery = \"herdr\"\ndelay_seconds = 0\n")
    }

    override func tearDown() {
        config.restore()
    }

    private func snapshot(_ statuses: [String: String], seq: UInt64? = nil) throws -> HerdrSnapshot {
        let panes = statuses.keys.sorted()
        let object: [String: Any] = [
            "workspaces": [["workspace_id": "w1", "label": "project"], ["workspace_id": "w2", "label": "other"]],
            "tabs": [["tab_id": "w1:t1", "workspace_id": "w1", "label": "1"], ["tab_id": "w2:t1", "workspace_id": "w2", "label": "1"]],
            "panes": panes.map { ["pane_id": $0, "workspace_id": String($0.prefix(2)), "tab_id": String($0.prefix(2)) + ":t1"] },
            "agents": panes.map { pane -> [String: Any] in
                var agent: [String: Any] = ["pane_id": pane, "workspace_id": String(pane.prefix(2)),
                                            "tab_id": String(pane.prefix(2)) + ":t1", "agent": "claude",
                                            "display_agent": "Claude", "agent_status": statuses[pane]!]
                if let seq { agent["state_change_seq"] = seq }
                return agent
            },
            "layouts": []
        ]
        return try JSONDecoder().decode(HerdrSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
    }

    /// What would sound, so that "silent" is an assertion that can fail: toasts are delivered in a task, which the test
    /// lets run (`settle`) before it looks.
    private final class Sounds { var played = 0 }

    private func listen(to notifier: HerdrNotifier) -> Sounds {
        unsetenv("HERDR_DISABLE_SOUND")
        let sounds = Sounds()
        notifier.play = { _ in sounds.played += 1 }
        return sounds
    }

    private func settle() async { try? await Task.sleep(nanoseconds: 80_000_000) }

    func testTransitionsRaiseAlertsAfterTheFirstSnapshot() async throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        let sounds = listen(to: notifier)
        notifier.isAppActive = { false }
        // The first snapshot is only a baseline: agents already blocked do not alert again, but they are marked (#497).
        notifier.process(try snapshot(["w1:p1": "working", "w1:p2": "working", "w1:p3": "blocked"]), selectedPaneID: nil)
        await settle()
        XCTAssertEqual(notifier.attention, ["w1:p3": .request])
        XCTAssertTrue(notifier.toasts.isEmpty, "the mark of the baseline is silent")
        XCTAssertEqual(sounds.played, 0)

        notifier.process(try snapshot(["w1:p1": "blocked", "w1:p2": "done", "w1:p3": "blocked"]), selectedPaneID: nil)
        XCTAssertEqual(notifier.attention, ["w1:p1": .request, "w1:p2": .done, "w1:p3": .request])
        XCTAssertEqual(notifier.attentionCount(inWorkspace: "w1", snapshot: try snapshot(["w1:p1": "blocked", "w1:p2": "done"])).requests, 1)
        await waitUntil { notifier.toasts.count == 2 }
        XCTAssertEqual(sounds.played, 2, "the two transitions alert, the baseline did not")
    }

    /// A question that waits while wooloo connects is marked, silently, and the mark ends as an alert's does (#497).
    func testAQuestionThatWasWaitingOnConnectIsMarkedWithoutAnAlert() async throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        let sounds = listen(to: notifier)
        notifier.isAppActive = { false }
        notifier.process(try snapshot(["w1:p1": "blocked", "w2:p1": "working"]), selectedPaneID: nil)
        await settle()
        XCTAssertEqual(notifier.attention, ["w1:p1": .request])
        XCTAssertTrue(notifier.toasts.isEmpty)
        XCTAssertEqual(sounds.played, 0)
        // Still blocked: no second mark, no alert.
        notifier.process(try snapshot(["w1:p1": "blocked", "w2:p1": "working"]), selectedPaneID: nil)
        await settle()
        XCTAssertEqual(notifier.attention, ["w1:p1": .request])
        XCTAssertTrue(notifier.toasts.isEmpty)
        XCTAssertEqual(sounds.played, 0)
        // Answered: the mark goes.
        notifier.process(try snapshot(["w1:p1": "working", "w2:p1": "working"]), selectedPaneID: nil)
        XCTAssertTrue(notifier.attention.isEmpty)
        // Asked again: an alert as usual.
        notifier.process(try snapshot(["w1:p1": "blocked", "w2:p1": "working"]), selectedPaneID: nil)
        XCTAssertEqual(notifier.attention, ["w1:p1": .request])
        await waitUntil { notifier.toasts.count == 1 }
        XCTAssertEqual(sounds.played, 1, "the question asked again does alert")
    }

    func testTheBaselineMarksNothingForThePaneBeingWatched() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        notifier.isAppActive = { true }
        notifier.process(try snapshot(["w1:p1": "blocked", "w1:p2": "blocked"]), selectedPaneID: "w1:p1")
        XCTAssertEqual(notifier.attention, ["w1:p2": .request], "the watched pane's question is in view")
    }

    /// A `done` mark the person never saw does not hide the question that came after it.
    func testTheBaselineMarkReplacesAStaleDone() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        notifier.isAppActive = { false }
        notifier.process(try snapshot(["w1:p1": "working"]), selectedPaneID: nil, contextID: "remote")
        notifier.process(try snapshot(["w1:p1": "done"]), selectedPaneID: nil, contextID: "remote")
        XCTAssertEqual(notifier.attention.values.first, .done)
        notifier.process(nil, selectedPaneID: nil, contextID: "remote")
        notifier.process(try snapshot(["w1:p1": "blocked"]), selectedPaneID: nil, contextID: "remote")
        XCTAssertEqual(notifier.attention.count, 1)
        XCTAssertEqual(notifier.attention.values.first, .request, "the question wins over the stale finished mark")
    }

    func testAReconnectMarksTheQuestionThatWaitedMeanwhile() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        notifier.isAppActive = { false }
        notifier.process(try snapshot(["w1:p1": "working"]), selectedPaneID: nil, contextID: "remote")
        notifier.process(nil, selectedPaneID: nil, contextID: "remote")
        notifier.process(try snapshot(["w1:p1": "blocked"]), selectedPaneID: nil, contextID: "remote")
        let blocked = try snapshot(["w1:p1": "blocked"])
        XCTAssertEqual(notifier.attentionCount(inWorkspace: "w1", snapshot: blocked, contextID: "remote").requests, 1,
                       "marked on the new baseline")
        notifier.isAppActive = { true }
        notifier.acknowledge(paneID: "w1:p1", contextID: "remote")
        XCTAssertTrue(notifier.attention.isEmpty, "viewing it clears the mark")
    }

    /// What the person has seen is not marked again by the next connection, until the agent stops being blocked.
    func testAReconnectDoesNotMarkAgainAQuestionThePersonSaw() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        notifier.isAppActive = { false }
        notifier.process(try snapshot(["w1:p1": "blocked"]), selectedPaneID: nil, contextID: "remote")
        XCTAssertEqual(notifier.attention.count, 1)
        notifier.isAppActive = { true }
        notifier.acknowledge(paneID: "w1:p1", contextID: "remote")
        XCTAssertTrue(notifier.attention.isEmpty)
        notifier.isAppActive = { false }
        for _ in 0..<2 {
            notifier.process(nil, selectedPaneID: nil, contextID: "remote")
            notifier.process(try snapshot(["w1:p1": "blocked"]), selectedPaneID: nil, contextID: "remote")
            XCTAssertTrue(notifier.attention.isEmpty, "still the question that was seen")
        }
        // Answered, then asked again: a new question, marked as usual.
        notifier.process(try snapshot(["w1:p1": "working"]), selectedPaneID: nil, contextID: "remote")
        notifier.process(try snapshot(["w1:p1": "blocked"]), selectedPaneID: nil, contextID: "remote")
        XCTAssertEqual(notifier.attention.count, 1)
        // And a pane that closed while the question was seen is forgotten too.
        notifier.isAppActive = { true }
        notifier.acknowledge(paneID: "w1:p1", contextID: "remote")
        notifier.process(try snapshot(["w2:p1": "working"]), selectedPaneID: nil, contextID: "remote")
        notifier.isAppActive = { false }
        notifier.process(nil, selectedPaneID: nil, contextID: "remote")
        notifier.process(try snapshot(["w1:p1": "blocked"]), selectedPaneID: nil, contextID: "remote")
        XCTAssertEqual(notifier.attention.count, 1, "a pane that came back is a new question")
    }

    /// A new question in a new turn, asked while the connection was down, is marked again; the same turn is the same question.
    func testAReconnectMarksANewQuestionOfANewTurnButNotTheSameOne() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        notifier.isAppActive = { false }
        notifier.process(try snapshot(["w1:p1": "blocked"], seq: 4), selectedPaneID: nil, contextID: "remote")
        notifier.isAppActive = { true }
        notifier.acknowledge(paneID: "w1:p1", contextID: "remote")
        notifier.isAppActive = { false }
        notifier.process(nil, selectedPaneID: nil, contextID: "remote")
        notifier.process(try snapshot(["w1:p1": "blocked"], seq: 4), selectedPaneID: nil, contextID: "remote")
        XCTAssertTrue(notifier.attention.isEmpty, "the same turn: the question the person saw")
        notifier.process(nil, selectedPaneID: nil, contextID: "remote")
        notifier.process(try snapshot(["w1:p1": "blocked"], seq: 6), selectedPaneID: nil, contextID: "remote")
        XCTAssertEqual(notifier.attention.count, 1, "a later turn asked again while the connection was down")
    }

    // MARK: One question after another (#497)

    /// A herdr-core session with one agent, as `CoreSessionBackend` builds it.
    private func coreSession(_ state: String, kind: String? = nil, msg: String? = nil, turn: UInt64 = 1) -> WoolooSession {
        let structure = CoreStructure(spaces: [.init(id: "s1", name: "api", folder: "/", tabs: [.init(id: "a", name: nil, root: .terminal("t1"))])])
        let terminal = CoreTerminal(address: "t1", argv: ["claude"], cwd: "/",
                                    status: CoreStatus(state: state, app: "claude-code", msg: msg, title: nil, kind: kind), turn: turn)
        return CoreSessionBackend.snapshot(of: structure, terminals: [terminal], core: nil)
            .session(backend: .core(coreID: "core", session: "s"), capabilities: CoreSessionBackend.capabilities)
    }

    /// Two questions sent in one turn: the core goes from blocked to blocked, and only the words change.
    func testAnotherQuestionOfTheSameTurnAlertsAgain() async throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        let sounds = listen(to: notifier)
        notifier.isAppActive = { false }
        let tea = coreSession("blocked", kind: "question", msg: "answer: Tea or coffee? (Tea · Coffee)")
        let cat = coreSession("blocked", kind: "question", msg: "answer: Cat or dog? (Cat · Dog)")
        notifier.process(session: coreSession("working"), selectedPaneID: nil, contextID: core)
        notifier.process(session: tea, selectedPaneID: nil, contextID: core)
        XCTAssertEqual(sounds.played, 1)
        for _ in 0..<3 { notifier.process(session: tea, selectedPaneID: nil, contextID: core) }
        XCTAssertEqual(sounds.played, 1, "the same question, reported again")
        look(notifier)
        notifier.process(session: cat, selectedPaneID: nil, contextID: core)
        XCTAssertEqual(sounds.played, 2, "another question")
        // The same words as a permission are another wait too.
        look(notifier)
        notifier.process(session: coreSession("blocked", kind: "permission", msg: "answer: Cat or dog? (Cat · Dog)"), selectedPaneID: nil, contextID: core)
        XCTAssertEqual(sounds.played, 3)
        XCTAssertEqual(notifier.attention(for: "t1", contextID: core), .request)
    }

    /// The person comes to the pane and leaves again.
    private func look(_ notifier: HerdrNotifier) {
        notifier.isAppActive = { true }
        notifier.acknowledge(paneID: "t1", contextID: core)
        notifier.isAppActive = { false }
    }

    /// A program may rewrite its message while it waits ("asks again in 10 s"): one alert for each visit, not one each time.
    func testAProgramThatKeepsChangingItsWordsAlertsOnceForEachVisit() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        let sounds = listen(to: notifier)
        notifier.isAppActive = { false }
        notifier.process(session: coreSession("working"), selectedPaneID: nil, contextID: core)
        for left in (0..<10).reversed() {
            notifier.process(session: coreSession("blocked", kind: "question", msg: "Continue? \(left) s"), selectedPaneID: nil, contextID: core)
        }
        XCTAssertEqual(sounds.played, 1)
        XCTAssertEqual(notifier.attention(for: "t1", contextID: core), .request)
        look(notifier)
        for left in 20..<30 {
            notifier.process(session: coreSession("blocked", kind: "question", msg: "Continue? \(left) s"), selectedPaneID: nil, contextID: core)
        }
        XCTAssertEqual(sounds.played, 2)
    }

    /// What is not known proves no other question: a report without words, and the same words after it.
    func testAReportWithLessDetailIsNotAnotherQuestion() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        let sounds = listen(to: notifier)
        notifier.isAppActive = { false }
        notifier.process(session: coreSession("working"), selectedPaneID: nil, contextID: core)
        let asked = coreSession("blocked", kind: "question", msg: "answer: Tea or coffee?")
        for session in [asked, coreSession("blocked"), asked, coreSession("blocked", kind: "question"), asked] {
            notifier.process(session: session, selectedPaneID: nil, contextID: core)
        }
        XCTAssertEqual(sounds.played, 1)
        // The words of the first are remembered through the report without them.
        look(notifier)
        notifier.process(session: coreSession("blocked"), selectedPaneID: nil, contextID: core)
        notifier.process(session: coreSession("blocked", kind: "question", msg: "answer: Cat or dog?"), selectedPaneID: nil, contextID: core)
        XCTAssertEqual(sounds.played, 2)
    }

    /// A reconnection never sounds; it marks a question only when it is known not to be the one the person saw.
    func testAReconnectionTellsTheSeenQuestionFromAnotherOfTheSameTurn() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        let sounds = listen(to: notifier)
        let tea = coreSession("blocked", kind: "question", msg: "answer: Tea or coffee?")
        notifier.isAppActive = { false }
        notifier.process(session: coreSession("working"), selectedPaneID: nil, contextID: core)
        notifier.process(session: tea, selectedPaneID: nil, contextID: core)
        notifier.isAppActive = { true }
        notifier.acknowledge(paneID: "t1", contextID: core)
        notifier.isAppActive = { false }
        notifier.process(session: nil, selectedPaneID: nil, contextID: core)
        notifier.process(session: tea, selectedPaneID: nil, contextID: core)
        XCTAssertNil(notifier.attention(for: "t1", contextID: core), "the question the person saw")
        notifier.process(session: nil, selectedPaneID: nil, contextID: core)
        notifier.process(session: coreSession("blocked", kind: "question", msg: "answer: Cat or dog?"), selectedPaneID: nil, contextID: core)
        XCTAssertEqual(notifier.attention(for: "t1", contextID: core), .request)
        XCTAssertEqual(sounds.played, 1, "a baseline is silent")
    }

    // MARK: Windows on one herdr-core session

    private let core = "core:s"

    /// Each window has a store of its own for the one session: marks belong to the context, not to the window.
    func testDetachingOneWindowKeepsTheMarksOfTheOthers() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        notifier.isAppActive = { false }
        let (a, b) = (UUID(), UUID())
        notifier.attach(contextID: core, owner: a)
        notifier.attach(contextID: core, owner: b)
        notifier.attach(contextID: core, owner: b)
        notifier.process(session: try snapshot(["w1:p1": "working", "w1:p2": "working"]).session(backend: .tui(contextID: core)),
                         selectedPaneID: nil, contextID: core, owner: a)
        notifier.process(session: try snapshot(["w1:p1": "done", "w1:p2": "blocked"]).session(backend: .tui(contextID: core)),
                         selectedPaneID: nil, contextID: core, owner: a)
        XCTAssertEqual(notifier.attention.count, 2)
        XCTAssertFalse(notifier.detach(contextID: core, owner: b), "the first still shows the context")
        XCTAssertEqual(notifier.attention.count, 2, "the marks stay")
        XCTAssertFalse(notifier.detach(contextID: core, owner: b), "not attached any more")
        XCTAssertTrue(notifier.detach(contextID: core, owner: a), "the last one forgets the context")
        XCTAssertTrue(notifier.attention.isEmpty)
    }

    func testOnlyTheFirstWindowFeedsAContextAndTheNextTakesOver() async throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        let sounds = listen(to: notifier)
        notifier.isAppActive = { false }
        let (a, b) = (UUID(), UUID())
        notifier.attach(contextID: core, owner: a)
        notifier.attach(contextID: core, owner: b)
        func feed(_ statuses: [String: String]?, as owner: UUID) throws {
            notifier.process(session: try statuses.map { try snapshot($0).session(backend: .tui(contextID: core)) },
                             selectedPaneID: nil, contextID: core, owner: owner)
        }
        try feed(["w1:p1": "working"], as: a)
        // The second window's store lags: a skew that would otherwise clear and repeat the question.
        try feed(["w1:p1": "blocked"], as: a)
        try feed(["w1:p1": "working"], as: b)
        try feed(["w1:p1": "blocked"], as: b)
        await waitUntil { notifier.toasts.count == 1 }
        XCTAssertEqual(notifier.attention.count, 1, "the second window's snapshots are ignored")
        XCTAssertEqual(sounds.played, 1, "one alert, not two")
        // A lost connection of the feeder does not reset what the other window still shows.
        try feed(nil, as: a)
        try feed(["w1:p1": "blocked"], as: a)
        XCTAssertEqual(notifier.attention.count, 1)
        await settle()
        XCTAssertEqual(sounds.played, 1)
        try feed(nil, as: a)
        XCTAssertEqual(notifier.attention.count, 1, "the context keeps its marks")

        XCTAssertFalse(notifier.detach(contextID: core, owner: a))
        try feed(["w1:p1": "working"], as: a)
        XCTAssertEqual(notifier.attention.count, 1, "a window that detached is no longer followed")
        try feed(["w1:p1": "working"], as: b)
        XCTAssertTrue(notifier.attention.isEmpty, "the second window feeds now")
        try feed(["w1:p1": "blocked"], as: b)
        await waitUntil { sounds.played == 2 }
        XCTAssertEqual(notifier.attention.count, 1)
    }

    /// A feeder whose connection drops must not freeze the context for the windows that are still connected.
    func testTheNextWindowFeedsWhenTheFeederLosesItsConnection() async throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        let sounds = listen(to: notifier)
        notifier.isAppActive = { false }
        let (a, b) = (UUID(), UUID())
        notifier.attach(contextID: core, owner: a)
        notifier.attach(contextID: core, owner: b)
        func feed(_ statuses: [String: String]?, as owner: UUID) throws {
            notifier.process(session: try statuses.map { try snapshot($0).session(backend: .tui(contextID: core)) },
                             selectedPaneID: nil, contextID: core, owner: owner)
        }
        try feed(["w1:p1": "working", "w1:p2": "done"], as: a)
        try feed(nil, as: a)
        try feed(["w1:p1": "working", "w1:p2": "done"], as: b)
        XCTAssertEqual(sounds.played, 0, "no baseline was lost: nothing changed")
        try feed(["w1:p1": "blocked", "w1:p2": "done"], as: b)
        await waitUntil { notifier.toasts.count == 1 }
        XCTAssertEqual(notifier.attention.count, 1)
        XCTAssertEqual(notifier.attention(for: "w1:p1", contextID: core), .request)
        XCTAssertEqual(sounds.played, 1, "one alert")
        // The first window comes back: it waits its turn, and its snapshots do not count.
        try feed(["w1:p1": "working", "w1:p2": "done"], as: a)
        XCTAssertEqual(notifier.attention.count, 1)
        try feed(["w1:p1": "working", "w1:p2": "done"], as: b)
        XCTAssertTrue(notifier.attention.isEmpty, "the second window is the feeder now")
        // And if the new feeder drops too, the first takes over again.
        try feed(nil, as: b)
        try feed(["w1:p1": "blocked", "w1:p2": "done"], as: a)
        await waitUntil { sounds.played == 2 }
        XCTAssertEqual(notifier.attention.count, 1)
    }

    /// The usual outage: both windows lose the connection, and either may come back first.
    func testWhenEveryWindowDropsTheFirstToReturnFeedsWithASilentBaseline() async throws {
        for returning in ["first", "second"] {
            let notifier = HerdrNotifier()
            defer { notifier.reset() }
            let sounds = listen(to: notifier)
            notifier.isAppActive = { false }
            let (a, b) = (UUID(), UUID())
            notifier.attach(contextID: core, owner: a)
            notifier.attach(contextID: core, owner: b)
            func feed(_ statuses: [String: String]?, as owner: UUID) throws {
                notifier.process(session: try statuses.map { try snapshot($0).session(backend: .tui(contextID: core)) },
                                 selectedPaneID: nil, contextID: core, owner: owner)
            }
            try feed(["w1:p1": "working", "w1:p2": "working"], as: a)
            // The second drops first, then the first: the order is [a, b] and both are down.
            try feed(nil, as: b)
            try feed(nil, as: a)
            let back = returning == "first" ? a : b
            let other = returning == "first" ? b : a
            // What changed during the outage: a finished agent and a question.
            try feed(["w1:p1": "blocked", "w1:p2": "done"], as: back)
            await settle()
            XCTAssertEqual(sounds.played, 0, "\(returning): a silent baseline, not a burst of alerts")
            XCTAssertTrue(notifier.toasts.isEmpty, returning)
            XCTAssertEqual(notifier.attention(for: "w1:p1", contextID: core), .request, "\(returning): the question is marked")
            XCTAssertNil(notifier.attention(for: "w1:p2", contextID: core), returning)
            // The one that returned feeds; the other, once back, waits behind it.
            try feed(["w1:p1": "working", "w1:p2": "done"], as: other)
            XCTAssertEqual(notifier.attention.count, 1, "\(returning): the other's snapshot is ignored")
            try feed(["w1:p1": "working", "w1:p2": "done"], as: back)
            XCTAssertTrue(notifier.attention.isEmpty, returning)
            try feed(["w1:p1": "blocked", "w1:p2": "done"], as: back)
            await waitUntil { sounds.played == 1 }
        }
    }

    /// The last connected window closes while the other is down: nobody follows the context until that one returns, so what
    /// changed meanwhile is a silent baseline, as when both lose the connection (#497).
    func testWhenTheLastConnectedWindowClosesTheOneThatReturnsFeedsWithASilentBaseline() async throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        let sounds = listen(to: notifier)
        notifier.isAppActive = { false }
        let (a, b) = (UUID(), UUID())
        notifier.attach(contextID: core, owner: a)
        notifier.attach(contextID: core, owner: b)
        func feed(_ statuses: [String: String]?, as owner: UUID) throws {
            notifier.process(session: try statuses.map { try snapshot($0).session(backend: .tui(contextID: core)) },
                             selectedPaneID: nil, contextID: core, owner: owner)
        }
        try feed(["w1:p1": "working", "w1:p2": "working", "w1:p3": "working"], as: a)
        try feed(nil, as: a)
        try feed(["w1:p1": "working", "w1:p2": "working", "w1:p3": "done"], as: b)
        await waitUntil { sounds.played == 1 }
        XCTAssertFalse(notifier.detach(contextID: core, owner: b), "the first still shows the context")
        XCTAssertEqual(notifier.attention(for: "w1:p3", contextID: core), .done, "the unread mark stays")
        // While nobody was connected, one agent asked a question and another finished.
        try feed(["w1:p1": "blocked", "w1:p2": "done", "w1:p3": "done"], as: a)
        await settle()
        XCTAssertEqual(sounds.played, 1, "a silent baseline, not an alert for each change")
        XCTAssertEqual(notifier.attention(for: "w1:p1", contextID: core), .request, "the question is marked")
        XCTAssertNil(notifier.attention(for: "w1:p2", contextID: core))
        XCTAssertEqual(notifier.attention(for: "w1:p3", contextID: core), .done)
        // From there it is compared again.
        try feed(["w1:p1": "blocked", "w1:p2": "blocked", "w1:p3": "done"], as: a)
        await waitUntil { sounds.played == 2 }
        // The last window to leave still forgets the context, also when it is down.
        try feed(nil, as: a)
        XCTAssertFalse(notifier.attention.isEmpty)
        XCTAssertTrue(notifier.detach(contextID: core, owner: a))
        XCTAssertTrue(notifier.attention.isEmpty)
    }

    /// With another window still connected, the context is followed without a gap: it takes over and what changed alerts once.
    func testAWindowThatClosesHandsOverToAConnectedOneAndKeepsTheBaseline() async throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        let sounds = listen(to: notifier)
        notifier.isAppActive = { false }
        let (a, b, c) = (UUID(), UUID(), UUID())
        for owner in [a, b, c] { notifier.attach(contextID: core, owner: owner) }
        func feed(_ statuses: [String: String]?, as owner: UUID) throws {
            notifier.process(session: try statuses.map { try snapshot($0).session(backend: .tui(contextID: core)) },
                             selectedPaneID: nil, contextID: core, owner: owner)
        }
        try feed(["w1:p1": "working"], as: a)
        try feed(nil, as: a)
        try feed(["w1:p1": "working"], as: b)
        XCTAssertFalse(notifier.detach(contextID: core, owner: b))
        try feed(["w1:p1": "blocked"], as: c)
        await waitUntil { sounds.played == 1 }
        XCTAssertEqual(notifier.attention(for: "w1:p1", contextID: core), .request)
        try feed(["w1:p1": "blocked"], as: a)
        await settle()
        XCTAssertEqual(sounds.played, 1, "once")
    }

    /// Herdr reports idle rather than done when a client watched the pane finish.
    func testIdenticalPaneIDsKeepIndependentAttentionAcrossDestinations() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        let working = try snapshot(["w1:p1": "working"])
        let blocked = try snapshot(["w1:p1": "blocked"])
        notifier.process(working, selectedPaneID: nil, contextID: "local")
        notifier.process(working, selectedPaneID: nil, contextID: "remote")
        notifier.process(blocked, selectedPaneID: nil, contextID: "remote")
        XCTAssertEqual(notifier.attentionCount(inWorkspace: "w1", snapshot: blocked, contextID: "local").requests, 0)
        XCTAssertEqual(notifier.attentionCount(inWorkspace: "w1", snapshot: blocked, contextID: "remote").requests, 1)
        notifier.process(blocked, selectedPaneID: nil, contextID: "local")
        XCTAssertEqual(notifier.attention.count, 2)
        notifier.isAppActive = { true }
        notifier.acknowledge(paneID: "w1:p1", contextID: "local")
        XCTAssertEqual(notifier.attention.count, 1)
        notifier.process(nil, selectedPaneID: nil, contextID: "remote")
        XCTAssertEqual(notifier.attention.count, 1, "An offline destination retains its unread marks")
    }

    func testReloadWithoutAuthorizationDoesNotPrompt() throws {
        try config.write("[ui.toast]\ndelivery = \"system\"\n")
        let notifier = HerdrNotifier()
        var prompts = 0
        notifier.requestAuthorization = { prompts += 1 }
        notifier.reloadSettings(requestsAuthorization: false)
        XCTAssertEqual(prompts, 0)
        XCTAssertEqual(notifier.settings.delivery, .system, "The settings are still read")
        notifier.reloadSettings()
        XCTAssertEqual(prompts, 1)
    }

    func testResetCancelsDelayedNotificationEvenWhenAppIsInactive() async throws {
        try config.write("[ui.toast]\ndelivery = \"herdr\"\ndelay_seconds = 1\n")
        let notifier = HerdrNotifier()
        notifier.isAppActive = { false }
        notifier.process(try snapshot(["w1:p1": "working"]), selectedPaneID: nil)
        notifier.process(try snapshot(["w1:p1": "blocked"]), selectedPaneID: nil)
        notifier.reset()
        try await Task.sleep(for: .milliseconds(1100))
        XCTAssertTrue(notifier.toasts.isEmpty)
    }

    func testIdleAfterWorkingCountsAsDone() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        notifier.process(try snapshot(["w2:p1": "working", "w2:p2": "done"]), selectedPaneID: nil)
        notifier.process(try snapshot(["w2:p1": "idle", "w2:p2": "idle"]), selectedPaneID: nil)
        XCTAssertEqual(notifier.attention, ["w2:p1": .done])
        let counts = notifier.attentionCount(inTab: "w2:t1", snapshot: try snapshot(["w2:p1": "idle"]))
        XCTAssertEqual(counts.done, 1)
        XCTAssertEqual(counts.requests, 0)
    }

    /// On herdr-core, a turn that finishes while the previous one is still unseen keeps the
    /// agent done; its rising turn alerts again.
    func testACoreTurnFinishedWhileUnseenAlertsAgain() {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        func session(turn: UInt64) -> WoolooSession {
            let terminals = [CoreTerminal(address: "t1", labels: ["herdr.seen": "1"],
                                          status: CoreStatus(state: "idle", app: "claude", msg: nil, title: nil), turn: turn)]
            let structure = CoreStructure().reconciled(with: terminals)
            return CoreSessionBackend.snapshot(of: structure, terminals: terminals, core: nil)
                .session(backend: BackendID(kind: .core, context: "c"), capabilities: CoreSessionBackend.capabilities)
        }
        notifier.process(session: session(turn: 2), selectedPaneID: nil)
        notifier.process(session: session(turn: 2), selectedPaneID: nil)
        XCTAssertTrue(notifier.attention.isEmpty)
        notifier.process(session: session(turn: 3), selectedPaneID: nil)
        XCTAssertEqual(notifier.attention, ["t1": .done])
    }

    /// The neutral-session entry points behave as the snapshot ones they replace.
    func testSessionEntryPointsMatchTheSnapshotOnes() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        let backend = BackendID.tui(contextID: "")
        notifier.process(session: try snapshot(["w2:p1": "working", "w2:p2": "done"]).session(backend: backend),
                         selectedPaneID: nil)
        notifier.process(session: try snapshot(["w2:p1": "idle", "w2:p2": "blocked"]).session(backend: backend),
                         selectedPaneID: nil)
        XCTAssertEqual(notifier.attention, ["w2:p1": .done, "w2:p2": .request])
        let idle = try snapshot(["w2:p1": "idle", "w2:p2": "blocked"])
        let fromSession = notifier.attentionCount(inTab: "w2:t1", session: idle.session(backend: backend))
        let fromSnapshot = notifier.attentionCount(inTab: "w2:t1", snapshot: idle)
        XCTAssertEqual(fromSession.done, fromSnapshot.done)
        XCTAssertEqual(fromSession.requests, fromSnapshot.requests)
        XCTAssertEqual(fromSession.done + fromSession.requests, 2)
        notifier.process(session: nil, selectedPaneID: nil)
        XCTAssertTrue(notifier.attention.isEmpty)
    }

    func testMarksClearWhenTheAgentMovesOnOrClosed() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        notifier.process(try snapshot(["w1:p1": "working", "w1:p2": "working", "w1:p3": "working"]), selectedPaneID: nil)
        notifier.process(try snapshot(["w1:p1": "blocked", "w1:p2": "done", "w1:p3": "blocked"]), selectedPaneID: nil)
        XCTAssertEqual(notifier.attention.count, 3)

        // Answered (no longer blocked), back to work, and closed.
        notifier.process(try snapshot(["w1:p1": "idle", "w1:p2": "working"]), selectedPaneID: nil)
        XCTAssertTrue(notifier.attention.isEmpty)

        notifier.process(nil, selectedPaneID: nil)
        notifier.process(try snapshot(["w1:p1": "blocked"]), selectedPaneID: nil)
        XCTAssertEqual(notifier.attention, ["w1:p1": .request],
                       "After a reset the next snapshot is a new baseline: no alert, but a question that waits is marked")
        XCTAssertTrue(notifier.toasts.isEmpty)
    }

    func testToastsNameTheAgentAndItsPlace() async throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        var opened: [String] = []
        notifier.onOpenPane = { opened.append($0) }
        notifier.process(try snapshot(["w1:p1": "working"]), selectedPaneID: nil)
        notifier.process(try snapshot(["w1:p1": "blocked"]), selectedPaneID: nil)
        await waitUntil { notifier.toasts.count == 1 }
        let toast = try XCTUnwrap(notifier.toasts.first)
        XCTAssertEqual(toast.title, "Claude needs input")
        XCTAssertEqual(toast.body, "project · Tab 1")
        XCTAssertEqual(toast.kind, .request)

        notifier.open(toast)
        XCTAssertEqual(opened, ["w1:p1"])
        XCTAssertTrue(notifier.toasts.isEmpty)
    }

    func testDeliveryOffKeepsMarksWithoutToasts() async throws {
        try config.write("[ui.toast]\ndelivery = \"off\"\n")
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        notifier.process(try snapshot(["w1:p1": "working"]), selectedPaneID: nil)
        notifier.process(try snapshot(["w1:p1": "done"]), selectedPaneID: nil)
        XCTAssertEqual(notifier.attention, ["w1:p1": .done])
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(notifier.toasts.isEmpty)
    }

    /// A notifier whose system notifications are recorded instead of shown.
    private func systemNotifier(status: UNAuthorizationStatus, fails: Bool = false)
        -> (HerdrNotifier, () -> [UNNotificationRequest]) {
        let notifier = HerdrNotifier()
        var requests: [UNNotificationRequest] = []
        notifier.notificationStatus = { status }
        notifier.addNotification = { request in
            if fails { throw CocoaError(.featureUnsupported) }
            requests.append(request)
        }
        return (notifier, { requests })
    }

    func testSystemDeliveryPostsANotificationForThePane() async throws {
        for delivery in ["system", "terminal"] {
            try config.write("[ui.toast]\ndelivery = \"\(delivery)\"\ndelay_seconds = 0\n")
            let (notifier, requests) = systemNotifier(status: .authorized)
            defer { notifier.reset() }
            notifier.process(try snapshot(["w1:p1": "working"]), selectedPaneID: nil)
            notifier.process(try snapshot(["w1:p1": "done"]), selectedPaneID: nil)
            await waitUntil { requests().count == 1 }
            let content = try XCTUnwrap(requests().first?.content)
            XCTAssertEqual(content.title, "Claude finished", delivery)
            XCTAssertEqual(content.body, "project · Tab 1", delivery)
            XCTAssertEqual(content.userInfo["paneID"] as? String, "w1:p1", delivery)
            XCTAssertTrue(notifier.toasts.isEmpty, delivery)
        }
    }

    /// macOS drops notifications it may not show, so they become toasts instead.
    func testSystemDeliveryFallsBackToToasts() async throws {
        try config.write("[ui.toast]\ndelivery = \"system\"\ndelay_seconds = 0\n")
        for (status, fails) in [(UNAuthorizationStatus.denied, false), (.notDetermined, false), (.authorized, true)] {
            let (notifier, requests) = systemNotifier(status: status, fails: fails)
            defer { notifier.reset() }
            notifier.process(try snapshot(["w1:p1": "working"]), selectedPaneID: nil)
            notifier.process(try snapshot(["w1:p1": "blocked"]), selectedPaneID: nil)
            await waitUntil { notifier.toasts.count == 1 }
            XCTAssertTrue(requests().isEmpty)
        }
    }

    /// Alerts from panes out of view play Herdr's sounds, loaded once per kind.
    func testBackgroundAlertsPlayTheirSound() throws {
        unsetenv("HERDR_DISABLE_SOUND")
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        var played: [NSSound] = []
        notifier.play = { played.append($0) }
        notifier.process(try snapshot(["w1:p1": "working", "w1:p2": "working"]), selectedPaneID: nil)
        notifier.process(try snapshot(["w1:p1": "done", "w1:p2": "blocked"]), selectedPaneID: nil)
        XCTAssertEqual(played.map(\.name), ["Glass", "Ping"])
        notifier.process(try snapshot(["w1:p1": "working", "w1:p2": "working"]), selectedPaneID: nil)
        notifier.process(try snapshot(["w1:p1": "done", "w1:p2": "working"]), selectedPaneID: nil)
        XCTAssertEqual(played.count, 3)
        XCTAssertTrue(played[2] === played[0], "The sound is reused")
    }

    func testSoundsFollowTheConfig() throws {
        unsetenv("HERDR_DISABLE_SOUND")
        try config.write("[ui.sound]\nenabled = false\n[ui.toast]\ndelivery = \"off\"\n")
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        var played: [NSSound] = []
        notifier.play = { played.append($0) }
        notifier.process(try snapshot(["w1:p1": "working"]), selectedPaneID: nil)
        notifier.process(try snapshot(["w1:p1": "done"]), selectedPaneID: nil)
        XCTAssertTrue(played.isEmpty)
        XCTAssertEqual(notifier.attention, ["w1:p1": .done], "The mark stays without a sound")
    }

    func testClickingANotificationOpensItsPane() {
        let notifier = HerdrNotifier()
        var opened: [String] = []
        notifier.onOpenPane = { opened.append($0) }
        notifier.openNotification(paneID: "w1:p2")
        notifier.openNotification(paneID: nil)
        XCTAssertEqual(opened, ["w1:p2"])
    }

    /// A clicked system notification opens the pane in its userInfo, then tells macOS it is handled.
    func testClickedNotificationResponseOpensItsPaneAndCompletes() async {
        let notifier = HerdrNotifier()
        var opened: [String] = []
        var completed = 0
        notifier.onOpenPane = { opened.append($0) }
        notifier.openNotification(userInfo: ["paneID": "w1:p2"]) { completed += 1 }
        await waitUntil { completed == 1 }
        XCTAssertEqual(opened, ["w1:p2"])

        // Without a pane the app still comes forward and the handler still runs.
        notifier.openNotification(userInfo: [:]) { completed += 1 }
        notifier.openNotification(userInfo: ["paneID": 42]) { completed += 1 }
        await waitUntil { completed == 3 }
        XCTAssertEqual(opened, ["w1:p2"])
    }

    /// Sets wooloo's UserDefaults preferences and returns a closure that restores them.
    private func setDefaults(_ values: [String: Bool]) -> () -> Void {
        let defaults = UserDefaults.standard
        let saved = values.keys.map { ($0, defaults.object(forKey: $0)) }
        for (key, value) in values { defaults.set(value, forKey: key) }
        return {
            for (key, value) in saved {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
    }

    func testReloadSettingsRereadsTheConfig() throws {
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        var authorizations = 0
        notifier.requestAuthorization = { authorizations += 1 }
        XCTAssertEqual(notifier.settings.delivery, .herdr)

        try config.write("[ui.sound]\nenabled = false\n[ui.toast]\ndelivery = \"system\"\ndelay_seconds = 4\n[ui.toast.herdr]\nposition = \"top-left\"\n")
        XCTAssertEqual(notifier.settings.delivery, .herdr, "Settings change only on reload")
        notifier.reloadSettings()
        XCTAssertEqual(notifier.settings.delivery, .system)
        XCTAssertFalse(notifier.settings.soundEnabled)
        XCTAssertEqual(notifier.settings.delaySeconds, 4)
        XCTAssertEqual(notifier.settings.toastPosition, "top-left")
        XCTAssertEqual(authorizations, 1, "System delivery asks macOS for permission")

        // Terminal delivery also goes to macOS; in-app and off do not need permission.
        for (delivery, expected) in [("terminal", 2), ("herdr", 2), ("off", 2)] {
            try config.write("[ui.toast]\ndelivery = \"\(delivery)\"\n")
            notifier.reloadSettings()
            XCTAssertEqual(notifier.settings.delivery.rawValue, delivery)
            XCTAssertEqual(authorizations, expected, delivery)
        }
    }

    /// Reloading drops cached sounds so a new sound path takes effect.
    func testReloadSettingsReloadsTheSounds() throws {
        unsetenv("HERDR_DISABLE_SOUND")
        try config.write("[ui.toast]\ndelivery = \"off\"\n")
        let restore = setDefaults([HerdrNotifier.bounceDockKey: false])
        defer { restore() }
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        notifier.isAppActive = { false }
        var played: [NSSound] = []
        notifier.play = { played.append($0) }
        func finish() throws {
            notifier.process(try snapshot(["w1:p1": "working"]), selectedPaneID: nil)
            notifier.process(try snapshot(["w1:p1": "done"]), selectedPaneID: nil)
        }
        try finish()
        XCTAssertEqual(played.map(\.name), ["Glass"])

        try config.write("[ui.sound]\ndone_path = \"/System/Library/Sounds/Hero.aiff\"\n[ui.toast]\ndelivery = \"off\"\n")
        try finish()
        XCTAssertEqual(played.count, 2)
        XCTAssertTrue(played[1] === played[0], "Before a reload the cached sound plays")

        notifier.reloadSettings()
        try finish()
        XCTAssertEqual(played.count, 3)
        XCTAssertFalse(played[2] === played[0], "The reload loads the configured sound")
        XCTAssertNotEqual(played[2].name, "Glass")
    }

    /// Looking at a pane while wooloo is active clears its mark and the Dock badge count.
    func testAcknowledgeClearsTheMarkWhileActive() throws {
        let restore = setDefaults([HerdrNotifier.dockBadgeKey: true, HerdrNotifier.bounceDockKey: false])
        defer { restore() }
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        var active = false
        notifier.isAppActive = { active }
        notifier.process(try snapshot(["w1:p1": "working", "w1:p2": "working"]), selectedPaneID: nil)
        notifier.process(try snapshot(["w1:p1": "blocked", "w1:p2": "done"]), selectedPaneID: nil)
        XCTAssertEqual(notifier.attention, ["w1:p1": .request, "w1:p2": .done])
        XCTAssertEqual(NSApp.dockTile.badgeLabel, "2")

        notifier.acknowledge(paneID: "w1:p1")
        XCTAssertEqual(notifier.attention.count, 2, "In the background the user has not seen the pane")

        active = true
        notifier.acknowledge(paneID: nil)
        notifier.acknowledge(paneID: "w1:p9")
        XCTAssertEqual(notifier.attention.count, 2)
        XCTAssertEqual(NSApp.dockTile.badgeLabel, "2")

        notifier.acknowledge(paneID: "w1:p1")
        XCTAssertEqual(notifier.attention, ["w1:p2": .done])
        XCTAssertEqual(NSApp.dockTile.badgeLabel, "1")
        notifier.acknowledge(paneID: "w1:p2")
        XCTAssertTrue(notifier.attention.isEmpty)
        XCTAssertNil(NSApp.dockTile.badgeLabel)
    }

    func testDockBadgeFollowsItsPreference() throws {
        let restore = setDefaults([HerdrNotifier.dockBadgeKey: false, HerdrNotifier.bounceDockKey: false])
        defer { restore() }
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        notifier.isAppActive = { false }
        notifier.process(try snapshot(["w1:p1": "working"]), selectedPaneID: nil)
        notifier.process(try snapshot(["w1:p1": "done"]), selectedPaneID: nil)
        XCTAssertEqual(notifier.attention, ["w1:p1": .done])
        XCTAssertNil(NSApp.dockTile.badgeLabel)
        UserDefaults.standard.set(true, forKey: HerdrNotifier.dockBadgeKey)
        notifier.refreshDockBadge()
        XCTAssertEqual(NSApp.dockTile.badgeLabel, "1")
    }
}

/// Reading, validating and saving config.toml.
final class HerdrConfigFileTests: XCTestCase {
    private var config: TemporaryHerdrConfig!

    override func setUpWithError() throws { config = try TemporaryHerdrConfig("[ui]\nsound = true\n") }
    override func tearDown() { config.restore() }

    private var herdrInstalled: Bool {
        WorkspaceFiles.herdrCandidates.contains(where: FileManager.default.isExecutableFile(atPath:))
    }

    /// Replaces Herdr with a script whose `config check` rejects configs containing "invalid".
    private func useFakeHerdr() throws -> () -> Void {
        let script = config.directory + "/bin/herdr"
        try FileManager.default.createDirectory(atPath: config.directory + "/bin", withIntermediateDirectories: true)
        try """
            #!/bin/sh
            [ "$1 $2" = "config check" ] || exit 2
            if grep -q invalid "$HERDR_CONFIG_PATH"; then echo "error: invalid key on line 1" >&2; exit 1; fi
            """.write(toFile: script, atomically: true, encoding: .utf8)
        chmod(script, 0o755)
        let saved = WorkspaceFiles.herdrCandidates
        WorkspaceFiles.herdrCandidates = [config.directory + "/missing/herdr", script]
        return { WorkspaceFiles.herdrCandidates = saved }
    }

    func testPathFollowsTheEnvironment() throws {
        XCTAssertEqual(HerdrConfigFile.url.resolvingSymlinksInPath().path,
                       URL(fileURLWithPath: config.path).resolvingSymlinksInPath().path)
        XCTAssertEqual(try HerdrConfigFile.read(at: URL(fileURLWithPath: config.directory + "/missing.toml")), "")
    }

    func testSaveRefusesAFileChangedOnDisk() throws {
        let url = HerdrConfigFile.url
        XCTAssertThrowsError(try HerdrConfigFile.save("[ui]\n", original: "something else", at: url)) {
            XCTAssertEqual($0.localizedDescription, HerdrConfigError.changedOnDisk.localizedDescription)
        }
        XCTAssertEqual(try HerdrConfigFile.read(at: url), "[ui]\nsound = true\n")
    }

    /// Herdr checks a copy of the new config; a rejected one leaves the file as it was.
    func testSaveIsValidatedByHerdr() throws {
        let restore = try useFakeHerdr()
        defer { restore() }
        let url = HerdrConfigFile.url
        XCTAssertThrowsError(try HerdrConfigFile.save("[ui]\ninvalid = 1\n", original: "[ui]\nsound = true\n", at: url)) {
            XCTAssertEqual($0.localizedDescription, "error: invalid key on line 1")
        }
        XCTAssertEqual(try HerdrConfigFile.read(at: url), "[ui]\nsound = true\n")

        try HerdrConfigFile.save("[ui]\nsound = false\n", original: "[ui]\nsound = true\n", at: url)
        XCTAssertEqual(try HerdrConfigFile.read(at: url), "[ui]\nsound = false\n")

        WorkspaceFiles.herdrCandidates = [config.directory + "/missing/herdr"]
        XCTAssertThrowsError(try HerdrConfigFile.save("[ui]\n", original: "[ui]\nsound = false\n", at: url)) {
            XCTAssertEqual($0.localizedDescription, HerdrConfigError.herdrUnavailable.localizedDescription)
        }
    }

    /// After saving, the session reloads the config; its answer, or its absence, is reported.
    func testSaveAndReloadReportsTheSessionsAnswer() throws {
        let restore = try useFakeHerdr()
        defer { restore() }
        let url = HerdrConfigFile.url
        let directory = "/private/tmp/wooloo-tests/\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let socket = directory + "/herdr.sock"
        var original = try HerdrConfigFile.read(at: url)
        func save(_ text: String) throws -> String {
            defer { original = text }
            return try HerdrConfigFile.saveAndReload(text, original: original, at: url, socketPath: socket, session: "work")
        }

        XCTAssertTrue(try save("[ui]\nsound = false\n").hasPrefix("Saved config.toml, but work could not reload: "),
                      "No session is running")

        var reply: [String: Any] = ["status": "applied"]
        let lock = NSLock()
        let server = try FakeHerdrServer(path: socket) { method, _ in
            lock.lock(); defer { lock.unlock() }
            return method == "server.reload_config" ? ["result": reply] : ["error": ["message": "unexpected"]]
        }
        defer { server.stop() }
        XCTAssertEqual(try save("[ui]\nsound = true\n"), "Saved and reloaded the selected Herdr session.")
        lock.withLock { reply = ["status": "partial", "diagnostics": ["theme needs a restart"]] }
        XCTAssertEqual(try save("[ui]\nsound = false\n"), "Saved; some settings need a restart. theme needs a restart")
        lock.withLock { reply = ["status": "failed", "diagnostics": ["a", "b"]] }
        XCTAssertEqual(try save("[ui]\nsound = true\n"), "Saved, but Herdr could not apply the config. a\nb")
        XCTAssertEqual(server.requests.filter { $0.method == "server.reload_config" }.count, 3)

        XCTAssertThrowsError(try save("[ui]\ninvalid = 1\n"), "A rejected config is neither saved nor reloaded")
        XCTAssertEqual(server.requests.count, 3)
    }

    /// Validation runs the installed `herdr config check`; skipped where Herdr is not installed.
    func testSaveValidatesWithHerdr() throws {
        guard herdrInstalled else { throw XCTSkip("Herdr is not installed") }
        let url = HerdrConfigFile.url
        let original = try HerdrConfigFile.read(at: url)
        XCTAssertThrowsError(try HerdrConfigFile.save("[keys]\nzoom = \"prefix+\\/\"\n", original: original, at: url)) {
            XCTAssertTrue($0.localizedDescription.contains("invalid escape"), $0.localizedDescription)
        }
        XCTAssertEqual(try HerdrConfigFile.read(at: url), original)

        let nested = URL(fileURLWithPath: config.directory + "/new/config.toml")
        try HerdrConfigFile.save("[keys]\nzoom = \"prefix+/\"\n", original: "", at: nested)
        XCTAssertEqual(try HerdrConfigFile.read(at: nested), "[keys]\nzoom = \"prefix+/\"\n")
    }
}
