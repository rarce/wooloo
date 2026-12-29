import XCTest
@testable import wooloo

/// The Herdr JSON socket client against a fake server.
final class HerdrSocketTests: XCTestCase {
    private var server: FakeHerdrServer!

    override func setUpWithError() throws {
        server = try FakeHerdrServer { method, params in
            switch method {
            case "session.snapshot": return fakeSnapshot()
            case "pane.read": return ["result": ["read": ["text": "$ ls\nREADME.md\n"]]]
            case "workspace.create": return ["result": ["workspace": ["workspace_id": "w9"]]]
            case "tab.create": return ["result": ["tab": ["tab_id": "w1:t9"]]]
            case "worktree.open": return ["result": ["already_open": true, "workspace": ["workspace_id": "w4"]]]
            case "pane.send_input": return ["result": [:]]
            default: return ["error": ["message": "unknown method \(method)"]]
            }
        }
    }

    override func tearDown() {
        server.stop()
    }

    func testOpeningAWorktreeStartsFromTheRepository() throws {
        XCTAssertEqual(try HerdrSocket.openWorktree(path: server.path, checkout: "/r/feature", repository: "/r"), "w4")
        let request = try XCTUnwrap(server.requests.last)
        XCTAssertEqual(request.method, "worktree.open")
        XCTAssertEqual(request.params["cwd"] as? String, "/r")
        XCTAssertEqual(request.params["path"] as? String, "/r/feature")
        XCTAssertEqual(request.params["focus"] as? Bool, true)
    }

    func testRequestsCarryTheirParameters() throws {
        XCTAssertEqual(try HerdrSocket.snapshot(path: server.path).workspaces.first?.label, "project")
        XCTAssertEqual(try HerdrSocket.paneText(path: server.path, paneID: "w1:p1"), "$ ls\nREADME.md\n")
        XCTAssertEqual(try HerdrSocket.createWorkspace(path: server.path, sourceWorkspaceID: "w1", cwd: "/tmp/x",
                                                       label: "New"), "w9")
        XCTAssertEqual(try HerdrSocket.createTab(path: server.path, workspaceID: "w1"), "w1:t9")
        try HerdrSocket.sendInput(path: server.path, paneID: "w1:p1", text: "echo hi")
        try HerdrSocket.sendInput(path: server.path, paneID: "w1:p1", keys: ["Enter"])

        let requests = server.requests
        XCTAssertEqual(requests.map(\.method), ["session.snapshot", "pane.read", "workspace.create", "tab.create",
                                                "pane.send_input", "pane.send_input"])
        XCTAssertEqual(requests[1].params["source"] as? String, "visible")
        XCTAssertEqual(requests[2].params["source_workspace_id"] as? String, "w1")
        XCTAssertEqual(requests[2].params["cwd"] as? String, "/tmp/x")
        XCTAssertEqual(requests[2].params["label"] as? String, "New")
        XCTAssertEqual(requests[2].params["focus"] as? Bool, true)
        XCTAssertEqual(requests[3].params["workspace_id"] as? String, "w1")
        XCTAssertNil(requests[3].params["cwd"])
        XCTAssertEqual(requests[4].params["text"] as? String, "echo hi")
        XCTAssertNil(requests[4].params["keys"])
        XCTAssertEqual(requests[5].params["keys"] as? [String], ["Enter"])
        XCTAssertNil(requests[5].params["text"])
    }

    func testServerErrorsBecomeMessages() {
        XCTAssertThrowsError(try HerdrSocket.request(path: server.path, method: "nope")) {
            XCTAssertEqual($0.localizedDescription, "unknown method nope")
        }
    }

    /// A screen read holds up a snapshot, so it has its own, shorter time; a refusal is about that pane alone.
    func testAScreenReadIsRefusedOrRunsOutOfItsOwnTime() throws {
        server.setResponder { _, _ in ["error": ["code": "pane_not_found", "message": "pane not found"]] }
        XCTAssertNil(try HerdrSocket.screenEnd(path: server.path, paneID: "w1:p1", timeout: 1))
        server.setResponder { _, _ in Thread.sleep(forTimeInterval: 2); return nil }
        let start = Date()
        XCTAssertThrowsError(try HerdrSocket.screenEnd(path: server.path, paneID: "w1:p1", timeout: 0.2))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }

    func testMissingFieldsAndClosedConnectionsAreErrors() {
        server.setResponder { method, _ in method == "workspace.create" ? ["result": ["workspace": [:]]] : nil }
        XCTAssertThrowsError(try HerdrSocket.createWorkspace(path: server.path, sourceWorkspaceID: nil)) {
            XCTAssertEqual($0.localizedDescription, "Herdr did not return the new Space")
        }
        XCTAssertThrowsError(try HerdrSocket.snapshot(path: server.path)) {
            XCTAssertEqual($0.localizedDescription, "Herdr socket closed or timed out")
        }
    }

    func testUnreachableSockets() {
        XCTAssertThrowsError(try HerdrSocket.open(path: server.directory + "/missing.sock")) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("Cannot connect to"))
            guard case HerdrSocketError.notRunning = $0 else { return XCTFail("\($0) is not notRunning") }
        }
        XCTAssertThrowsError(try HerdrSocket.open(path: "/tmp/" + String(repeating: "x", count: 120))) {
            XCTAssertEqual($0.localizedDescription, "Herdr socket path is too long")
        }
    }

    func testReloadReportsEachOutcome() throws {
        for (status, prefix) in [("applied", "Saved and reloaded"), ("partial", "Saved; some settings need a restart. a\nb"),
                                 ("failed", "Saved, but Herdr could not apply")] {
            server.setResponder { _, _ in ["result": ["status": status, "diagnostics": ["a", "b"]]] }
            XCTAssertTrue(try HerdrConfigFile.reloadServer(socketPath: server.path).hasPrefix(prefix), status)
        }
        server.setResponder { _, _ in ["result": ["status": "strange"]] }
        XCTAssertThrowsError(try HerdrConfigFile.reloadServer(socketPath: server.path))
        XCTAssertEqual(server.requests.last?.method, "server.reload_config")
    }
}

/// `HerdrEventStream` subscribes, then takes a snapshot for every event until the panes change.
final class HerdrEventStreamTests: XCTestCase {
    private var server: FakeHerdrServer!
    private let lock = NSLock()
    private var label = "first"
    private var paneIDs = ["w1:p1", "w1:p2"]

    override func setUpWithError() throws {
        server = try FakeHerdrServer { [unowned self] method, _ in
            guard method == "session.snapshot" else { return ["error": ["message": "unexpected"]] }
            lock.lock()
            defer { lock.unlock() }
            return fakeSnapshot(label: label, paneIDs: paneIDs)
        }
    }

    override func tearDown() {
        server.stop()
    }

    private func update(label: String? = nil, paneIDs: [String]? = nil) {
        lock.lock()
        if let label { self.label = label }
        if let paneIDs { self.paneIDs = paneIDs }
        lock.unlock()
    }

    /// Starts the stream on a thread; returns the snapshots it delivers and a finished expectation.
    private func start(_ stream: HerdrEventStream) -> (snapshots: () -> [String], finished: XCTestExpectation) {
        let finished = expectation(description: "stream returned")
        let collected = NSLock()
        var labels: [String] = []
        Thread.detachNewThread { [path = server.path] in
            _ = try? stream.run(path: path) { snapshot in
                collected.lock()
                labels.append(snapshot.workspaces[0].label)
                collected.unlock()
            }
            finished.fulfill()
        }
        return ({ collected.lock(); defer { collected.unlock() }; return labels }, finished)
    }

    private func waitUntil(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertTrue(condition())
    }

    func testEventsRefreshTheSnapshotUntilThePanesChange() {
        let stream = HerdrEventStream()
        let (snapshots, finished) = start(stream)
        waitUntil { snapshots() == ["first"] }

        let subscribe = server.requests.first { $0.method == "events.subscribe" }
        let subscriptions = subscribe?.params["subscriptions"] as? [[String: String]] ?? []
        XCTAssertTrue(subscriptions.contains(["type": "workspace.renamed"]))
        XCTAssertEqual(Set(subscriptions.filter { $0["type"] == "pane.agent_status_changed" }.compactMap { $0["pane_id"] }),
                       ["w1:p1", "w1:p2"])

        server.emit(["note": "not an event"])
        update(label: "renamed")
        server.emit(["event": "workspace.renamed"])
        waitUntil { snapshots() == ["first", "renamed"] }

        // A new pane needs its own status subscription, so the stream returns to be restarted.
        update(paneIDs: ["w1:p1", "w1:p2", "w1:p3"])
        server.emit(["event": "pane.created"])
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(snapshots(), ["first", "renamed", "renamed"])
    }

    /// Herdr says `done` while a form waits, and says nothing when Esc closes it (#497): the stream shows the agent blocked
    /// from its first snapshot, and at rest again without any event.
    func testAQuestionHerdrMissedIsShownUntilItCloses() throws {
        let asking = try FakeHerdrServer { [unowned self] method, params in
            lock.lock()
            defer { lock.unlock() }
            switch method {
            case "session.snapshot":
                return ["result": ["snapshot": [
                    "workspaces": [["workspace_id": "w1", "label": "a", "agent_status": "done"]],
                    "tabs": [["tab_id": "w1:t1", "workspace_id": "w1", "label": "1", "agent_status": "done"]],
                    "panes": [["pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "agent_status": "done"]],
                    "agents": [["pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "agent": "claude", "agent_status": "done",
                                "state_change_seq": 3] as [String: Any]],
                    "layouts": [] as [Any]
                ] as [String: Any]]]
            case "pane.read":
                XCTAssertEqual(params["source"] as? String, "detection")
                return ["result": ["read": ["text": label]]]
            default: return ["error": ["message": "unexpected"]]
            }
        }
        defer { asking.stop() }
        let rule = String(repeating: "─", count: 40)
        update(label: "\(rule)\n  Ask · Color\n\n  Red or blue?\n  ❯ 1. [ ] Red\n\n  space to toggle · esc to cancel\n")
        let watch = TUIQuestionWatch()
        let stream = HerdrEventStream(questions: watch)
        let finished = expectation(description: "stream returned")
        let seen = NSLock()
        var states: [String?] = []
        Thread.detachNewThread { [path = asking.path] in
            _ = try? stream.run(path: path) { snapshot in seen.withLock { states.append(snapshot.agents.first?.agentStatus) } }
            finished.fulfill()
        }
        waitUntil { seen.withLock { states } == ["blocked"] }
        // A snapshot read after a command applies what the stream knows.
        XCTAssertEqual(try TUISessionBackend(socketPath: asking.path, questions: watch).snapshot().agents.first?.agentStatus, "blocked")
        update(label: "\(rule)\n❯\n\(rule)\n  ? for shortcuts\n")
        waitUntil { seen.withLock { states } == ["blocked", "done"] }
        stream.cancel()
        wait(for: [finished], timeout: 3)
    }

    /// A command can read its snapshot while the stream looks, and complete it with what was known before: what the look finds
    /// comes with a later order, or the window would drop it.
    func testWhatALookFindsComesWithAnOrderLaterThanTheLook() throws {
        let rule = String(repeating: "─", count: 40)
        let orders = NSLock()
        var duringTheLook: UInt64 = 0
        let asking = try FakeHerdrServer { method, _ in
            guard method == "pane.read" else {
                return ["result": ["snapshot": [
                    "workspaces": [["workspace_id": "w1", "label": "a"]], "tabs": [["tab_id": "w1:t1", "workspace_id": "w1", "label": "1"]],
                    "panes": [["pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "agent_status": "done"]],
                    "agents": [["pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "agent": "claude", "agent_status": "done",
                                "state_change_seq": 3] as [String: Any]],
                    "layouts": [] as [Any]
                ] as [String: Any]]]
            }
            orders.withLock { duringTheLook = HerdrSnapshotOrder.next() }
            return ["result": ["read": ["text": "\(rule)\n  Ask · Color\n\n  Red?\n  ❯ 1. [ ] Red\n\n  space to toggle · esc to cancel\n"]]]
        }
        defer { asking.stop() }
        let stream = HerdrEventStream()
        let finished = expectation(description: "stream returned")
        var first: (status: String?, order: UInt64, look: UInt64)?
        Thread.detachNewThread { [path = asking.path] in
            try? stream.run(path: path) { snapshot, order in
                orders.withLock { if first == nil { first = (snapshot.agents.first?.agentStatus, order, duringTheLook) } }
                stream.cancel()
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
        let delivered = try XCTUnwrap(orders.withLock { first })
        XCTAssertEqual(delivered.status, "blocked")
        XCTAssertGreaterThan(delivered.order, delivered.look)
    }

    func testCancelEndsTheStream() {
        let stream = HerdrEventStream()
        let (snapshots, finished) = start(stream)
        waitUntil { snapshots().count == 1 }
        stream.cancel()
        wait(for: [finished], timeout: 3)
    }

    func testRejectedSubscriptionIsAnError() throws {
        let refusing = try FakeHerdrServer(acceptsSubscriptions: false) { method, _ in
            method == "session.snapshot" ? fakeSnapshot() : ["error": ["message": "subscriptions are disabled"]]
        }
        defer { refusing.stop() }
        XCTAssertThrowsError(try HerdrEventStream().run(path: refusing.path) { _ in }) {
            XCTAssertEqual($0.localizedDescription, "Herdr event subscription was rejected")
        }
        XCTAssertEqual(refusing.requests.map(\.method), ["session.snapshot", "events.subscribe"])
    }
}
