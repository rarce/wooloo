import WoolooTerminalEngine
import os
import XCTest
@testable import wooloo

/// `HerdrStore` connected to herdr-core (Phases 3 to 5): state, commands, live terminals and
/// their arrangement go through `CoreSessionBackend`, against an in-memory `FakeCore`.
@MainActor
final class HerdrStoreCoreTests: XCTestCase {
    private var core: FakeCore!
    private var store: HerdrStore!
    private var savedFactory: ((String, HerdrMachineProfile?) throws -> CoreSessionBackend)!

    override func setUp() async throws {
        core = FakeCore()
        core.initialPaint = Data("\u{18}\u{1b}[!p\u{1b}[?2004l\u{1b}[?9001l".utf8)
        core.terminals = [CoreTerminal(address: "t1", argv: ["/bin/zsh"], cols: 100, rows: 30, cwd: "/src/app")]
        core.screens["t1"] = "$ make\nok\n"
        savedFactory = HerdrStore.makeCoreBackend
        useHeldInput()
        store = HerdrStore()
    }

    /// How long typed text waits, what separates two commands, and how long a loss is said. By default a slow machine drops nothing by
    /// itself, and no pause is needed after a drop.
    private func useHeldInput(limit: TimeInterval = 60, notice: TimeInterval = 60, minimum: TimeInterval = 0, pause: TimeInterval = 0) {
        HerdrStore.makeCoreBackend = { [core] session, _ in
            let backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: session), makeTransport: { _ in core!.connect() })
            backend.heldInputTimes = .init(limit: limit, pause: pause, notice: notice, noticeMinimum: minimum)
            return backend
        }
    }

    override func tearDown() async throws {
        store.stop()
        HerdrStore.makeCoreBackend = savedFactory
    }

    /// The images a backend keeps (`imageBox`) go with it: nothing else discards them, so a stopped
    /// store must let its backend go once its event and surface tasks end.
    func testAStoppedCoreStoreReleasesItsBackend() async throws {
        final class Weak { weak var backend: CoreSessionBackend? }
        let seen = Weak()
        HerdrStore.makeCoreBackend = { [core] session, _ in
            let backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: session), makeTransport: { _ in core!.connect() })
            seen.backend = backend
            return backend
        }
        var local: HerdrStore? = HerdrStore()
        local?.connect(toCore: "wooloo-ui-test")
        await waitUntil("connected") { local?.isConnected == true }
        XCTAssertNotNil(seen.backend)
        local?.stop()
        local = nil
        await waitUntil("the backend is released") { seen.backend == nil }
    }

    func testACoreConnectionShowsItsTerminalsAsTabs() async throws {
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("connected") { store.isConnected }
        XCTAssertEqual(store.backendKind, .core)
        XCTAssertEqual(store.contextID, "core:wooloo-ui-test")
        XCTAssertEqual(store.session?.backend.kind, .core)
        XCTAssertEqual(store.session?.spaces.map(\.id), [CoreStructure.unfiledID], "A terminal no tab holds is Unfiled")
        XCTAssertEqual(store.session?.tabs.map(\.id), ["tab-t1"])
        XCTAssertNotNil(store.presentationProvider, "herdr-core terminals are emulated in wooloo")
        XCTAssertEqual(HerdrWindowConnection(store).id, "core:wooloo-ui-test")
        XCTAssertEqual(HerdrWindowConnection(store).backendKind, .core)
    }

    /// The metadata pool takes TUI sessions only, so a herdr-core store is fed to the notifier by its own window: a
    /// question on it marks the pane, as one on a TUI session does (#497).
    func testAQuestionOnACoreSessionReachesTheNotifier() async throws {
        let working = CoreStatus(state: "working", app: "claude-code", msg: nil, title: nil)
        core.terminals = [CoreTerminal(address: "t1", argv: ["claude"], cols: 100, rows: 30, cwd: "/src/app",
                                       status: working, turn: 1)]
        let notifier = HerdrNotifier()
        notifier.isAppActive = { false }
        store.connect(toCore: "wooloo-ui-test", startImmediately: false)
        let destinations = HerdrDestinations(store: store, notifier: notifier, pool: HerdrMetadataPool(notifier: notifier))
        destinations.start()
        defer { destinations.stop(); notifier.reset() }
        await waitUntil("connected") { store.session?.agents.map(\.paneID) == ["t1"] }
        XCTAssertNil(store.metadataSource, "a core store has no pool twin")
        XCTAssertNil(notifier.attention(for: "t1", contextID: store.contextID))

        // A subagent asks while the root keeps working.
        let asking = CoreStatus(state: "blocked", app: "claude-code", msg: nil, title: nil, kind: "permission")
        core.update {
            $0.terminals = [CoreTerminal(address: "t1", argv: ["claude"], cols: 100, rows: 30, cwd: "/src/app",
                                         status: working, turn: 1, records: ["sub/1": asking])]
        }
        for server in core.connections where server.eventsChannel != nil { server.emit(type: "status", terminal: "t1") }
        await waitUntil("the question is marked") { notifier.attention(for: "t1", contextID: store.contextID) == .request }
        XCTAssertEqual(store.session?.agents.first?.state, .blocked)
        XCTAssertEqual(store.session?.agents.first?.detail, "Waiting for permission")
    }

    func testConfirmingUnchangedAutomaticNameWritesNothing() async throws {
        let block: [String: Any] = ["id": "p1", "type": "block", "content": ["terminal": "t1"]]
        let tab: [String: Any] = ["id": "tb1", "root": ["id": "tb1", "type": "row", "children": [block]]]
        let app: [String: Any] = ["spaces": [["id": "s1", "name": "", "tabs": [tab]]]]
        core.documents[HerdrAppStructure.documentName] = (app, 1)
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("connected") { store.selectedWorkspace?.id == "s1" }
        let window = ContentWindowModel()
        let commands = ContentCommands(window: window, herdr: store, documents: WorkspaceDocumentStore(),
                                       search: WorkspaceSearchModel(), explorerLocation: nil)
        commands.perform(.renameWorkspace)
        XCTAssertEqual(window.renameText, "", "An automatic name is not pre-filled, which would pin it")
        XCTAssertEqual(window.renameAutomaticName, "app")
        commands.commitRename()
        XCTAssertNil(window.renameAutomaticName)

        commands.perform(.renameWorkspace)
        window.renameText = "Mine"
        commands.commitRename()
        await waitUntil("renamed") { store.session?.spaces.map(\.label) == ["Mine"] }
        XCTAssertEqual(core.callsTo("doc.set").filter { $0.params["name"] as? String == HerdrAppStructure.documentName }.count, 1)
    }

    /// herdr-core reports the first tab of every Space as active and keeps one global focus, so
    /// the store remembers where each Space was left.
    func testACoreSpaceComesBackOnTheTabItWasLeftOn() async throws {
        func tab(_ id: String, _ terminal: String) -> [String: Any] {
            let block: [String: Any] = ["id": "p-\(id)", "type": "block", "content": ["terminal": terminal]]
            return ["id": id, "root": ["id": id, "type": "row", "children": [block]]]
        }
        core.terminals = ["t1", "t2", "t3", "t4"].map { CoreTerminal(address: $0, cwd: "/src/app") }
        let app: [String: Any] = ["spaces": [
            ["id": "s1", "name": "one", "tabs": [tab("a1", "t1"), tab("a2", "t2")]],
            ["id": "s2", "name": "two", "tabs": [tab("b1", "t3"), tab("b2", "t4")]]
        ]]
        core.documents[HerdrAppStructure.documentName] = (app, 1)
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("connected") { store.selectedWorkspace?.id == "s1" }
        XCTAssertEqual(store.session?.spaces.map(\.activeTabID), ["a1", "b1"], "The core reports each Space's first tab")

        store.select(tabID: "a2")
        store.select(workspaceID: "s2")
        XCTAssertEqual(store.selectedTabID, "b1")
        store.select(tabID: "b2")
        store.select(workspaceID: "s1")
        XCTAssertEqual(store.selectedTabID, "a2")
        store.select(workspaceID: "s2")
        XCTAssertEqual(store.selectedTabID, "b2")
        store.select(workspaceID: "s1", tabID: "a1")
        XCTAssertEqual(store.selectedTabID, "a1", "A tab asked for wins")
    }

    func testConfirmingAnUnchangedAgentNameWritesNothing() async {
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("connected") { store.isConnected }
        let window = ContentWindowModel()
        let commands = ContentCommands(window: window, herdr: store, documents: WorkspaceDocumentStore(),
                                       search: WorkspaceSearchModel(), explorerLocation: nil)
        func names() -> [String] {
            core.callsTo("terminal.label").compactMap { ($0.params["labels"] as? [String: String])?["wooloo.name"] }
        }
        for name in ["claude", "review"] {
            window.renameTarget = .agent("t1")
            window.prefillRename("claude", automatic: false, on: store)
            window.renameText = name
            commands.commitRename()
        }
        await waitUntil("renamed") { !names().isEmpty }
        XCTAssertEqual(names(), ["review"])
    }

    func testNamedCoreSessionKeepsItsIdentityWhenTheSavedMachineChangesLabelAndDefaultSession() {
        let old = HerdrMachineProfile(id: "dev", label: "Old", target: "host", session: "default", enabled: true)
        let updated = HerdrMachineProfile(id: "dev", label: "New", target: "host", session: "other", enabled: true)
        store.connect(toCore: "named", machine: old, startImmediately: false)
        let context = store.contextID
        store.updateProfile(updated)
        XCTAssertEqual(store.machine, updated)
        XCTAssertEqual(store.contextID, context)
        XCTAssertEqual(store.backendKind, .core)
        XCTAssertEqual(store.sessionName, "named")
    }

    func testNewTabsAreNewTerminalsAndChangesArrive() async throws {
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID)
        store.createTab(cwd: "/src")
        await waitUntil("new tab") { store.session?.tabs.count == 2 }
        XCTAssertEqual(core.callsTo("terminal.run").first?.params["cwd"] as? String, "/src")
        let created = try XCTUnwrap(store.session?.tabs.last?.id)
        XCTAssertEqual(store.selectedTabID, created)
        core.update { $0.terminals.removeAll { $0.address == "t1" } }
        // The watcher and the live presentation each subscribe; a real core tells every subscriber.
        for server in core.connections where server.eventsChannel != nil { server.emit(type: "removed", terminal: "t1") }
        await waitUntil("removed tab") { store.session?.tabs.map(\.id) == [created] }
    }

    func testOpeningAWorktreeTwiceSelectsItsSpace() async throws {
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("connected") { store.isConnected }
        store.openWorktree("/src/app-feature", repository: "/src/app")
        await waitUntil("worktree Space") { store.session?.spaces.contains { $0.worktreePath == "/src/app-feature" } == true }
        let space = try XCTUnwrap(store.session?.spaces.first { $0.worktreePath == "/src/app-feature" })
        await waitUntil("selected") { store.selectedWorkspaceID == space.id }
        store.select(workspaceID: CoreStructure.unfiledID)
        await waitUntil("left it") { store.selectedWorkspaceID == CoreStructure.unfiledID }
        store.openWorktree("/src/app-feature", repository: "/src/app")
        await waitUntil("selected again") { store.selectedWorkspaceID == space.id }
        XCTAssertEqual(core.callsTo("terminal.run").count, 1, "The checkout's Space is reused, not opened again")
        XCTAssertEqual(store.session?.spaces.filter { $0.worktreePath != nil }.map(\.id), [space.id])
    }

    func testUnsupportedActionsReportAnError() async throws {
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        store.reloadConfig()
        await waitUntil("error") { store.actionError != nil }
        XCTAssertEqual(store.actionError, CoreProtocolError.unsupported("reload the configuration").localizedDescription)
    }

    private func attachedServer() -> (FakeCoreServer, UInt32)? {
        for server in core.connections { if let channel = core.lock.withLock({ server.attachChannels.last }) { return (server, channel) } }
        return nil
    }

    /// The first tab is chosen by the store when the state arrives, not by the user: the
    /// presentation still has to be told, or the pane stays on text with input withheld.
    func testInitialAttachWaitsForTheWindowsFirstFocusReport() async throws {
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("tab chosen") { store.selectedTabID == "tab-t1" }
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(core.callsTo("terminal.attach").isEmpty)
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        await waitUntil("active attach") { attachedServer() != nil }
        XCTAssertEqual(core.callsTo("terminal.attach").count, 1)
        XCTAssertEqual(core.callsTo("terminal.attach").first?.params["observe"] as? Bool, false)
    }

    func testTheTabChosenOnConnectGoesLive() async throws {
        store.requiresSurfaceForInput = true
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("a tab chosen") { store.selectedTabID == "tab-t1" }
        await waitUntil("attached") { attachedServer() != nil }
        await waitUntil("surface") { store.surface?.paneIDs == ["t1"] }
        await waitUntil("input ready") { store.inputReady }
        XCTAssertTrue(store.findsInTerminal)
    }

    /// #575: a herdr-core connection that is down names what is not answering, not a Herdr socket.
    func testADownCoreConnectionNamesTheCoreAndItsSession() async throws {
        let fails = OSAllocatedUnfairLock(initialState: false)
        HerdrStore.makeCoreBackend = { [core] session, _ in
            CoreSessionBackend(target: .local(hc: "/fake/hc", session: session), makeTransport: { _ in
                if fails.withLock({ $0 }) { throw CoreProtocolError.closed }
                return core!.connect()
            })
        }
        fails.withLock { $0 = true }
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("down") { store.errorMessage != nil }
        let detail = try XCTUnwrap(store.connectionDetail)
        XCTAssertFalse(detail.isPath)
        XCTAssertFalse(detail.text.contains("herdr.sock"), detail.text)
        XCTAssertTrue(detail.text.hasPrefix("herdr-core session “wooloo-ui-test” on this Mac is not answering."), detail.text)
        XCTAssertTrue(detail.text.contains("start it by running this in Terminal:"), detail.text)
        // Apart from the prose, so the view can set it as code and copy it alone (#585).
        XCTAssertEqual(detail.command, "env -u HC_SOCKET HC_SESSION=wooloo-ui-test hc server start")
        XCTAssertFalse(detail.text.contains("hc server start"), detail.text)

        fails.withLock { $0 = false }
        await waitUntil("back") { store.isConnected }
        XCTAssertNil(store.connectionDetail, "nothing is down")

        // A Herdr connection keeps naming its socket.
        store.connect(to: "wooloo-ui-test", startImmediately: false)
        XCTAssertEqual(store.connectionDetail, HerdrConnectionDetail(text: store.socketPath, isPath: true))
        XCTAssertTrue(store.socketPath.hasSuffix("herdr.sock"))
    }

    /// The command is pasted into a shell, where HC_SOCKET would win over the session. A stopped session gives the same
    /// way out as one that does not answer. The store takes no session name with a space or a quote; the command is made
    /// to survive one all the same.
    func testTheAdvisedCommandReachesItsSessionInAShell() async throws {
        let stopped = OSAllocatedUnfairLock(initialState: false)
        HerdrStore.makeCoreBackend = { [core] session, _ in
            CoreSessionBackend(target: .local(hc: "/fake/hc", session: session), makeTransport: { _ in
                if stopped.withLock({ $0 }) { throw HerdrSocketError.notRunning(path: "core", reason: "gone") }
                throw CoreProtocolError.closed
            })
        }
        /// What `hc` would be given: the line run by a shell, with `hc` swapped for a program that prints it.
        func reached(_ line: some StringProtocol) throws -> String {
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            shell.arguments = ["-c", String(line).replacingOccurrences(
                of: " hc server start", with: " /bin/sh -c 'printf %s \"${HC_SOCKET-none}|$HC_SESSION\"'")]
            shell.environment = ["HC_SOCKET": "/another", "HC_SESSION": "another", "PATH": "/usr/bin:/bin"]
            let output = Pipe()
            shell.standardOutput = output
            try shell.run()
            shell.waitUntilExit()
            return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }
        for isStopped in [false, true] {
            stopped.withLock { $0 = isStopped }
            store.connect(toCore: "wooloo-ui-test")
            await waitUntil("down") { store.errorMessage != nil && store.isServerStopped == isStopped }
            let detail = try XCTUnwrap(store.connectionDetail)
            XCTAssertEqual(detail.text.contains("is not answering"), !isStopped, detail.text)
            XCTAssertEqual(detail.text.hasPrefix("Waiting for "), isStopped, detail.text)
            XCTAssertEqual(try reached(XCTUnwrap(detail.command)), "none|wooloo-ui-test")
            store.stop()
        }
        for name in ["my core", "it's", "$(false); `false`"] {
            XCTAssertEqual(try reached(CrewMachines.command("server start", session: name)), "none|\(name)")
        }
    }

    /// #575: with a document in front the terminals are not attached, so no screen of theirs arrives. That is not
    /// connecting; a terminal stream that has not answered is.
    func testAHiddenTerminalPanelSaysConnectingOnlyWhileTheStreamIsNot() async throws {
        let fails = OSAllocatedUnfairLock(initialState: false)
        HerdrStore.makeCoreBackend = { [core] session, _ in
            CoreSessionBackend(target: .local(hc: "/fake/hc", session: session), makeTransport: { _ in
                if fails.withLock({ $0 }) { throw CoreProtocolError.closed }
                return core!.connect()
            })
        }
        store.requiresSurfaceForInput = true
        let window = ObjectIdentifier(self)
        // As a window restored with a document tab in front.
        store.setTerminalPanelVisible(false, in: window)
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected && store.selectedPaneID != nil }
        await waitUntil("the stream answered") { !store.showsTerminalConnecting(panelVisible: false) }
        XCTAssertFalse(store.inputReady, "no screen arrives for a hidden panel")
        XCTAssertTrue(core.callsTo("terminal.attach").isEmpty)
        XCTAssertTrue(store.showsTerminalConnecting(panelVisible: true), "shown, it waits for its screen")

        // The stream is lost and can't come back: that is said with the panel hidden too.
        fails.withLock { $0 = true }
        store.setPresentationActive(false)
        store.setPresentationActive(true)
        await waitUntil("said") { store.showsTerminalConnecting(panelVisible: false) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(store.showsTerminalConnecting(panelVisible: false))

        fails.withLock { $0 = false }
        store.setTerminalPanelVisible(true, in: window)
        await waitUntil("ready") { store.inputReady }
        XCTAssertFalse(store.showsTerminalConnecting(panelVisible: true))
    }

    /// Keys can reach a watching pane before the window's activation does: they are kept and
    /// sent once the pane attaches actively, which the typing itself starts.
    func testKeysBeforeTheActivationAreNotLost() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.requiresSurfaceForInput = true
        store.updateTerminalHost(theme: theme, focused: false)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("watching") { core.callsTo("terminal.attach").last?.params["observe"] as? Bool == true }
        let (_, watching) = try XCTUnwrap(attachedServer())
        await waitUntil("surface") { store.surface?.paneIDs == ["t1"] }
        store.sendText("echo hi", to: "t1")
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertFalse(core.connections.contains { $0.recordedFrames().contains { $0.kind == .data } })
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("typed into the active stream") {
            self.core.connections.contains { server in
                server.recordedFrames().contains {
                    $0.channel != watching && $0.kind == .data && $0.payload == Data("echo hi".utf8)
                }
            }
        }
        XCTAssertEqual(core.callsTo("terminal.attach").last?.params["observe"] as? Bool, false)
    }

    /// Only the window in use sizes the terminal. A window resized in the background may be the
    /// only viewer, so it keeps sizing it until Core reports another viewer's size; then it
    /// watches. A window coming back to the front sends its size again.
    func testABackgroundWindowDoesNotSizeTheTerminal() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        // The third attach is the first active one at 50 columns: its picture says that its stream is installed.
        core.initialPaintForAttach = { params in
            let isThird = params["observe"] as? Bool == false && params["cols"] as? Int == 50
            return Data(("\u{18}\u{1b}[!p" + (isThird ? "THIRD" : "") + "\u{1b}[?9001l").utf8)
        }
        store.requiresSurfaceForInput = true
        store.updateTerminalHost(theme: theme, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let (server, active) = try XCTUnwrap(attachedServer())
        await waitUntil("surface") { store.surface?.paneIDs == ["t1"] }
        let resizes = { server.recordedFrames().filter { $0.channel == active && $0.kind == .resize }.count }
        let before = resizes()

        store.updateTerminalHost(theme: theme, focused: false)
        store.resizeSurface(cols: 50, rows: 12, cellWidth: 8, cellHeight: 16)
        await waitUntil("sized while it may be the only viewer") { resizes() > before }
        XCTAssertEqual(core.callsTo("terminal.attach").count, 1)
        // A late report of a size this window sent is its own.
        server.emit(type: "size", terminal: "t1", data: ["cols": 50, "rows": 12])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(core.callsTo("terminal.attach").count, 1)

        server.emit(type: "size", terminal: "t1", data: ["cols": 90, "rows": 20])
        await waitUntil("watching") { core.callsTo("terminal.attach").last?.params["observe"] as? Bool == true }
        await waitUntil("active stream closed") {
            server.recordedFrames().contains { $0.channel == active && $0.kind == .close }
        }
        let sized = resizes()
        store.resizeSurface(cols: 48, rows: 12, cellWidth: 8, cellHeight: 16)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(resizes(), sized, "Watching, a window in the background never sends its size")
        store.resizeSurface(cols: 50, rows: 12, cellWidth: 8, cellHeight: 16)

        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("active again") {
            core.callsTo("terminal.attach").last?.params["observe"] as? Bool == false && core.callsTo("terminal.attach").count == 3
        }
        let last = try XCTUnwrap(core.callsTo("terminal.attach").last)
        XCTAssertEqual(last.params["cols"] as? Int, 50)
        XCTAssertEqual(last.params["rows"] as? Int, 12)

        // Returning to the key window always takes an authoritative fresh paint.
        let current = try XCTUnwrap(core.lock.withLock { server.attachChannels.last })
        // The fake counts that attach when it reads the request. Until its stream is installed, a focus that goes and comes back is served by it
        // (`testAFocusThatGoesAndComesBackDuringAnAttachIsServedByIt`), and a size that changes makes the app ask again. So wait for its picture.
        await waitUntil("active stream shown") { store.surface.map { $0.cells.row(0).prefix(5).map(\.symbol).joined() } == "THIRD" }
        store.updateTerminalHost(theme: theme, focused: false)
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("authoritative attach") { core.callsTo("terminal.attach").count == 4 }
        // The fake counts the attach when it reads the request. The old stream takes input
        // until the new one is installed, and is closed then.
        await waitUntil("fresh stream installed") {
            server.recordedFrames().contains { $0.channel == current && $0.kind == .close }
        }
        store.sendText("fresh", to: "t1")
        await waitUntil("input on fresh stream") {
            server.recordedFrames().contains { $0.channel != current && $0.kind == .data && $0.payload == Data("fresh".utf8) }
        }
    }

    /// The focus goes and comes back while the core has not answered the attach that its first return asked for: that stream, whose picture was asked
    /// for a moment before, takes the size again and the typing, and no other attach is made.
    func testAFocusThatGoesAndComesBackDuringAnAttachIsServedByIt() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        core.initialPaintForAttach = { params in
            Data(("\u{18}\u{1b}[!p" + (params["observe"] as? Bool == false ? "ACTIVE" : "") + "\u{1b}[?9001l").utf8)
        }
        core.update { $0.holdReplyIf = { $0.method == "terminal.attach" && $0.params["observe"] as? Bool == false } }
        await startTerminal(focused: false)
        let (server, watching) = try XCTUnwrap(attachedServer())
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("active attach asked for") { core.callsTo("terminal.attach").count == 2 }
        let active = try XCTUnwrap(core.lock.withLock { server.attachChannels.last })
        store.updateTerminalHost(theme: theme, focused: false)
        store.updateTerminalHost(theme: theme, focused: true)
        core.update { $0.holdReplyIf = nil }
        server.releaseReplies()
        await waitUntil("sized again") { server.recordedFrames().contains { $0.channel == active && $0.kind == .resize } }
        await waitUntil("its picture") { store.surface.map { $0.cells.row(0).prefix(6).map(\.symbol).joined() } == "ACTIVE" }
        store.sendText("typed", to: "t1")
        await waitUntil("input") { server.recordedFrames().contains { $0.kind == .data && $0.payload == Data("typed".utf8) } }
        try await Task.sleep(nanoseconds: 300_000_000)
        let frames = server.recordedFrames()
        XCTAssertEqual(frames.filter { $0.kind == .data && $0.payload == Data("typed".utf8) }.map(\.channel), [active])
        XCTAssertTrue(frames.contains { $0.channel == watching && $0.kind == .close })
        XCTAssertFalse(frames.contains { $0.channel == active && $0.kind == .close })
        XCTAssertEqual(core.callsTo("terminal.attach").count, 2)
    }

    /// A background window's active stream hears of no other size: when Core reports that
    /// another viewer resized the terminal, it watches instead, following Core's size.
    func testABackgroundWindowWatchesOnceAnotherViewerResizes() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.requiresSurfaceForInput = true
        store.updateTerminalHost(theme: theme, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let (server, active) = try XCTUnwrap(attachedServer())
        await waitUntil("surface") { store.surface?.paneIDs == ["t1"] }
        let attach = try XCTUnwrap(core.callsTo("terminal.attach").last)
        let cols = try XCTUnwrap(attach.params["cols"] as? Int), rows = try XCTUnwrap(attach.params["rows"] as? Int)
        let resizes = { server.recordedFrames().filter { $0.kind == .resize }.count }
        let before = resizes()

        store.updateTerminalHost(theme: theme, focused: false)
        // Its own size coming back changes nothing.
        server.emit(type: "size", terminal: "t1", data: ["cols": cols, "rows": rows])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(core.callsTo("terminal.attach").count, 1)

        server.emit(type: "size", terminal: "t1", data: ["cols": cols + 7, "rows": rows - 3])
        await waitUntil("watching") { core.callsTo("terminal.attach").last?.params["observe"] as? Bool == true }
        await waitUntil("active stream closed") {
            server.recordedFrames().contains { $0.channel == active && $0.kind == .close }
        }
        XCTAssertEqual(resizes(), before, "A window in the background never sends its size")
    }

    func testResizingABackgroundWindowWithASameSizeFocusedPeerDoesNotTakeTheTerminal() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.updateTerminalHost(theme: theme, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("first window attached") { store.surface?.paneIDs == ["t1"] }
        let (backgroundServer, active) = try XCTUnwrap(attachedServer())
        store.updateTerminalHost(theme: theme, focused: false)

        let front = HerdrStore()
        defer { front.stop() }
        front.updateTerminalHost(theme: theme, focused: true)
        front.connect(toCore: "wooloo-ui-test")
        front.setPresentationActive(true)
        await waitUntil("second window attached") { front.surface?.paneIDs == ["t1"] }
        let initialAttaches = core.callsTo("terminal.attach")
        XCTAssertEqual(initialAttaches.count, 2)
        XCTAssertEqual(initialAttaches.first?.params["cols"] as? Int, initialAttaches.last?.params["cols"] as? Int)
        XCTAssertEqual(initialAttaches.first?.params["rows"] as? Int, initialAttaches.last?.params["rows"] as? Int)
        XCTAssertTrue(initialAttaches.allSatisfy { $0.params["observe"] as? Bool == false })

        // Without a size event, resizing the background window must still leave the peer in charge.
        store.resizeSurface(cols: 50, rows: 12, cellWidth: 8, cellHeight: 16)
        await waitUntil("background window switched to watching") {
            backgroundServer.recordedFrames().contains { $0.channel == active && $0.kind == .close }
        }
        XCTAssertEqual(core.callsTo("terminal.attach").last?.params["observe"] as? Bool, true)
        XCTAssertFalse(backgroundServer.recordedFrames().contains { $0.channel == active && $0.kind == .resize })

        front.updateTerminalHost(theme: theme, focused: false)
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("resized window takes ownership once focused") {
            guard let attach = self.core.callsTo("terminal.attach").last else { return false }
            return attach.params["observe"] as? Bool == false && attach.params["cols"] as? Int == 50
                && attach.params["rows"] as? Int == 12
        }
    }

    func testFocusReturningDuringDemotionKeepsTheActiveStream() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.updateTerminalHost(theme: theme, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("active stream drawn") { store.surface?.paneIDs == ["t1"] }
        let (server, active) = try XCTUnwrap(attachedServer())

        store.updateTerminalHost(theme: theme, focused: false)
        core.update { _ = $0.heldReplies.insert("terminal.attach") }
        server.emit(type: "size", terminal: "t1", data: ["cols": 50, "rows": 12])
        await waitUntil("observer reply pending") { core.callsTo("terminal.attach").count == 2 }
        let observer = try XCTUnwrap(core.lock.withLock { server.attachChannels.last })
        XCTAssertNotEqual(observer, active)
        XCTAssertEqual(core.callsTo("terminal.attach").last?.params["observe"] as? Bool, true)

        store.updateTerminalHost(theme: theme, focused: true)
        core.update { _ = $0.heldReplies.remove("terminal.attach") }
        server.releaseReplies()
        await waitUntil("observer discarded") {
            server.recordedFrames().contains { $0.channel == observer && $0.kind == .close }
        }
        store.sendText("still active", to: "t1")
        await waitUntil("input reaches a fresh authoritative stream") {
            server.recordedFrames().contains { $0.channel != active && $0.channel != observer && $0.kind == .data
                && $0.payload == Data("still active".utf8) }
        }
        XCTAssertTrue(server.recordedFrames().contains { $0.channel == active && $0.kind == .close })
        XCTAssertEqual(core.callsTo("terminal.attach").count, 3)
    }

    func testSizeEventsRespectBackoffAfterARefusedResizeDemotion() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.updateTerminalHost(theme: theme, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("first window attached") { store.surface?.paneIDs == ["t1"] }
        let (server, active) = try XCTUnwrap(attachedServer())
        store.updateTerminalHost(theme: theme, focused: false)

        let front = HerdrStore()
        defer { front.stop() }
        front.updateTerminalHost(theme: theme, focused: true)
        front.connect(toCore: "wooloo-ui-test")
        front.setPresentationActive(true)
        await waitUntil("focused peer attached") { front.surface?.paneIDs == ["t1"] }

        core.update { $0.overrides["terminal.attach"] = { _ in nil } }
        store.resizeSurface(cols: 50, rows: 12, cellWidth: 8, cellHeight: 16)
        await waitUntil("resize-triggered observer attach refused") { core.callsTo("terminal.attach").count == 3 }
        for cols in 90...94 {
            server.emit(type: "size", terminal: "t1", data: ["cols": cols, "rows": 20])
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(core.callsTo("terminal.attach").count, 3)
        XCTAssertFalse(server.recordedFrames().contains { $0.channel == active && $0.kind == .resize })

        core.update { $0.overrides["terminal.attach"] = nil }
        await waitUntil("demotion succeeds after backoff") {
            server.recordedFrames().contains { $0.channel == active && $0.kind == .close }
        }
    }

    func testRefusedActivationWaitsBeforeRetrying() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.updateTerminalHost(theme: theme, focused: false)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("watching") { attachedServer() != nil }
        core.update { $0.overrides["terminal.attach"] = { _ in nil } }
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("first refusal") { core.callsTo("terminal.attach").count >= 2 }
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(core.callsTo("terminal.attach").count, 2)
        core.update { $0.overrides["terminal.attach"] = nil }
        await waitUntil("retry succeeds") { core.callsTo("terminal.attach").count >= 3 }
    }

    func testReleaseOfASwallowedPressStaysLocalAfterPromotion() async throws {
        core.initialPaintForAttach = { params in
            let modes = params["observe"] as? Bool == false ? "\u{1b}[?1000h\u{1b}[?1006h" : ""
            return Data("\u{18}\u{1b}[!p\(modes)\u{1b}[?9001l".utf8)
        }
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.updateTerminalHost(theme: theme, focused: false)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("watching") { attachedServer() != nil && store.surface != nil }
        let (server, watching) = try XCTUnwrap(attachedServer())
        server.send(Data((1...90).map { "line \($0)" }.joined(separator: "\r\n").utf8), on: watching)
        await waitUntil("output drawn") { store.surface?.cells.row(0).first?.symbol == "l" }
        let stream = try XCTUnwrap(store.surfaceStream)
        XCTAssertTrue(stream.sendInput(.mouse(.init(kind: .scrollUp, column: 0, row: 0, modifiers: 0, lines: 10)), to: "t1"))
        server.send(Data("\u{1b}[?1000h\u{1b}[?1006h".utf8), on: watching)
        await waitUntil("mouse reporting") { store.surface?.mouseReportingPaneIDs.contains("t1") == true }
        XCTAssertTrue(stream.sendInput(.mouse(.init(kind: .down(0), column: 2, row: 1, modifiers: 0, lines: 1)), to: "t1"))
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("promoted") { server.recordedFrames().contains { $0.channel == watching && $0.kind == .close } }
        store.sendMouse(.init(kind: .up(0), column: 2, row: 1, modifiers: 0, lines: 1), to: "t1")
        store.sendText("after", to: "t1")
        await waitUntil("input flushed") { server.recordedFrames().contains { $0.payload == Data("after".utf8) } }
        XCTAssertFalse(server.recordedFrames().contains { $0.payload == Data("\u{1b}[<0;3;2m".utf8) })
    }

    /// A click into a watching pane can come before the window's activation, like keys: it is
    /// kept and sent once the pane attaches actively.
    func testAClickBeforeTheActivationIsNotLost() async throws {
        core.terminals = [CoreTerminal(address: "t1", argv: ["/bin/zsh"], cols: 8, rows: 8, cwd: "/src/app")]
        core.initialPaintForAttach = { params in
            let modes = params["observe"] as? Bool == false ? "\u{1b}[?1000h\u{1b}[?1006h" : ""
            return Data("\u{18}\u{1b}[!p\(modes)\u{1b}[?9001l".utf8)
        }
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.requiresSurfaceForInput = true
        store.updateTerminalHost(theme: theme, focused: false)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("watching") { core.callsTo("terminal.attach").last?.params["observe"] as? Bool == true }
        let (server, watching) = try XCTUnwrap(attachedServer())
        await waitUntil("surface") { store.surface?.paneIDs == ["t1"] }
        // The program reports clicks (SGR), as vim with `mouse=a` does.
        server.send(Data("\u{1b}[?1000h\u{1b}[?1006hvim".utf8), on: watching)
        await waitUntil("reporting") { store.surface.map { $0.cells.row(0).prefix(3).map(\.symbol).joined() } == "vim" }
        let press = Data("\u{1b}[<0;21;2M".utf8)
        store.sendMouse(HerdrMouseEvent(kind: .down(0), column: 20, row: 1, modifiers: 0, lines: 0), to: "t1")
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertFalse(server.recordedFrames().contains { $0.kind == .data })
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("the click reaches the active stream") {
            self.core.connections.contains { server in
                server.recordedFrames().contains { $0.channel != watching && $0.kind == .data && $0.payload == press }
            }
        }
        XCTAssertEqual(core.callsTo("terminal.attach").last?.params["observe"] as? Bool, false)
    }

    /// A core that sends observers no RESIZE frames: the observer follows `size` events.
    func testAnObserverFollowsSizeEventsWithoutResizeFrames() async throws {
        core.features.removeAll { $0 == "resize_notifications" }
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.requiresSurfaceForInput = true
        store.updateTerminalHost(theme: theme, focused: false)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("watching") { core.callsTo("terminal.attach").last?.params["observe"] as? Bool == true }
        XCTAssertNil(core.callsTo("terminal.attach").last?.params["resize_notifications"], "Not offered, not asked for")
        XCTAssertNil(core.callsTo("terminal.attach").last?.params["display"], "Only the active viewer sets colours and cell size")
        let (server, channel) = try XCTUnwrap(attachedServer())
        await waitUntil("surface") { store.surface?.paneIDs == ["t1"] }
        server.emit(type: "size", terminal: "t1", data: ["cols": 30, "rows": 8])
        try await Task.sleep(nanoseconds: 300_000_000)
        server.send(Data((String(repeating: "x", count: 40) + "|").utf8), on: channel)
        let wrapped = { self.store.surface.map { $0.cells.row(1).prefix(11).map(\.symbol).joined() } }
        await waitUntil("wrapped at Core's 30 columns") { wrapped() == "xxxxxxxxxx|" }
        // The same size again changes nothing: the screen stays, though the program draws nothing.
        server.emit(type: "size", terminal: "t1", data: ["cols": 30, "rows": 8])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(wrapped(), "xxxxxxxxxx|")
        // Any size a peer sets is capped, and a cursor past the pane is not drawn on a neighbour.
        server.emit(type: "size", terminal: "t1", data: ["cols": 65535, "rows": 65535])
        try await Task.sleep(nanoseconds: 300_000_000)
        server.send(Data("\u{1b}[2;900Hz".utf8), on: channel)
        XCTAssertNotNil(store.surface?.cursor, "Shown while inside the pane")
        await waitUntil("cursor past the pane hidden") { self.store.surface != nil && self.store.surface?.cursor == nil }
    }

    func testTheLiveTerminalShowsItsOutputAndTakesTyping() async throws {
        store.requiresSurfaceForInput = true
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let attach = try XCTUnwrap(core.callsTo("terminal.attach").last)
        XCTAssertEqual(attach.params["terminal"] as? String, "t1")
        XCTAssertNotNil(attach.params["display"], "The window's colours answer the program's colour queries")
        XCTAssertEqual(attach.params["history"] as? Int, CoreTerminalPresentation.attachHistory, "Scrollback comes with the attach")
        let (server, channel) = try XCTUnwrap(attachedServer())
        server.send(Data("hello \u{1b}[1mworld\u{1b}[0m".utf8), on: channel)
        await waitUntil("surface") {
            store.surface?.paneIDs == ["t1"] && store.surface.map { $0.cells.row(0).prefix(11).map(\.symbol).joined() } == "hello world"
        }
        let bold = try XCTUnwrap(store.surface?.cells[6, 0])
        XCTAssertEqual(bold.modifier & 1, 1)
        await waitUntil("input ready") { store.inputReady }
        store.sendKey("ctrl+c", to: "t1")
        store.sendText("ls", to: "t1")
        await waitUntil("typed") {
            server.recordedFrames().filter { $0.channel == channel && $0.kind == .data }.map(\.payload) == [Data([3]), Data("ls".utf8)]
        }
        XCTAssertTrue(server.recordedFrames().contains { $0.channel == channel && $0.kind == .facts })
        XCTAssertTrue(core.callsTo("terminal.keys").isEmpty, "Keys go to the attached stream, encoded in wooloo")
        // A program that asks for the mouse gets clicks, encoded for its mode.
        XCTAssertEqual(store.surface?.mouseReportingPaneIDs, [])
        server.send(Data("\u{1b}[?1000h".utf8), on: channel)
        await waitUntil("mouse reporting") { store.surface?.mouseReportingPaneIDs == ["t1"] }
        store.sendMouse(HerdrMouseEvent(kind: .down(0), column: 2, row: 1, modifiers: 0, lines: 1), to: "t1")
        await waitUntil("clicked") {
            server.recordedFrames().contains { $0.channel == channel && $0.kind == .data
                && $0.payload == Data([0x1b, 0x5b, 0x4d, 32, 35, 34]) }
        }
        // Mode 1000 reports no motion: a drag sends nothing, and that is not a failure.
        store.sendMouse(HerdrMouseEvent(kind: .drag(0), column: 3, row: 1, modifiers: 0, lines: 1), to: "t1")
        store.sendText("z", to: "t1")
        await waitUntil("typed after the drag") {
            server.recordedFrames().contains { $0.channel == channel && $0.kind == .data && $0.payload == Data("z".utf8) }
        }
        XCTAssertNil(store.inputError, "A drag the program does not report is not an input failure")
    }

    /// A click while older lines show only returns to the live screen: neither its press nor
    /// its drags and release reach a program that takes the mouse.
    func testAClickThatReturnsToTheLiveScreenIsNotReported() async throws {
        store.requiresSurfaceForInput = true
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let (server, channel) = try XCTUnwrap(attachedServer())
        server.send(Data(((1...200).map { "line \($0)" }.joined(separator: "\r\n")).utf8), on: channel)
        await waitUntil("output") { store.surface.map { $0.cells.row(0).prefix(4).map(\.symbol).joined() } == "line" }
        await waitUntil("input ready") { store.inputReady }
        store.sendMouse(HerdrMouseEvent(kind: .scrollUp, column: 2, row: 1, modifiers: 0, lines: 5), to: "t1")
        try await Task.sleep(nanoseconds: 200_000_000)
        server.send(Data("\u{1b}[?1002h\u{1b}[?1006h".utf8), on: channel)
        await waitUntil("mouse reporting") { store.surface?.mouseReportingPaneIDs == ["t1"] }
        let reports = { server.recordedFrames().filter { $0.channel == channel && $0.kind == .data }.map(\.payload) }
        for kind: HerdrMouseEvent.Kind in [.down(0), .drag(0), .up(0)] {
            store.sendMouse(HerdrMouseEvent(kind: kind, column: 2, row: 1, modifiers: 0, lines: 1), to: "t1")
        }
        store.sendMouse(HerdrMouseEvent(kind: .down(0), column: 3, row: 1, modifiers: 0, lines: 1), to: "t1")
        await waitUntil("the next click is reported") { reports().contains(Data("\u{1b}[<0;4;2M".utf8)) }
        XCTAssertEqual(reports().map { String(decoding: $0, as: UTF8.self) }, ["\u{1b}[<0;4;2M"],
                       "Only the click on the live screen")
    }

    func testASplitTabIsComposedFromItsTerminals() async throws {
        store.requiresSurfaceForInput = true
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("first pane") { store.surface?.paneIDs == ["t1"] }
        store.splitPane("right")
        await waitUntil("both panes") { store.surface?.paneIDs == ["t1", "t2"] }
        // The watcher's snapshot can show both panes before the split's own result selects one.
        await waitUntil("The window follows the new pane") { store.selectedPaneID == "t2" }
        let surface = try XCTUnwrap(store.surface)
        let left = try XCTUnwrap(surface.paneRects["t1"]), right = try XCTUnwrap(surface.paneRects["t2"])
        XCTAssertEqual(left.x + left.width + 1, right.x, "One column of border between them")
        let split = try XCTUnwrap(surface.splits.first)
        XCTAssertEqual(split.direction, .horizontal)
        XCTAssertEqual(split.pos, left.width)
        XCTAssertEqual(surface.cells[split.pos, 0].symbol, "│")
        XCTAssertEqual(core.lock.withLock { () -> Int in
            core.connections.reduce(0) { $0 + $1.attachChannels.count }
        }, 2)
        // Output of the second terminal lands in its half.
        let attaches = core.callsTo("terminal.attach").map { $0.params["terminal"] as? String }
        let index = try XCTUnwrap(attaches.lastIndex(of: "t2"))
        let (server, _) = try XCTUnwrap(attachedServer())
        let channel = core.lock.withLock { server.attachChannels[index] }
        server.send(Data("right side".utf8), on: channel)
        await waitUntil("right output") {
            store.surface.map { s in (0..<10).map { s.cells[right.x + $0, 0].symbol }.joined() } == "right side"
        }
        // Zoom is this window's own: the selected pane fills the tab, the other is detached.
        store.zoomPane()
        await waitUntil("zoomed") { store.surface?.paneRects["t2"]?.width == surface.width }
        XCTAssertEqual(store.surface?.paneRects["t1"]?.width, 0)
        XCTAssertEqual(store.surface?.paneIDs, ["t1", "t2"], "The surface still names every pane of the tab")
        XCTAssertEqual(store.surface?.splits, [])
        XCTAssertEqual(store.session?.layout(of: "tab-t1")?.zoomed, true)
        XCTAssertFalse(core.lock.withLock { () -> Bool in
            let document = core.documents[HerdrAppStructure.documentName]?.value
            return (try? JSONSerialization.data(withJSONObject: document ?? [:])).map { String(decoding: $0, as: UTF8.self) }?
                .contains("zoom") ?? false
        }, "Zoom is not written to the shared document")
        store.zoomPane()
        await waitUntil("unzoomed") { store.surface?.paneRects["t1"]?.width == left.width }
        // A dragged split moves at once and is written to the document once it rests.
        store.setSplitRatio(path: [], ratio: 0.25)
        await waitUntil("moved split") { (store.surface?.paneRects["t1"]?.width ?? 0) < left.width }
        // Unfiled's arrangement is wooloo's alone, so it is not in the app's document.
        await waitUntil("written ratio") {
            self.core.lock.withLock {
                CoreStructure.decodeUnfiled(self.core.documents[CoreStructure.sharedMetadataDocumentName]?.value ?? nil)
                    .tabs.first?.root
            } == .split(.right, ratio: 0.25, first: .terminal("t1"), second: .terminal("t2"))
        }
    }

    /// The split's event brings the watcher a snapshot read after the split's own one; shown first,
    /// it must not cost the split its focus on the new pane.
    func testASplitFollowsTheNewPaneWhenTheWatchersSnapshotComesFirst() async throws {
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("first pane") { store.surface?.paneIDs == ["t1"] }
        let core: FakeCore = self.core
        // Every connection that follows events waits, and so does the snapshot the split reads
        // once it has written the arrangement: a `terminal.list` after its `doc.set`.
        let runs = core.callsTo("terminal.run").count
        func readsAfterWrite(_ methods: [String]) -> Bool {
            guard let write = methods.lastIndex(of: "doc.set"), let run = methods.lastIndex(of: "terminal.run") else { return false }
            return write > run
        }
        let followers = core.lock.withLock { () -> [FakeCoreServer] in
            let followers = core.connections.filter { $0.eventsChannel != nil }
            for server in followers { server.holdsEvents = true }
            core.holdReplyIf = { [unowned core] call in
                call.method == "terminal.list" && core.calls.filter { $0.method == "terminal.run" }.count > runs
                    && readsAfterWrite(core.calls.map(\.method))
            }
            return followers
        }
        XCTAssertFalse(followers.isEmpty)
        store.splitPane("right")
        // The split runs on a connection of its own: the one that started the new terminal.
        await waitUntil("the split reads its snapshot") {
            core.lock.withLock {
                core.connections.contains { server in
                    let methods = server.methods
                    guard methods.contains("terminal.run"), readsAfterWrite(methods),
                          let write = methods.lastIndex(of: "doc.set") else { return false }
                    return methods[(write + 1)...].contains("terminal.list")
                }
            }
        }
        core.update { $0.holdReplyIf = nil }
        for server in followers { server.releaseEvents() }
        await waitUntil("the watcher's snapshot is shown") { store.snapshot?.panes.contains { $0.paneID == "t2" } == true }
        XCTAssertEqual(store.selectedPaneID, "t1", "The split's own result has not come yet")
        for server in core.lock.withLock({ core.connections }) { server.releaseReplies() }
        await waitUntil("The window follows the new pane") { store.selectedPaneID == "t2" }
    }

    /// When the shown tab goes away, the window moves to another tab and its remembered pane:
    /// that pane, which takes the typing, also shows the cursor.
    func testTheTabShownAfterAClosedOneFocusesTheRememberedPane() async throws {
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("first pane") { store.surface?.paneIDs == ["t1"] }
        store.splitPane("right")
        await waitUntil("both panes") { store.surface?.paneIDs == ["t1", "t2"] && store.surface?.focusedPaneID == "t2" }
        store.createTab(cwd: "/src")
        await waitUntil("new tab") { store.session?.tabs.count == 2 && store.selectedTabID != "tab-t1" }
        let created = try XCTUnwrap(store.selectedTabID)
        let shell = try XCTUnwrap(store.snapshot?.panes.first { $0.tabID == created }?.paneID)
        await waitUntil("new tab shown") { store.surface?.paneIDs == [shell] }
        core.update { $0.terminals.removeAll { $0.address == shell } }
        for server in core.connections where server.eventsChannel != nil { server.emit(type: "removed", terminal: shell) }
        await waitUntil("back on the split tab") { store.selectedTabID == "tab-t1" }
        if store.selectedTabID != "tab-t1" {
            XCTFail("selected \(String(describing: store.selectedTabID)), tabs \(String(describing: store.snapshot?.tabs.map(\.tabID))), "
                + "panes \(String(describing: store.snapshot?.panes.map(\.paneID))), removed \(shell)")
        }
        await waitUntil("split tab shown, now \(String(describing: store.surface?.paneIDs))") { store.surface?.paneIDs == ["t1", "t2"] }
        XCTAssertEqual(store.selectedPaneID, "t2")
        await waitUntil("cursor in the remembered pane") { store.surface?.focusedPaneID == "t2" }
    }

    func testFindInTerminalHighlightsTheMatch() async throws {
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let (server, channel) = try XCTUnwrap(attachedServer())
        server.send(Data("alpha\r\nbeta\r\n".utf8), on: channel)
        await waitUntil("output") { store.surface.map { $0.cells.row(1).prefix(4).map(\.symbol).joined() } == "beta" }
        XCTAssertTrue(store.findsInTerminal)
        let result = await store.findInTerminal("beta", older: true)
        XCTAssertEqual(result, TerminalFindResult(index: 1, total: 1))
        let colors = FindColors(WoolooTheme.named(WoolooTheme.fallbackID))
        await waitUntil("highlight") { store.surface?.cells[0, 1].background == colors.selectedBackground }
        XCTAssertEqual(store.surface?.cells[3, 1].background, colors.selectedBackground)
        XCTAssertNotEqual(store.surface?.cells[4, 1].background, colors.selectedBackground, "Only the match")
        let missing = await store.findInTerminal("gamma", older: true)
        XCTAssertNil(missing)
        await waitUntil("no highlight") { store.surface?.cells[0, 1].background != colors.selectedBackground }
        store.endTerminalFind()
        // Closing the bar while a find is still queued: that find, if it begins afterwards,
        // leaves no highlight.
        let queued = Task { await store.findInTerminal("beta", older: true) }
        await Task.yield()
        store.endTerminalFind()
        let late = await queued.value
        XCTAssertNil(late)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNotEqual(store.surface?.cells[0, 1].background, colors.selectedBackground)
    }

    /// A query with no match still reads "No results", from a complete status with no matches.
    func testAQueryWithNoMatchReadsNoResults() async throws {
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let (server, channel) = try XCTUnwrap(attachedServer())
        server.send(Data("alpha beta\r\n".utf8), on: channel)
        await waitUntil("output") { store.surface.map { $0.cells.row(0).prefix(5).map(\.symbol).joined() } == "alpha" }
        _ = await store.findInTerminal("zzz-not-there", older: true)
        let status = store.terminalFindStatus()
        XCTAssertEqual(status, TerminalFindStatus(total: 0, index: nil, complete: true))
        XCTAssertEqual(TerminalFindStatus.label(status, searched: true), "No results")
    }

    /// Searching sends nothing to the program: no typed bytes, no focus frame, no reply.
    func testFindingSendsNothingToTheProgram() async throws {
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let (server, channel) = try XCTUnwrap(attachedServer())
        server.send(Data("alpha beta\r\n".utf8), on: channel)
        await waitUntil("output") { store.surface.map { $0.cells.row(0).prefix(5).map(\.symbol).joined() } == "alpha" }
        try await Task.sleep(for: .milliseconds(300))
        let isSignal = { (frame: CoreFrame) in frame.kind == .data || frame.kind == .focus }
        let before = server.recordedFrames().filter(isSignal).count
        for query in ["a", "al", "alpha", "zzz"] { _ = await store.findInTerminal(query, older: true) }
        _ = store.terminalFindStatus()
        _ = store.terminalSearchedLines()
        store.endTerminalFind()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.recordedFrames().filter(isSignal).count, before, "Find writes nothing to Core")
    }

    /// A theme change repaints the highlighted cells in the new theme's colours.
    func testAThemeChangeRepaintsTheHighlight() async throws {
        let first = WoolooTheme.named(WoolooTheme.fallbackID)!
        let second = try XCTUnwrap(WoolooTheme.all.first { $0.isDark != first.isDark })
        store.updateTerminalHost(theme: first, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let (server, channel) = try XCTUnwrap(attachedServer())
        server.send(Data("alpha\r\n".utf8), on: channel)
        await waitUntil("output") { store.surface.map { $0.cells.row(0).prefix(5).map(\.symbol).joined() } == "alpha" }
        _ = await store.findInTerminal("alpha", older: true)
        await waitUntil("first theme") { store.surface?.cells[0, 0].background == FindColors(first).selectedBackground }
        store.updateTerminalHost(theme: second, focused: true)
        await waitUntil("second theme") { store.surface?.cells[0, 0].background == FindColors(second).selectedBackground }
    }

    /// A match that ends on a wide character covers its second cell too.
    func testAMatchOnAWideCharacterCoversItsSecondCell() async throws {
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let (server, channel) = try XCTUnwrap(attachedServer())
        server.send(Data("x \u{65E5}\u{672C} y\r\n日 z".utf8), on: channel)
        await waitUntil("output") { store.surface.map { $0.cells.row(0).prefix(2).map(\.symbol).joined() } == "x " }
        let colors = FindColors(WoolooTheme.named(WoolooTheme.fallbackID))
        _ = await store.findInTerminal("日", older: true)
        await waitUntil("selected") { store.surface?.cells[0, 1].background == colors.selectedBackground }
        XCTAssertEqual(store.surface?.cells[1, 1].background, colors.selectedBackground, "the spacer of the selected match")
        XCTAssertEqual(store.surface?.cells[3, 0].background, colors.matchBackground, "and of the other")
        XCTAssertNotEqual(store.surface?.cells[4, 0].background, colors.matchBackground, "but not the next character")
    }

    /// With the bar open, a wheel scroll that brings other matches into view changes what is drawn,
    /// though no output arrived.
    func testAWheelScrollWithTheBarOpenMovesTheHighlights() async throws {
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let (server, channel) = try XCTUnwrap(attachedServer())
        let text = (1...120).map { $0 % 40 == 0 ? "mark \($0)" : "line \($0)" }.joined(separator: "\r\n")
        server.send(Data(text.utf8), on: channel)
        await waitUntil("output") { (store.surface?.cells.rows ?? []).contains { $0.prefix(8).map(\.symbol).joined() == "mark 120" } }
        let colors = FindColors(WoolooTheme.named(WoolooTheme.fallbackID))
        _ = await store.findInTerminal("mark", older: true)
        let rowsMarked = { () -> [Int] in
            (self.store.surface?.cells.rows ?? []).indices.filter {
                let background = self.store.surface?.cells.rows[$0][0].background
                return background == colors.matchBackground || background == colors.selectedBackground
            }
        }
        let rowsWithTheQuery = { () -> [Int] in
            (self.store.surface?.cells.rows ?? []).indices.filter {
                self.store.surface?.cells.rows[$0].prefix(4).map(\.symbol).joined() == "mark"
            }
        }
        await waitUntil("the rows with the query are the rows drawn") { !rowsMarked().isEmpty && rowsMarked() == rowsWithTheQuery() }
        let before = rowsWithTheQuery()
        let stream = try XCTUnwrap(store.surfaceStream)
        for _ in 0..<3 { _ = stream.sendInput(.mouse(.init(kind: .scrollUp, column: 0, row: 0, modifiers: 0, lines: 10)), to: "t1") }
        await waitUntil("the highlights follow the scroll") { rowsWithTheQuery() != before && rowsMarked() == rowsWithTheQuery() }
        XCTAssertEqual(rowsMarked(), rowsWithTheQuery())
        XCTAssertFalse(rowsMarked().isEmpty)
    }

    /// All matches in view are drawn in the match colour and the selected one in its own; ending the
    /// search takes them away.
    func testAllMatchesInViewAreHighlightedAndTheSelectedOneIsDistinct() async throws {
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let (server, channel) = try XCTUnwrap(attachedServer())
        server.send(Data("cat\r\ndog cat\r\n\u{1b}[7mcat\u{1b}[0m".utf8), on: channel)
        await waitUntil("output") { store.surface.map { $0.cells.row(2).prefix(3).map(\.symbol).joined() } == "cat" }
        let colors = FindColors(WoolooTheme.named(WoolooTheme.fallbackID))
        _ = await store.findInTerminal("cat", older: true)
        // Newest first: the third line is selected; the other two are plain matches.
        await waitUntil("selected") { store.surface?.cells[0, 2].background == colors.selectedBackground }
        let cells = try XCTUnwrap(store.surface?.cells)
        XCTAssertEqual(cells[0, 0].background, colors.matchBackground)
        XCTAssertEqual(cells[4, 1].background, colors.matchBackground)
        XCTAssertEqual(cells[4, 1].foreground, colors.matchForeground)
        XCTAssertNotEqual(cells[0, 1].background, colors.matchBackground, "dog is not a match")
        XCTAssertEqual(cells[2, 2].modifier & 64, 0, "A reversed cell no longer swaps the colours")
        store.endTerminalFind()
        await waitUntil("plain again") { store.surface?.cells[0, 0].background != colors.matchBackground }
    }

    /// A find in one pane ends the search in the others, which would go on following output.
    func testAFindInAnotherPaneEndsTheFirstPanesSearch() async throws {
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("first pane") { store.surface?.paneIDs == ["t1"] }
        _ = await store.findInTerminal("prompt", older: true)
        let presentation = try XCTUnwrap(store.surfaceStream as? CoreTerminalPresentation)
        XCTAssertTrue(presentation.isSearching(in: "t1"))
        store.splitPane("right")
        await waitUntil("second pane focused") { store.surface?.paneIDs == ["t1", "t2"] && store.selectedPaneID == "t2" }
        _ = await store.findInTerminal("prompt", older: true)
        XCTAssertTrue(presentation.isSearching(in: "t2"))
        XCTAssertFalse(presentation.isSearching(in: "t1"))
    }

    /// The search lives in the emulator: when the pane is attached again (here, the window becomes
    /// active), the old emulator's search ends and the new one searches once its paint is over.
    func testASearchStartsAgainWhenItsPaneIsAttachedAgain() async throws {
        core.initialPaint = Data("\u{18}\u{1b}[!p\u{1b}[?2004l needle one\r\n needle two\u{1b}[?9001l".utf8)
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.updateTerminalHost(theme: theme, focused: false)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("painted") { store.surface.map { $0.cells.row(0).map(\.symbol).joined().contains("needle") } == true }
        let found = await store.findInTerminal("needle", older: true)
        XCTAssertEqual(found, TerminalFindResult(index: 1, total: 2))
        let presentation = try XCTUnwrap(store.surfaceStream as? CoreTerminalPresentation)
        let old = try XCTUnwrap(presentation.withEmulator("t1") { $0 })
        XCTAssertTrue(old.isSearching)
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("attached again") { core.callsTo("terminal.attach").count == 2 }
        await waitUntil("old search ended") { !old.isSearching }
        await waitUntil("the search runs on the new attachment") {
            presentation.findStatus(in: "t1") == TerminalFindStatus(total: 2, index: 1, complete: true)
        }
        // Ended by the bar, it does not come back.
        store.endTerminalFind()
        XCTAssertNil(presentation.findStatus(in: "t1"))
    }

    // MARK: A new find's deeper attach (#483)

    /// A paint of `lines` lines, every tenth holding "needle", whose size depends on the history the attach asked for.
    private func paintsByDepth(shallow: Int = 100, deep: Int = 3000) {
        let printed = (0..<deep).map { $0 % 10 == 0 ? "needle \($0)" : "line \($0)" }
        func paint(_ lines: Int) -> Data { FakeCore.paint(lines: Array(printed.suffix(lines)), history: lines, rows: 30) }
        let (shallowPaint, deepPaint) = (paint(shallow), paint(deep))
        core.initialPaintForAttach = { params in
            (params["history"] as? Int ?? 0) >= CoreFindWidening.history ? deepPaint : shallowPaint
        }
    }

    private func deepAttaches() -> Int {
        core.callsTo("terminal.attach").filter { ($0.params["history"] as? Int ?? 0) >= CoreFindWidening.history }.count
    }

    /// The search goes on in the deeper attachment, and the note says how far it now reaches.
    func testTheSearchContinuesOnTheDeeperAttachmentAndTheNoteReadsTheNewReach() async throws {
        paintsByDepth()
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        // The lines are in the emulator before the store has the first surface, and until then a find does nothing.
        await waitUntil("painted and shown") { store.findsInTerminal && (store.terminalSearchedLines() ?? 0) > 100 }
        let first = await store.findInTerminal("needle", older: true)
        XCTAssertEqual(first?.total, 10)
        let reach = try XCTUnwrap(store.terminalSearchedLines())
        XCTAssertLessThan(reach, 2000)
        store.widenTerminalFindHistory()
        await waitUntil("the deeper attachment is shown") { (self.store.terminalSearchedLines() ?? 0) > 2000 }
        await waitUntil("the search runs on it") {
            self.store.terminalFindStatus() == TerminalFindStatus(total: 300, index: 1, complete: true)
        }
        let lines = try XCTUnwrap(store.terminalSearchedLines())
        XCTAssertEqual(TerminalFindBar.reachNote(status: store.terminalFindStatus(), lines: lines),
                       "Searched the last \(lines.formatted(.number)) lines")
        XCTAssertGreaterThan(lines, reach)
        XCTAssertEqual(deepAttaches(), 1)
    }

    /// Over SSH too (#561): the screen first, then all that core keeps. The bar searches meanwhile, and then says how far it reached.
    func testAFindInAPaneOfAnSSHCoreReachesAllThatCoreKeeps() async throws {
        core.greeting = [CoreTarget.banner]
        HerdrStore.makeCoreBackend = { [core] _, machine in
            CoreSessionBackend(target: CoreTarget(executable: "/fake/ssh", arguments: [machine?.target ?? ""], banner: CoreTarget.banner),
                               makeTransport: { _ in core!.connect() })
        }
        let printed = (0..<3000).map { $0 % 10 == 0 ? "needle \($0)" : "line \($0)" }
        core.initialPaintForAttach = { FakeCore.paint(lines: printed, history: $0["history"] as? Int ?? 0, rows: 30) }
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        let remote = HerdrStore()
        defer { remote.stop() }
        remote.updateTerminalHost(theme: theme, focused: true)
        remote.connect(toCore: "wooloo-ui-test",
                       machine: HerdrMachineProfile(id: "dev", label: "Dev", target: "dev-host", session: "wooloo-ui-test", enabled: true))
        remote.setPresentationActive(true)
        await waitUntil("connected") { remote.isConnected }
        remote.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("painted") { remote.findsInTerminal && (remote.terminalSearchedLines() ?? 0) >= 30 }
        XCTAssertEqual(core.callsTo("terminal.attach").first?.params["history"] as? Int, 0)
        remote.widenTerminalFindHistory()
        _ = await remote.findInTerminal("needle", older: true)
        await waitUntil("the search runs on all of it") {
            remote.terminalFindStatus() == TerminalFindStatus(total: 300, index: 1, complete: true)
        }
        XCTAssertEqual(deepAttaches(), 1)
        let lines = try XCTUnwrap(remote.terminalSearchedLines())
        XCTAssertGreaterThan(lines, 2900)
        XCTAssertEqual(TerminalFindBar.reachNote(status: remote.terminalFindStatus(), lines: lines),
                       "Searched the last \(lines.formatted(.number)) lines")
    }

    /// Nothing but a new find asks: a pane change and the connection becoming established do not.
    func testAPaneChangeAndAnEstablishedConnectionDoNotAskForADeeperAttach() async throws {
        paintsByDepth()
        core.terminals = [CoreTerminal(address: "t1", cols: 100, rows: 30), CoreTerminal(address: "t2", cols: 100, rows: 30)]
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("painted") { (store.terminalSearchedLines() ?? 0) > 100 }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t2", paneID: "t2")
        await waitUntil("t2 painted") { (store.terminalSearchedLines() ?? 0) > 100 && core.callsTo("terminal.attach").count >= 2 }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(deepAttaches(), 0)
        store.widenTerminalFindHistory()
        await waitUntil("a new find asks") { self.deepAttaches() == 1 }
    }

    /// A restart that was put off on its way (the bar closed, or the query changed) does nothing when it
    /// finally runs.
    func testAPutOffRestartNeverOvertakesTheBarsSearch() async throws {
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let (server, channel) = try XCTUnwrap(attachedServer())
        server.send(Data("foo\r\nfoob\r\n".utf8), on: channel)
        await waitUntil("output") { store.surface.map { $0.cells.row(1).prefix(4).map(\.symbol).joined() } == "foob" }
        let presentation = try XCTUnwrap(store.surfaceStream as? CoreTerminalPresentation)
        let run = { (query: String, request: UInt64) async -> TerminalFindResult? in
            await BlockingWork.run { presentation.restartFind(query, in: "t1", request: request) }
        }
        // Query changed: the restart asks for "foo" after the bar moved on to "foob".
        _ = await store.findInTerminal("foob", older: true)
        let late = await run("foo", 1_000)
        XCTAssertNil(late)
        XCTAssertEqual(presentation.findStatus(in: "t1")?.total, 1, "Still the bar's search for foob")
        // Ended: the restart begins no search.
        store.endTerminalFind()
        let after = await run("foob", 1_001)
        XCTAssertNil(after)
        XCTAssertFalse(presentation.isSearching(in: "t1"))
        XCTAssertNil(presentation.findStatus(in: "t1"))
    }

    /// Between the attach and the end of its paint the window's search is in progress, never "No results".
    /// Two attaches in a row (focus lost and back) still end in one finished search.
    func testTheSearchReadsAsInProgressUntilTheNewPaintEnds() async throws {
        core.initialPaint = Data("\u{18}\u{1b}[!p\u{1b}[?2004l needle one\u{1b}[?9001l".utf8)
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.updateTerminalHost(theme: theme, focused: false)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("painted") { store.surface.map { $0.cells.row(0).map(\.symbol).joined().contains("needle") } == true }
        _ = await store.findInTerminal("needle", older: true)
        let presentation = try XCTUnwrap(store.surfaceStream as? CoreTerminalPresentation)
        // The next paint never ends.
        core.initialPaint = Data("\u{1b}[!p needle".utf8)
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("attached again") { core.callsTo("terminal.attach").count == 2 }
        await waitUntil("in progress") {
            presentation.findStatus(in: "t1") == TerminalFindStatus(total: 0, index: nil, complete: false)
        }
        XCTAssertEqual(TerminalFindStatus.label(presentation.findStatus(in: "t1"), searched: true), "Searching…")
        store.endTerminalFind()
        XCTAssertNil(presentation.findStatus(in: "t1"), "Ending the search ends the wait")
    }

    func testTwoReattachesInARowEndInOneFinishedSearch() async throws {
        core.initialPaint = Data("\u{18}\u{1b}[!p\u{1b}[?2004l needle one\u{1b}[?9001l".utf8)
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.updateTerminalHost(theme: theme, focused: false)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("painted") { store.surface.map { $0.cells.row(0).map(\.symbol).joined().contains("needle") } == true }
        _ = await store.findInTerminal("needle", older: true)
        let presentation = try XCTUnwrap(store.surfaceStream as? CoreTerminalPresentation)
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("attached again") { core.callsTo("terminal.attach").count == 2 }
        store.updateTerminalHost(theme: theme, focused: false)
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("finished") {
            presentation.findStatus(in: "t1") == TerminalFindStatus(total: 1, index: 1, complete: true)
        }
    }

    /// The bar searches as soon as the selected pane changes, which can be before that pane is attached: the search starts at the end of
    /// its paint, instead of reading "Searching…" for good.
    func testAFindInAPaneThatIsNotAttachedYetStartsWhenItsPaintEnds() async throws {
        core.initialPaint = Data("\u{18}\u{1b}[!p\u{1b}[?2004l needle one\u{1b}[?9001l".utf8)
        core.terminals = [CoreTerminal(address: "t1", cols: 100, rows: 30), CoreTerminal(address: "t2", cols: 100, rows: 30)]
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("painted") { store.surface.map { $0.cells.row(0).map(\.symbol).joined().contains("needle") } == true }
        let (server, _) = try XCTUnwrap(attachedServer())
        core.update { $0.heldReplies = ["terminal.attach"] }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t2", paneID: "t2")
        await waitUntil("t2 is being attached") {
            core.callsTo("terminal.attach").contains { $0.params["terminal"] as? String == "t2" }
        }
        XCTAssertTrue(store.findsInTerminal, "The window still shows the other tab")
        let early = await store.findInTerminal("needle", older: true)
        XCTAssertNil(early)
        XCTAssertNil(store.terminalFindStatus(), "Nothing is attached to search")
        core.update { $0.heldReplies = [] }
        server.releaseReplies()
        await waitUntil("the search ran on t2") {
            store.terminalFindStatus() == TerminalFindStatus(total: 1, index: 1, complete: true)
        }
    }

    /// Hiding the pane (another tab, a zoom, the panel toggled) keeps the window's search, which reads as nothing
    /// (no status), and starts again at the next attach; a pane that leaves the tree ends it.
    func testHidingThePaneKeepsTheSearchAndTheNextAttachStartsItAgain() async throws {
        core.initialPaint = Data("\u{18}\u{1b}[!p\u{1b}[?2004l needle one\u{1b}[?9001l".utf8)
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("painted") { store.surface.map { $0.cells.row(0).map(\.symbol).joined().contains("needle") } == true }
        _ = await store.findInTerminal("needle", older: true)
        let presentation = try XCTUnwrap(store.surfaceStream as? CoreTerminalPresentation)
        let finished = TerminalFindStatus(total: 1, index: 1, complete: true)
        // The panel toggled.
        let window = ObjectIdentifier(self)
        store.setTerminalPanelVisible(false, in: window)
        await waitUntil("hidden, nothing attached") { presentation.withEmulator("t1") { _ in 0 } == nil }
        XCTAssertNil(presentation.findStatus(in: "t1"), "hidden: no status, so the bar shows nothing and not No results")
        store.setTerminalPanelVisible(true, in: window)
        await waitUntil("searched again after the panel returned") { presentation.findStatus(in: "t1") == finished }
        // Another tab, and back.
        store.createTab()
        await waitUntil("another tab shown") { store.surface?.paneIDs.contains("t1") == false }
        store.select(tabID: "tab-t1")
        await waitUntil("searched again after the tab returned") { presentation.findStatus(in: "t1") == finished }
        store.endTerminalFind()
        XCTAssertNil(presentation.findStatus(in: "t1"))
    }

    func testAZoomThatHidesThePaneKeepsItsSearchUntilTheBarMovesOn() async throws {
        core.initialPaint = Data("\u{18}\u{1b}[!p\u{1b}[?2004l needle one\u{1b}[?9001l".utf8)
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("first pane") { store.surface?.paneIDs == ["t1"] }
        store.splitPane("right")
        await waitUntil("second pane focused") { store.surface?.paneIDs == ["t1", "t2"] && store.selectedPaneID == "t2" }
        store.select(paneID: "t1")
        await waitUntil("first pane selected") { store.selectedPaneID == "t1" }
        let found = await store.findInTerminal("needle", older: true)
        XCTAssertNotNil(found)
        let presentation = try XCTUnwrap(store.surfaceStream as? CoreTerminalPresentation)
        let finished = TerminalFindStatus(total: 1, index: 1, complete: true)
        // The zoom of the other pane hides this one, whose search is kept, and reads as in progress.
        store.select(paneID: "t2")
        store.zoomPane()
        await waitUntil("t1 hidden") { presentation.withEmulator("t1") { _ in 0 } == nil }
        XCTAssertNil(presentation.findStatus(in: "t1"))
        // The bar moves to the selected pane, as its onChange(paneID) does: that is a new search there.
        _ = await store.findInTerminal("needle", older: true)
        XCTAssertNil(presentation.findStatus(in: "t1"), "The window's search is on t2 now")
        XCTAssertTrue(presentation.isSearching(in: "t2"))
        store.zoomPane()
        await waitUntil("t1 shown again") { presentation.withEmulator("t1") { _ in 0 } != nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(presentation.findStatus(in: "t1"), "and t1 starts nothing")
        _ = finished
    }

    func testAnInactiveWindowWatchesUntilItIsActive() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.requiresSurfaceForInput = true
        store.updateTerminalHost(theme: theme, focused: false)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let watching = try XCTUnwrap(core.callsTo("terminal.attach").last)
        XCTAssertEqual(watching.params["observe"] as? Bool, true, "A window behind others only watches")
        XCTAssertEqual(watching.params["resize_notifications"] as? Bool, true)
        let (server, channel) = try XCTUnwrap(attachedServer())
        await waitUntil("surface") { store.surface?.paneIDs == ["t1"] }
        server.send(Data("watched".utf8), on: channel)
        let firstRow = { self.store.surface.map { $0.cells.row(0).prefix(7).map(\.symbol).joined() } }
        // Data sent before the presentation routes its channel would be lost, so the surface comes first.
        await waitUntil("the first row is the output sent") { firstRow() == "watched" }
        XCTAssertEqual(firstRow(), "watched")
        server.sendResize(cols: 30, rows: 8, on: channel)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(server.recordedFrames().contains { $0.channel == channel && $0.kind == .resize },
                       "An observer never sizes the terminal")
        store.updateTerminalHost(theme: theme, focused: true)
        // Typed at once, before the active attach replaces the observer: held, then sent on it.
        store.sendText("now", to: "t1")
        await waitUntil("typed into the active stream") {
            self.core.connections.contains { server in
                server.recordedFrames().contains { $0.channel != channel && $0.kind == .data && $0.payload == Data("now".utf8) }
            }
        }
        XCTAssertNil(store.inputError)
        await waitUntil("active again") {
            core.callsTo("terminal.attach").count == 2 && core.callsTo("terminal.attach").last?.params["observe"] as? Bool == false
        }
        await waitUntil("old stream closed") {
            server.recordedFrames().contains { $0.channel == channel && $0.kind == .close }
        }
    }

    func testShowingADoneTurnMarksItSeenOnlyInFrontOfSomeone() async throws {
        core.terminals = [CoreTerminal(address: "t1", argv: ["claude"], cols: 100, rows: 30, cwd: "/src/app",
                                       status: CoreStatus(state: "done", app: "claude", msg: nil, title: nil), turn: 4)]
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("drawn") { store.surface?.paneIDs == ["t1"] }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(core.callsTo("terminal.label").isEmpty, "Not seen while the window's terminal is not focused")
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        await waitUntil("seen") {
            core.callsTo("terminal.label").contains { ($0.params["labels"] as? [String: String]) == ["herdr.seen": "4"] }
        }
    }

    func testPinnedAgentsListFirstAndAnUnreadTurnStaysUnread() async throws {
        let idle = CoreStatus(state: "idle", app: "claude", msg: nil, title: nil)
        core.terminals = [CoreTerminal(address: "t1", argv: ["claude"], cols: 100, rows: 30, cwd: "/src/app",
                                       labels: ["herdr.seen": "3"], status: idle, turn: 3),
                          CoreTerminal(address: "t2", argv: ["codex"], cols: 100, rows: 30, cwd: "/src/app",
                                       status: idle, turn: 0)]
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        await waitUntil("connected") { store.isConnected }
        XCTAssertEqual(store.visibleAgents(inSelectedSpaceOnly: false).map(\.paneID), ["t1", "t2"])
        store.setAgentPinned("t2", true)
        await waitUntil("pinned first") { store.visibleAgents(inSelectedSpaceOnly: false).map(\.paneID) == ["t2", "t1"] }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("drawn") { store.surface?.paneIDs == ["t1"] }
        store.markAgentUnread("t1")
        await waitUntil("unread") { store.session?.agents.first { $0.paneID == "t1" }?.state == .done }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(core.callsTo("terminal.label").contains { ($0.params["labels"] as? [String: String]) == ["herdr.seen": "3"] },
                       "The pane on screen is not marked seen again at once")
    }

    func testCellsUseHerdrsSurfaceEncoding() {
        let cell = CoreTerminalPresentation.cell(TerminalCell(text: "界", foreground: TerminalRGB(255, 128, 0),
                                                               background: nil, style: [.bold, .underline, .inverse],
                                                               width: .wide))
        XCTAssertEqual(cell.symbol, "界")
        XCTAssertEqual(cell.foreground, 0x02FF_8000)
        XCTAssertEqual(cell.background, 0)
        XCTAssertEqual(cell.modifier, 1 | 8 | 64)
        XCTAssertFalse(cell.skip)
        XCTAssertTrue(CoreTerminalPresentation.cell(TerminalCell(width: .spacer)).skip)
        XCTAssertEqual(CoreTerminalPresentation.cell(TerminalCell()).symbol, " ")
        XCTAssertEqual(CoreTerminalPresentation.row([TerminalCell(text: "a")], width: 3).map(\.symbol), ["a", " ", " "])
    }

    func testAMissingCoreIsReportedWithoutStartingAnything() async throws {
        HerdrStore.makeCoreBackend = { _, _ in throw WorkspaceFileError.message("herdr-core (hc) is not installed on this Mac.") }
        store.connect(toCore: "wooloo-ui-test")
        XCTAssertEqual(store.errorMessage, "herdr-core (hc) is not installed on this Mac.")
        XCTAssertFalse(store.isConnected)
    }

    func testTUIConnectionsKeepTheirKeysAndProvider() {
        store.connect(to: "agents", remember: false, startImmediately: false)
        XCTAssertEqual(store.backendKind, .tui)
        XCTAssertEqual(store.contextID, "agents")
        XCTAssertNotNil(store.presentationProvider)
    }

    func testScrollbackTextWorksAcrossScrollAndReattach() async throws {
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let (server, channel) = try XCTUnwrap(attachedServer())
        let lines = (1...60).map { "hist \($0)" }.joined(separator: "\r\n")
        server.send(Data(lines.utf8), on: channel)
        await waitUntil("60 rows") { store.surface?.paneScrollback["t1"]?.totalRows == 60 }
        let atBottom = try XCTUnwrap(store.surface?.paneScrollback["t1"])
        XCTAssertGreaterThan(atBottom.topRow, 0)

        store.sendMouse(HerdrMouseEvent(kind: .scrollUp, column: 0, row: 0, modifiers: 0, lines: 15), to: "t1")
        await waitUntil("scrolled up") {
            (self.store.surface?.paneScrollback["t1"]?.topRow ?? atBottom.topRow) <= atBottom.topRow - 15
        }
        let scrolled = try XCTUnwrap(store.surface?.paneScrollback["t1"])
        XCTAssertEqual(scrolled.generation, atBottom.generation)
        let copied = store.selectedTerminalText(in: "t1", generation: scrolled.generation,
                                                fromRow: 1, column: 0, toRow: 2, column: 6)
        XCTAssertEqual(copied, "hist 2\nhist 3")

        // Focusing promotes the observer to an active attach, which bumps generation and rejects stale reads.
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        await waitUntil("active attach") { core.callsTo("terminal.attach").count == 2 }
        await waitUntil("generation bumped") {
            let next = self.store.surface?.paneScrollback["t1"]?.generation
            return next != nil && next != atBottom.generation
        }
        XCTAssertNil(store.selectedTerminalText(in: "t1", generation: scrolled.generation,
                                                fromRow: 1, column: 0, toRow: 2, column: 6))
    }

    /// The wheel, Copy and Select All read what the emulator keeps: with libghostty's own default of
    /// 10,000 bytes that was about 250 lines at 200 columns, not the 2,000 replayed.
    func testTheWheelCopyAndSelectAllReachTheOldLines() async throws {
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("connected") { store.isConnected }
        store.select(workspaceID: CoreStructure.unfiledID, tabID: "tab-t1", paneID: "t1")
        await waitUntil("attached") { attachedServer() != nil }
        let (server, channel) = try XCTUnwrap(attachedServer())
        let lines = (1...2500).map { index in
            let label = String(format: "old %05d ", index)
            return "\u{1b}[3\(1 + index % 6);1m\(label)\u{1b}[0;48;5;\(17 + index % 200)m\(String(repeating: "y", count: 190))\u{1b}[0m"
        }.joined(separator: "\r\n")
        var rest = Data(lines.utf8)
        while !rest.isEmpty {
            let chunk = rest.prefix(32 * 1024)
            rest = rest.dropFirst(chunk.count)
            server.send(Data(chunk), on: channel)
        }
        // The fake core's terminal is 100 columns wide, so each 200-column line takes two rows.
        await waitUntil("5,000 rows") { (store.surface?.paneScrollback["t1"]?.totalRows ?? 0) >= 5000 }
        let state = try XCTUnwrap(store.surface?.paneScrollback["t1"])
        XCTAssertEqual(state.minRow, 0, "Nothing the replay carries is pruned")
        // The wheel goes all the way up.
        store.sendMouse(HerdrMouseEvent(kind: .scrollUp, column: 0, row: 0, modifiers: 0, lines: 6000), to: "t1")
        await waitUntil("at the top") { self.store.surface?.paneScrollback["t1"]?.topRow == 0 }
        // Select All reads from its first row to its last.
        let all = try XCTUnwrap(store.selectedTerminalText(in: "t1", generation: state.generation,
                                                           fromRow: state.minRow, column: 0,
                                                           toRow: state.minRow + state.totalRows - 1,
                                                           column: max(state.cols, 200)))
        XCTAssertTrue(all.hasPrefix("old 00001 "), "The oldest line is there")
        XCTAssertTrue(all.contains("old 02500 "))
        XCTAssertEqual(all.components(separatedBy: "\n").filter { $0.hasPrefix("old ") }.count, 2500)
    }

    func testALockedLayoutDisablesActionsThatWouldChangeIt() async throws {
        core.documents[HerdrAppStructure.documentName] = ("no", 3)
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("connected") { store.isConnected && store.session != nil }
        XCTAssertTrue(store.layoutLocked, "The herdr-app document can't be read")
        let commands = ContentCommands(window: ContentWindowModel(), herdr: store, documents: WorkspaceDocumentStore(),
                                       search: WorkspaceSearchModel(), explorerLocation: nil)
        let availability = commands.availability
        XCTAssertTrue(availability.layoutLocked)
        for action in ["new_workspace", "new_tab", "rename_workspace", "close_workspace", "rename_tab", "close_tab",
                       "split_vertical", "split_horizontal"] {
            XCTAssertFalse(WoolooCommandItem.named(action)!.isAvailable(availability), "\(action) is off")
        }
        XCTAssertFalse(store.canMoveWorkspace(CoreStructure.unfiledID, by: 1))
        XCTAssertFalse(availability.canMoveSpaceUp)
        XCTAssertFalse(availability.canMoveSpaceDown)
        XCTAssertFalse(availability.hasFocusedDocument)
        XCTAssertFalse(WoolooCommandItem.named("close_current_tab")!.isAvailable(availability),
                       "⌘W has no terminal tab to close")
        var withDocument = availability
        withDocument.hasFocusedDocument = true
        XCTAssertTrue(WoolooCommandItem.named("close_current_tab")!.isAvailable(withDocument), "but it still closes a document")
        XCTAssertTrue(WoolooCommandItem.named("close_pane")!.isAvailable(availability), "Closing a pane still works")
        for action in ["move_workspace_up", "move_workspace_down"] {
            var normal = availability
            normal.canMoveSpaceUp = true
            normal.canMoveSpaceDown = true
            XCTAssertFalse(WoolooCommandItem.named(action)!.isAvailable(normal), "\(action) is off for any Space while locked")
        }
    }

    func testAnEntryPointCannotChangeALockedLayout() async throws {
        core.documents[HerdrAppStructure.documentName] = ("no", 3)
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("connected") { store.isConnected && store.session != nil }
        XCTAssertTrue(store.layoutLocked)
        var commands = ContentCommands(window: ContentWindowModel(), herdr: store, documents: WorkspaceDocumentStore(),
                                       search: WorkspaceSearchModel(), explorerLocation: nil)
        final class Beeps { var count = 0 }
        let beeps = Beeps()
        commands.effects.beep = { beeps.count += 1 }
        // Bring Crew Up opens a tab, so it is refused even for a Space with a crew; the sheets are not.
        final class Opened { var commands: [CrewCommand] = [] }
        let opened = Opened()
        commands.hasCrew = true
        commands.effects.openCrew = { opened.commands.append($0) }
        let tab = try XCTUnwrap(store.session?.tabs.first)
        let guarded: [HerdrCommand] = [.newWorkspace, .newTab, .renameWorkspace, .closeWorkspace, .renameTab, .closeTab,
                                       .splitPane("right"), .splitPane("down"), .moveWorkspace(1), .moveWorkspace(-1),
                                       .crew(.bringUp)]
        for command in guarded { XCTAssertTrue(command.changesLayout, "\(command)") }
        // Only what changes the core: background reads and polling go on regardless.
        let writes: Set<String> = ["doc.set", "terminal.run", "terminal.kill", "terminal.label", "terminal.keep"]
        func writeCount() -> Int { core.lock.withLock { core.calls.filter { writes.contains($0.method) }.count } }
        let before = writeCount()
        for command in guarded { commands.perform(command) }
        commands.perform(.closeCurrentTab)
        commands.requestRenameTab(tab)
        commands.requestCloseTab(tab)
        XCTAssertEqual(beeps.count, guarded.count + 3, "Each one is refused out loud")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(writeCount(), before, "Nothing was written to the core")
        XCTAssertNil(commands.window.renameTarget)
        XCTAssertNil(commands.window.closeTarget)
        XCTAssertEqual(opened.commands, [], "Bring Crew Up opened nothing")
        for command in [CrewCommand.manage, .board] {
            XCTAssertFalse(HerdrCommand.crew(command).changesLayout, "\(command) only opens a sheet")
            commands.perform(.crew(command))
        }
        XCTAssertEqual(opened.commands, [.manage, .board])
        XCTAssertFalse(HerdrCommand.closePane.changesLayout, "Closing a pane still works")
        XCTAssertFalse(HerdrCommand.zoom.changesLayout)
    }

    func testUnfiledIsAnOrdinarySpaceInWoolooLayout() async throws {
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a"), CoreTerminal(address: "t2", cwd: "/src/b")]
        let doc = CoreStructure(spaces: [
            .init(id: "w-1", name: "Mine", folder: "/src/a", tabs: [.init(id: "wt-1", name: nil, root: .terminal("t1"))]),
        ])
        core.documents[CoreStructure.documentName] = (doc.encoded(over: nil), 1)
        HerdrStore.makeCoreBackend = { [core] session, _ in
            CoreSessionBackend(target: .local(hc: "/fake/hc", session: session), layoutStore: { .wooloo },
                               makeTransport: { _ in core!.connect() })
        }
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("spaces shown") { store.session?.spaces.count == 2 }
        let ids = try XCTUnwrap(store.session?.spaces.map(\.id))
        XCTAssertTrue(ids.contains(CoreStructure.unfiledID))
        XCTAssertFalse(store.pinsUnfiled(CoreStructure.unfiledID), "Only the shared layout pins it")
        let other = try XCTUnwrap(ids.first { $0 != CoreStructure.unfiledID })
        XCTAssertTrue(store.canMoveWorkspace(other, by: ids.first == other ? 1 : -1), "It may take Unfiled's place")
    }

    func testAReadableLayoutIsNotLocked() async throws {
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("connected") { store.isConnected && store.session != nil }
        XCTAssertFalse(store.layoutLocked)
        XCTAssertFalse(ContentCommands(window: ContentWindowModel(), herdr: store, documents: WorkspaceDocumentStore(),
                                       search: WorkspaceSearchModel(), explorerLocation: nil).availability.layoutLocked)
    }

    func testUnfiledStaysLastWhenSpacesMoveOnHerdrCore() async throws {
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a"), CoreTerminal(address: "t2", cwd: "/src/b"),
                          CoreTerminal(address: "t3", cwd: "/src/c")]
        func space(_ id: String, _ terminal: String) -> [String: Any] {
            ["id": id, "name": id, "tabs": [["id": "tb-\(id)", "root": ["type": "row",
                "children": [["type": "block", "content": ["terminal": terminal]]]]]]]
        }
        core.documents[HerdrAppStructure.documentName] = (["spaces": [space("s1", "t1"), space("s2", "t2")]], 1)
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("spaces shown") { store.session?.spaces.map(\.id) == ["s1", "s2", CoreStructure.unfiledID] }
        XCTAssertTrue(store.canMoveWorkspace("s1", by: 1))
        XCTAssertFalse(store.canMoveWorkspace("s2", by: 1), "Below it is Unfiled")
        XCTAssertFalse(store.canMoveWorkspace(CoreStructure.unfiledID, by: -1), "Unfiled keeps its place")
        XCTAssertTrue(store.pinsUnfiled(CoreStructure.unfiledID))
        XCTAssertFalse(store.pinsUnfiled("s1"))
        XCTAssertTrue(store.moveWorkspace("s1", by: 1))
        await waitUntil("moved") { !store.spaceMoveInFlight && store.session?.spaces.map(\.id) == ["s2", "s1", CoreStructure.unfiledID] }
        XCTAssertEqual(store.session?.spaces.map(\.id), ["s2", "s1", CoreStructure.unfiledID])
    }

    func testADropOnUnfiledTheWriteWouldRefuseIsRefusedBeforeIt() async throws {
        core.terminals = [
            CoreTerminal(address: "t1", cwd: "/src/a", labels: ["crew.core": "i", "crew.project": "p", "crew.kind": "codex",
                                                              HerdrAppStructure.spaceLabel: "s1"]),
            CoreTerminal(address: "t2", cwd: "/src/b"),
            CoreTerminal(address: "t3", cwd: "/src/c"),
        ]
        func space(_ id: String, _ terminal: String) -> [String: Any] {
            ["id": id, "name": id, "tabs": [["id": "tb-\(id)", "root": ["type": "row",
                "children": [["type": "block", "content": ["terminal": terminal]]]]]]]
        }
        core.documents[HerdrAppStructure.documentName] = (["spaces": [space("s1", "t1"), space("s2", "t2")]], 1)
        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("spaces shown") { store.session?.spaces.map(\.id) == ["s1", "s2", CoreStructure.unfiledID] }
        let codexTab = try XCTUnwrap(store.session?.tabs.first { $0.spaceID == "s1" })
        let plainTab = try XCTUnwrap(store.session?.tabs.first { $0.spaceID == "s2" })
        XCTAssertEqual(store.tabSpaceMoveRefusal(codexTab.id, to: CoreStructure.unfiledID),
                       CoreLayoutRefusal.codexRole.errorDescription, "Predicted, so the drop is never accepted")
        XCTAssertNil(store.tabSpaceMoveRefusal(plainTab.id, to: CoreStructure.unfiledID))
        XCTAssertNil(store.tabSpaceMoveRefusal(codexTab.id, to: "s2"), "Another Space is fine")
    }

    func testChangingLayoutStoreReloadsOpenCoreSession() async throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: HerdrCoreSupport.layoutStoreKey)
        defer {
            if let saved { defaults.set(saved, forKey: HerdrCoreSupport.layoutStoreKey) }
            else { defaults.removeObject(forKey: HerdrCoreSupport.layoutStoreKey) }
        }
        defaults.removeObject(forKey: HerdrCoreSupport.layoutStoreKey)

        core.terminals = [
            CoreTerminal(address: "t1", cwd: "/src/app"),
            CoreTerminal(address: "t2", cwd: "/src/wooloo"),
        ]
        core.documents[HerdrAppStructure.documentName] = ([
            "spaces": [
                ["id": "sp-app", "name": "AppSpace",
                 "tabs": [["id": "tb-1", "root": ["type": "row", "children": [["type": "block", "content": ["terminal": "t1"]]]]]]],
            ],
        ], 1)
        let woolooDoc = CoreStructure(spaces: [
            .init(id: "w-1", name: "WoolooSpace", folder: "/src/wooloo",
                  tabs: [.init(id: "wt-1", name: nil, root: .terminal("t2"))]),
        ])
        core.documents[CoreStructure.documentName] = (woolooDoc.encoded(over: nil), 1)

        HerdrStore.makeCoreBackend = { [core] session, _ in
            CoreSessionBackend(target: .local(hc: "/fake/hc", session: session),
                               layoutStore: { HerdrCoreSupport.layoutStore },
                               makeTransport: { _ in core!.connect() })
        }

        store.connect(toCore: "wooloo-ui-test")
        await waitUntil("shared mode loaded") { store.session?.spaces.map(\.id) == ["sp-app", CoreStructure.unfiledID] }

        HerdrCoreSupport.layoutStore = .wooloo
        await waitUntil("wooloo mode reloaded") { store.session?.spaces.map(\.id) == ["w-1", "app:sp-app"] }

        HerdrCoreSupport.layoutStore = .shared
        await waitUntil("shared mode restored") { store.session?.spaces.map(\.id) == ["sp-app", CoreStructure.unfiledID] }
    }
    private func startTerminal(focused: Bool = true) async {
        store.requiresSurfaceForInput = true
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: focused)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("surface") { store.surface?.paneIDs.contains("t1") == true }
    }

    func testPasteTextAndKeyWaitForSplitInitialPaintTrailer() async throws {
        core.initialPaint = nil
        await startTerminal()
        let (server, channel) = try XCTUnwrap(attachedServer())
        store.sendPaste("abc", to: "t1")
        store.sendText("IME", to: "t1")
        store.sendKey("enter", to: "t1")
        server.send(Data("\u{18}\u{1b}[!p\u{1b}[?2004l\u{1b}]2;title\u{1b}\\\u{1b}[>1u\u{1b}]8;;https://example.com\u{1b}\\link\u{1b}]8;;\u{1b}\\\u{1b}[?2004h\u{1b}[?90".utf8), on: channel)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(server.recordedFrames().contains { $0.kind == .data })
        server.send(Data("01h\u{1b}]7501;test\u{7}".utf8), on: channel)
        await waitUntil("FIFO drained") { server.recordedFrames().filter { $0.kind == .data }.count == 3 }
        XCTAssertEqual(server.recordedFrames().filter { $0.kind == .data }.map(\.payload),
                       [Data("\u{1b}[200~abc\u{1b}[201~".utf8), Data("IME".utf8), Data([13])])
        XCTAssertNil(store.inputError)
    }

    func testHistoryOverflowOpensReplacementBeforeClosingAtLargeSize() async throws {
        core.initialPaintLimit = 4 * 1024 * 1024
        core.initialPaintForAttach = { params in
            params["history"] as? Int == 0 ? Data("\u{18}\u{1b}[!p\u{1b}[?9001l".utf8) : Data(repeating: 65, count: 4 * 1024 * 1024 + 1)
        }
        store.resizeSurface(cols: 450, rows: 360, cellWidth: 8, cellHeight: 16)
        await startTerminal()
        let (server, _) = try XCTUnwrap(attachedServer())
        // On a busy machine the replacement is attached by now: the original is the first.
        let original = try XCTUnwrap(core.lock.withLock { server.attachChannels.first })
        store.sendPaste("safe", to: "t1")
        await waitUntil("history zero replacement") { core.callsTo("terminal.attach").contains { $0.params["history"] as? Int == 0 } }
        await waitUntil("paste on replacement") { server.recordedFrames().contains { $0.kind == .data } }
        XCTAssertGreaterThan(core.lock.withLock { core.droppedPaintBytes }, 4 * 1024 * 1024)
        // The pane was left without its history, which is tried again beside the replacement (#561).
        await waitUntil("history tried again") { self.core.callsTo("terminal.attach").count >= 3 }
        let calls = core.callsTo("terminal.attach")
        XCTAssertEqual(calls.prefix(3).map { $0.params["history"] as? Int }, [2000, 0, 2000])
        XCTAssertTrue(calls.allSatisfy { $0.params["cols"] as? Int == 450 && $0.params["rows"] as? Int == 360 })
        XCTAssertFalse(server.recordedFrames().contains { $0.channel == original && $0.kind == .data })
        XCTAssertTrue(server.recordedFrames().contains { $0.channel == original && $0.kind == .close })
        let trace = core.lock.withLock { core.trace }
        let replacement = try XCTUnwrap(trace.firstIndex(of: "call:terminal.attach:0"))
        let close = try XCTUnwrap(trace.firstIndex(of: "frame:\(original):close"))
        XCTAssertLessThan(replacement, close)
        XCTAssertNil(store.inputError)
    }

    private static let noScreen = CoreTerminalPresentation.text(of: .noScreen(partSent: false))
    private static let discarded = CoreTerminalPresentation.text(of: .discarded(partSent: false))

    /// A first picture, with the modes given before its end.
    private func screen(_ modes: String = "") -> Data { Data("\u{18}\u{1b}[!p\(modes)\u{1b}[?9001l".utf8) }

    /// What was typed, by the stream it went to.
    private struct Typed { let channel: UInt32, text: String }
    private func typed(_ server: FakeCoreServer) -> [Typed] {
        server.recordedFrames().filter { $0.kind == .data }.map { Typed(channel: $0.channel, text: String(decoding: $0.payload, as: UTF8.self)) }
    }

    /// Starts a terminal whose pictures do not come by themselves, and waits for its second attach, which is made without history.
    private func startWithoutScreen(limit: TimeInterval = 60, notice: TimeInterval = 60, minimum: TimeInterval = 0, pause: TimeInterval = 0, typing: () -> Void = {}) async throws -> (FakeCoreServer, UInt32) {
        core.initialPaint = nil
        useHeldInput(limit: limit, notice: notice, minimum: minimum, pause: pause)
        await startTerminal()
        typing()
        await waitUntil("second stream") { attachedServer().map { server, _ in core.lock.withLock { server.attachChannels.count } } == 2 }
        XCTAssertEqual(core.callsTo("terminal.attach").last?.params["history"] as? Int, 0)
        return try XCTUnwrap(attachedServer())
    }

    /// The attaches without history. On a busy machine the pane may ask for the history it was left without by now (#561).
    private func attachesForTheScreen() -> Int {
        core.callsTo("terminal.attach").filter { $0.params["history"] as? Int == 0 }.count
    }

    /// Being late is not failing (#559): however late the picture is, within the limit, what was typed goes once, in order and with its modes.
    func testWhatIsTypedArrivesOnceAndInOrderWhenBothPicturesAreLate() async throws {
        for delay in [0.25, 0.5, 2] {
            try await tearDown()
            try await setUp()
            let (server, second) = try await startWithoutScreen {
                store.sendPaste("one", to: "t1")
                store.sendText("two", to: "t1")
            }
            try await Task.sleep(for: .seconds(delay))
            await waitUntil("says that it waits") { store.inputError == CoreTerminalPresentation.waitingForScreen }
            store.sendKey("enter", to: "t1")
            XCTAssertEqual(store.inputError, CoreTerminalPresentation.waitingForScreen)
            XCTAssertTrue(typed(server).isEmpty)
            server.send(screen("\u{1b}[?2004h"), on: second)
            await waitUntil("typed text sent") { typed(server).count == 3 }
            await waitUntil("nothing to say") { store.inputError == nil }
            store.sendText("three", to: "t1")
            await waitUntil("typing works") { typed(server).count == 4 }
            XCTAssertEqual(typed(server).map(\.text), ["\u{1b}[200~one\u{1b}[201~", "two", "\r", "three"])
            XCTAssertEqual(Set(typed(server).map(\.channel)), [second])
            XCTAssertEqual(attachesForTheScreen(), 1)
        }
    }

    /// All or nothing: after the limit the rest of a command is refused, so it can't arrive without its beginning, until the picture comes.
    func testTextThatWaitedTooLongIsDroppedWithAllThatFollowsUntilThePictureComes() async throws {
        let (server, second) = try await startWithoutScreen(limit: 0.8) {
            store.sendPaste("rm -r ", to: "t1")
            store.sendText("build", to: "t1")
        }
        await waitUntil("dropped") { store.inputError == Self.noScreen }
        XCTAssertTrue(store.showsLiveSurface)
        store.sendText("/old", to: "t1")
        store.sendKey("enter", to: "t1")
        XCTAssertEqual(store.inputError, Self.noScreen)
        server.send(screen(), on: second)
        await waitUntil("says that typing works again") { store.inputError == Self.discarded }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(store.inputError, Self.discarded, "The picture does not wipe the notice")
        XCTAssertTrue(typed(server).isEmpty)
        store.sendText("after", to: "t1")
        XCTAssertNil(store.inputError, "The next key ends the notice")
        await waitUntil("typing works") { !typed(server).isEmpty }
        XCTAssertEqual(typed(server).map(\.text), ["after"])
        XCTAssertEqual(attachesForTheScreen(), 1)
    }

    /// The person comes back to an old "y" and types a command, key by key, before and after the new picture: it arrives whole, without the "y".
    func testACommandTypedOnComingBackToOldTextArrivesWhole() async throws {
        core.terminals += [CoreTerminal(address: "t2", cols: 120, rows: 40)]
        let whole = screen()
        core.initialPaintForAttach = { $0["terminal"] as? String == "t2" ? whole : nil }
        useHeldInput(limit: 3, minimum: 60, pause: 1)
        await startTerminal()
        let (server, _) = try XCTUnwrap(attachedServer())
        store.sendText("y", to: "t1")
        store.select(tabID: "tab-t2")
        await waitUntil("B shown") { store.surface?.paneIDs == ["t2"] }
        try await Task.sleep(for: .milliseconds(3300))
        let attaches = core.lock.withLock { server.attachChannels.count }
        store.select(tabID: "tab-t1")
        let command = Array("rm -r build").map(String.init)
        for (index, key) in command.enumerated() {
            store.sendText(key, to: "t1")
            if index == 4 {
                await waitUntil("attached again") { core.lock.withLock { server.attachChannels.count } > attaches }
                // On a slow machine it has asked once more by now: whichever stream is current gets the picture.
                core.update { $0.initialPaintForAttach = { _ in whole } }
                for channel in core.lock.withLock({ server.attachChannels.dropFirst(attaches) }) { server.send(whole, on: channel) }
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        await waitUntil("the whole command") { typed(server).map(\.text) == command }
        XCTAssertEqual(store.inputError, Self.discarded, "The old text is said to be lost")
    }

    /// Typing goes on, key by key, past the limit and past the picture: the rest of the command is refused until a pause.
    func testTheEndOfACommandIsRefusedUntilAPauseAlsoWhenThePictureCame() async throws {
        let (server, second) = try await startWithoutScreen(limit: 0.8, pause: 2) { store.sendText("r", to: "t1") }
        func typeUntil(_ description: String, _ condition: () -> Bool) async {
            await waitUntil(description, every: 0.04) { store.sendText("m", to: "t1"); return condition() }
        }
        await typeUntil("dropped") { store.inputError == Self.noScreen }
        server.send(screen(), on: second)
        await typeUntil("the picture came") { store.inputError == CoreTerminalPresentation.text(of: .pause(partSent: false)) }
        for _ in 0..<10 {
            store.sendText("/old", to: "t1")
            try await Task.sleep(for: .milliseconds(40))
        }
        store.sendKey("enter", to: "t1")
        XCTAssertEqual(store.inputError, CoreTerminalPresentation.text(of: .pause(partSent: false)))
        await waitUntil("typing works after a pause") { store.inputError == Self.discarded }
        XCTAssertTrue(typed(server).isEmpty)
        store.sendText("ls", to: "t1")
        await waitUntil("sent") { !typed(server).isEmpty }
        XCTAssertEqual(typed(server).map(\.text), ["ls"])
    }

    /// The focus goes while what waited is being sent, and comes back after the limit: the rest is dropped, and the window says that a part went.
    func testASendingCutByTheFocusSaysThatAPartWasSent() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        let keys = 400
        let (server, second) = try await startWithoutScreen(limit: 4, pause: 1) {
            for index in 0..<keys { store.sendText("\(index),", to: "t1") }
        }
        let whole = screen()
        // The line is slow: sending all of it takes 8 s, so that the focus goes in the middle on any machine.
        core.update { $0.writeDelay = 0.02 }
        server.send(whole, on: second)
        await waitUntil("the sending began") { !typed(server).isEmpty }
        store.updateTerminalHost(theme: theme, focused: false)
        try await Task.sleep(for: .milliseconds(200))
        core.update { $0.writeDelay = 0 }
        let sent = typed(server).count
        XCTAssertGreaterThan(sent, 0)
        XCTAssertLessThan(sent, keys)
        try await Task.sleep(for: .milliseconds(4200))
        core.update { $0.initialPaintForAttach = { _ in whole } }
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("says that a part was sent") { store.inputError == CoreTerminalPresentation.text(of: .discarded(partSent: true)) }
        XCTAssertEqual(typed(server).map(\.text), (0..<sent).map { "\($0)," })
    }

    /// In a full-screen program that does not ask for the mouse the wheel is arrow keys, which wait behind what was typed.
    func testTheWheelAsArrowKeysWaitsBehindTypedText() async throws {
        let (server, second) = try await startWithoutScreen()
        server.send(Data("\u{18}\u{1b}[!p\u{1b}[?1049h\u{1b}[?1007h".utf8), on: second)
        try await Task.sleep(for: .milliseconds(300))
        store.sendText("abc", to: "t1")
        store.sendMouse(HerdrMouseEvent(kind: .scrollUp, column: 2, row: 1, modifiers: 0, lines: 1), to: "t1")
        store.sendText("z", to: "t1")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(typed(server).isEmpty)
        server.send(Data("\u{1b}[?9001l".utf8), on: second)
        await waitUntil("all sent") { typed(server).count == 3 }
        XCTAssertEqual(typed(server).map(\.text), ["abc", "\u{1b}[A", "z"])
    }

    func testTheNoticeOfLostTextGoesAwayByItself() async throws {
        let (server, second) = try await startWithoutScreen(limit: 0.8, notice: 1) { store.sendText("lost", to: "t1") }
        await waitUntil("dropped") { store.inputError == Self.noScreen }
        server.send(screen(), on: second)
        await waitUntil("notice") { store.inputError == Self.discarded }
        await waitUntil("nothing to say") { store.inputError == nil }
        XCTAssertTrue(typed(server).isEmpty)
    }

    /// Someone who types without pause still gets to read that text was lost, and what they type meanwhile arrives.
    func testTheNoticeOfLostTextOutlivesFastTyping() async throws {
        let (server, second) = try await startWithoutScreen(limit: 0.8, minimum: 1) { store.sendText("lost", to: "t1") }
        await waitUntil("dropped") { store.inputError == Self.noScreen }
        let sent = ContinuousClock.now
        server.send(screen(), on: second)
        await waitUntil("notice") { store.inputError == Self.discarded }
        var keys = 0
        await waitUntil("a key ends the notice after the minimum", every: 0.05) {
            store.sendText("x", to: "t1")
            keys += 1
            return store.inputError == nil
        }
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - sent, .seconds(1))
        await waitUntil("every key arrives") { typed(server).count == keys }
        XCTAssertEqual(Set(typed(server).map(\.text)), ["x"])
    }

    /// The limit counts wherever the person is: a "y" and a Return go after a short absence, and never after a long one, although the
    /// new picture comes at once.
    func testTextLeftWaitingInATerminalIsKeptForAShortAbsenceAndDroppedAfterALongOne() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        for changesTab in [true, false] {
            for kept in [true, false] {
                let name = "\(changesTab ? "tab" : "focus"), \(kept ? "short" : "long")"
                try await tearDown()
                try await setUp()
                useHeldInput(limit: kept ? 60 : 0.5)
                core.terminals += [CoreTerminal(address: "t2", cols: 120, rows: 40)]
                let whole = screen()
                core.initialPaintForAttach = { $0["terminal"] as? String == "t2" ? whole : nil }
                await startTerminal()
                let (server, _) = try XCTUnwrap(attachedServer())
                store.sendText("y", to: "t1")
                store.sendKey("enter", to: "t1")
                if changesTab {
                    store.select(tabID: "tab-t2")
                    await waitUntil("\(name): B shown") { store.surface?.paneIDs == ["t2"] }
                } else {
                    store.updateTerminalHost(theme: theme, focused: false)
                }
                try await Task.sleep(for: .milliseconds(700))
                XCTAssertTrue(typed(server).isEmpty, name)
                core.update { $0.initialPaintForAttach = { _ in whole } }
                if changesTab { store.select(tabID: "tab-t1") } else { store.updateTerminalHost(theme: theme, focused: true) }
                if kept {
                    await waitUntil("\(name): sent") { typed(server).count == 2 }
                    XCTAssertEqual(typed(server).map(\.text), ["y", "\r"], name)
                } else {
                    await waitUntil("\(name): says that text was lost") { store.inputError == Self.discarded }
                    try await Task.sleep(for: .milliseconds(300))
                    XCTAssertEqual(store.inputError, Self.discarded, name)
                    XCTAssertTrue(typed(server).isEmpty, name)
                    store.sendText("new", to: "t1")
                    await waitUntil("\(name): typing works at once") { typed(server).map(\.text) == ["new"] }
                }
                await waitUntil("\(name): nothing to say") { store.inputError == nil }
            }
        }
    }

    /// The focus goes and comes back after the drop: the new attach has no picture either, so the rest of the command is still refused.
    func testANewAttachDoesNotTakeTheRestOfADroppedCommand() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        let (server, _) = try await startWithoutScreen(limit: 0.8) { store.sendText("rm -r build", to: "t1") }
        await waitUntil("dropped") { store.inputError == Self.noScreen }
        let attaches = core.callsTo("terminal.attach").count
        store.updateTerminalHost(theme: theme, focused: false)
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("attached again") { core.callsTo("terminal.attach").count > attaches }
        store.sendText("/old", to: "t1")
        store.sendKey("enter", to: "t1")
        // Whichever stream is current by now, a picture on it ends the wait.
        await waitUntil("typing works") {
            if let (server, channel) = attachedServer() { server.send(screen(), on: channel) }
            store.sendText("after", to: "t1")
            return !typed(server).isEmpty
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(Set(typed(server).map(\.text)), ["after"])
        XCTAssertNil(store.inputError)
    }

    /// A picture that is only late says nothing until someone types.
    func testALatePictureSaysNothingWhileNobodyTypes() async throws {
        let (server, second) = try await startWithoutScreen(limit: 2)
        try await Task.sleep(for: .milliseconds(2200))
        XCTAssertNil(store.inputError)
        store.sendText("x", to: "t1")
        XCTAssertEqual(store.inputError, CoreTerminalPresentation.waitingForScreen, "The limit counts from the first key that waits")
        server.send(screen(), on: second)
        await waitUntil("sent") { typed(server).map(\.text) == ["x"] }
        await waitUntil("nothing to say") { store.inputError == nil }
    }

    /// Keys, pastes and clicks are encoded with the modes of the picture that comes, not with those of a stream before it, and keep their order.
    func testWhatWaitsIsEncodedWithTheModesOfThePictureThatComes() async throws {
        core.initialPaint = nil
        await startTerminal()
        let (server, _) = try XCTUnwrap(attachedServer())
        let first = try XCTUnwrap(core.lock.withLock { server.attachChannels.first })
        // The first stream says part of its picture, with other modes, and never ends it.
        server.send(Data("\u{18}\u{1b}[!p\u{1b}[?2004h".utf8), on: first)
        store.sendPaste("p", to: "t1")
        store.sendKey("up", to: "t1")
        await waitUntil("second stream") { core.lock.withLock { server.attachChannels.count } == 2 }
        let second = try XCTUnwrap(core.lock.withLock { server.attachChannels.last })
        // Its picture comes in two parts: the program reports the mouse, but its application cursor keys come later.
        server.send(Data("\u{18}\u{1b}[!p\u{1b}[?1000h\u{1b}[?1006h".utf8), on: second)
        try await Task.sleep(for: .milliseconds(300))
        store.sendMouse(HerdrMouseEvent(kind: .down(0), column: 2, row: 1, modifiers: 0, lines: 1), to: "t1")
        store.sendText("z", to: "t1")
        XCTAssertTrue(typed(server).isEmpty, "The click does not overtake what was typed")
        server.send(Data("\u{1b}[?1h\u{1b}[?9001l".utf8), on: second)
        await waitUntil("all sent") { typed(server).count == 4 }
        XCTAssertEqual(typed(server).map(\.text), ["p", "\u{1b}OA", "\u{1b}[<0;3;2M", "z"])
    }

    /// What waits belongs to its terminal: another tab never gets it, and it goes when its own tab is shown again.
    func testTextWaitingForALatePictureNeverGoesToAnotherTab() async throws {
        core.terminals += [CoreTerminal(address: "t2", cols: 120, rows: 40)]
        let whole = screen()
        core.initialPaintForAttach = { $0["terminal"] as? String == "t2" ? whole : nil }
        let (server, second) = try await startWithoutScreen { store.sendText("for A", to: "t1") }
        await waitUntil("says that it waits") { store.inputError == CoreTerminalPresentation.waitingForScreen }
        store.select(tabID: "tab-t2")
        await waitUntil("B shown") { store.surface?.paneIDs == ["t2"] }
        store.sendText("for B", to: "t2")
        await waitUntil("B typed") { typed(server).map(\.text) == ["for B"] }
        XCTAssertNil(store.inputError)
        // A picture on the stream that was closed counts for nobody.
        server.send(whole, on: second)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(typed(server).map(\.text), ["for B"])
        core.update { $0.initialPaintForAttach = { _ in whole } }
        store.select(tabID: "tab-t1")
        await waitUntil("A typed") { typed(server).count == 2 }
        XCTAssertEqual(typed(server).map(\.text), ["for B", "for A"])
        XCTAssertEqual(Set(typed(server).map(\.channel)).count, 2)
    }

    /// The focus goes and comes back while text waits: the stream that replaces the late one gets it, once.
    func testTextWaitingForALatePictureGoesOnceToTheStreamThatReplacesIt() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        let (server, second) = try await startWithoutScreen { store.sendText("typed", to: "t1") }
        await waitUntil("says that it waits") { store.inputError == CoreTerminalPresentation.waitingForScreen }
        let whole = screen()
        core.update { $0.initialPaintForAttach = { _ in whole } }
        store.updateTerminalHost(theme: theme, focused: false)
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("sent") { !typed(server).isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(typed(server).map(\.text), ["typed"])
        XCTAssertNotEqual(typed(server).first?.channel, second)
        await waitUntil("nothing to say") { store.inputError == nil }
    }

    /// A terminal whose program changed, or a connection that ended, drops what waits.
    func testTextWaitingForALatePictureIsDroppedWithItsProgramOrItsConnection() async throws {
        for reconnects in [false, true] {
            try await tearDown()
            try await setUp()
            let (server, second) = try await startWithoutScreen { store.sendText("old", to: "t1") }
            await waitUntil("says that it waits") { store.inputError == CoreTerminalPresentation.waitingForScreen }
            let whole = screen()
            core.update { $0.initialPaintForAttach = { _ in whole } }
            if reconnects {
                server.close()
                await waitUntil("connected again") { core.connections.contains { other in other !== server && core.lock.withLock { !other.attachChannels.isEmpty } } }
            } else {
                server.emit(type: "restarted", terminal: "t1")
                await waitUntil("says that it is lost") {
                    store.inputError == CoreTerminalPresentation.text(of: .noScreen(partSent: false, reason: .program))
                }
                server.send(whole, on: second)
            }
            await waitUntil("typing works") {
                store.sendText("new", to: "t1")
                return core.connections.contains { !typed($0).isEmpty }
            }
            XCTAssertEqual(Set(core.connections.flatMap { typed($0).map(\.text) }), ["new"], reconnects ? "reconnected" : "restarted")
        }
    }

    private var allTyped: String { core.connections.flatMap { typed($0).map(\.text) }.joined() }

    /// The connection ends in the middle of a command (#562): what was typed before it is all that arrives, the first refused key says it,
    /// and typing works again after the screen and a pause.
    func testTheRestOfACommandIsRefusedWhenItsConnectionEnds() async throws {
        for everything in [false, true] {
            try await tearDown()
            try await setUp()
            core.initialPaint = screen()
            // Long, so that a slow machine does not pause by itself.
            useHeldInput(minimum: 60, pause: 4)
            await startTerminal()
            await waitUntil("attached") { attachedServer() != nil }
            let (server, _) = try XCTUnwrap(attachedServer())
            store.sendText("one ", to: "t1")
            await waitUntil("it went") { allTyped == "one " }
            for other in everything ? core.connections : [server] { other.close() }
            let notConnected = CoreTerminalPresentation.text(of: .noConnection(partSent: true))
            var said: [String?] = []
            func type(_ text: String) {
                store.sendText(text, to: "t1")
                if said.last != store.inputError { said.append(store.inputError) }
            }
            await waitUntil("says that it is not connected") { type("x"); return store.inputError == notConnected }
            store.sendPaste("pasted", to: "t1")
            store.sendMouse(HerdrMouseEvent(kind: .down(0), column: 1, row: 1, modifiers: 0, lines: 1), to: "t1")
            let paused = CoreTerminalPresentation.text(of: .pause(partSent: true, reason: .connection))
            await waitUntil("asks for a pause") { type("x"); return store.inputError == paused }
            XCTAssertFalse(said.contains("Herdr endpoint input failed"), "\(said)")
            XCTAssertFalse(said.drop { $0 != notConnected }.contains(nil), "It says something until typing works: \(said)")
            await waitUntil("typing works again") {
                store.inputError == CoreTerminalPresentation.text(of: .discarded(partSent: true, reason: .connection))
            }
            store.sendText("two", to: "t1")
            await waitUntil("the next command goes") { allTyped.hasSuffix("two") }
            XCTAssertEqual(allTyped, "one two", everything ? "every connection" : "the terminal's connection")
        }
    }

    /// Who typed nothing sees nothing, and neither does another terminal of the window.
    func testAConnectionThatEndsSaysNothingWhereNobodyTyped() async throws {
        core.terminals += [CoreTerminal(address: "t2", cols: 120, rows: 40)]
        core.initialPaint = screen()
        useHeldInput(minimum: 60, pause: 1)
        await startTerminal()
        await waitUntil("attached") { attachedServer() != nil }
        let (server, _) = try XCTUnwrap(attachedServer())
        server.close()
        await waitUntil("no connection") { store.surfaceStream == nil }
        XCTAssertNil(store.inputError)
        store.sendText("x", to: "t1")
        XCTAssertEqual(store.inputError, CoreTerminalPresentation.text(of: .noConnection(partSent: false)))
        store.select(tabID: "tab-t2")
        await waitUntil("t2 shown") { store.surface?.paneIDs == ["t2"] }
        await waitUntil("nothing to say") { store.inputError == nil }
        store.sendText("y", to: "t2")
        await waitUntil("typing works in t2") { allTyped == "y" }
        XCTAssertNil(store.inputError)
    }

    /// A command begun at the "Disconnected" view, where nobody sees its keys: its end does not reach the terminal that comes back.
    func testACommandBegunWithoutATerminalDoesNotEndInOne() async throws {
        core.initialPaint = screen()
        useHeldInput(minimum: 60, pause: 4)
        await startTerminal()
        await waitUntil("attached") { attachedServer() != nil }
        for server in core.connections { server.close() }
        await waitUntil("no terminal") { !store.isConnected }
        await waitUntil("the terminal is back") { store.isConnected && store.surface?.paneIDs == ["t1"] }
        XCTAssertNil(store.inputError)
        store.sendText("end", to: "t1")
        await waitUntil("says it") { store.inputError != nil }
        await waitUntil("typing works again") {
            store.inputError == CoreTerminalPresentation.text(of: .discarded(partSent: false, reason: .connection))
        }
        store.sendText("ls", to: "t1")
        await waitUntil("the next command goes") { allTyped == "ls" }
    }

    /// Another core answers after the reconnect, with a terminal at the same address: it gets nothing of the command.
    func testAnotherCoreGetsNothingOfTheCommand() async throws {
        core.initialPaint = screen()
        useHeldInput(minimum: 60, pause: 4)
        await startTerminal()
        await waitUntil("attached") { attachedServer() != nil }
        store.sendText("one", to: "t1")
        await waitUntil("it went") { allTyped == "one" }
        core.update { $0.coreID = "fedcba9876543210" }
        for server in core.connections { server.close() }
        let paused = CoreTerminalPresentation.text(of: .pause(partSent: false, reason: .program))
        await waitUntil("asks for a pause") { store.sendText("x", to: "t1"); return store.inputError == paused }
        XCTAssertEqual(store.inputError, paused)
        XCTAssertEqual(allTyped, "one")
    }

    private enum Leaving: CaseIterable { case anotherSession, disconnect }

    private func leave(_ way: Leaving, during: () async throws -> Void = {}) async throws {
        let server = try XCTUnwrap(attachedServer()).0
        switch way {
        case .anotherSession: store.setPresentationActive(false)
        case .disconnect: store.setDestinationEnabled(false)
        }
        // The handlers of the connection that closes have run too.
        await waitUntil("the terminal's connection is closed") { server.isClosed }
        try await Task.sleep(for: .milliseconds(100))
        try await during()
        switch way {
        case .anotherSession: store.setPresentationActive(true)
        case .disconnect: store.setDestinationEnabled(true)
        }
        await waitUntil("the terminal is shown again") { store.isConnected && store.surface?.paneIDs == ["t1"] }
    }

    /// Who leaves a connection, however short after a key, has lost nothing: nothing is refused and nothing said on the way back (#562).
    func testAConnectionThatThePersonLeavesHasNotFailed() async throws {
        for way in Leaving.allCases {
            try await tearDown()
            try await setUp()
            core.initialPaint = screen()
            // No pause ends during the test, so the person always leaves within it.
            useHeldInput(minimum: 60, pause: 600)
            await startTerminal()
            await waitUntil("attached") { attachedServer() != nil }
            store.sendText("one ", to: "t1")
            await waitUntil("it went") { allTyped == "one " }
            try await leave(way)
            XCTAssertNil(store.inputError, "\(way)")
            store.sendText("two", to: "t1")
            XCTAssertNil(store.inputError, "\(way)")
            await waitUntil("typing works, \(way)") { allTyped == "one two" }
        }
    }

    /// A connection that ends while the person is elsewhere: nobody typed at the terminal that was not there.
    func testAConnectionThatEndsWhileThePersonIsElsewhereRefusesNothing() async throws {
        core.initialPaint = screen()
        useHeldInput(minimum: 60, pause: 600)
        await startTerminal()
        await waitUntil("attached") { attachedServer() != nil }
        store.setPresentationActive(false)
        for server in core.connections { server.close() }
        await waitUntil("no connection") { !store.isConnected }
        await waitUntil("connected again") { store.isConnected }
        store.setPresentationActive(true)
        await waitUntil("the terminal is shown again") { store.surface?.paneIDs == ["t1"] }
        store.sendText("ls", to: "t1")
        XCTAssertNil(store.inputError)
        await waitUntil("typing works") { allTyped == "ls" }
    }

    /// Text that waits for a late screen waits on while the person is elsewhere (#559): it goes once if they are back in time, and is
    /// dropped with its message if not.
    func testTextThatWaitsKeepsItsTimeWhileThePersonIsElsewhere() async throws {
        for way in Leaving.allCases {
            for inTime in [true, false] {
                try await tearDown()
                try await setUp()
                _ = try await startWithoutScreen(limit: inTime ? 60 : 2) { store.sendText("old", to: "t1") }
                let whole = screen()
                core.update { $0.initialPaintForAttach = { _ in whole } }
                try await leave(way) { if !inTime { try await Task.sleep(for: .seconds(2)) } }
                if inTime {
                    await waitUntil("it went, \(way)") { allTyped == "old" }
                    XCTAssertNil(store.inputError, "\(way)")
                } else {
                    await waitUntil("says that it is lost, \(way)") {
                        store.inputError == CoreTerminalPresentation.text(of: .discarded(partSent: false, reason: .tooLate))
                    }
                }
                store.sendText("new", to: "t1")
                await waitUntil("typing works, \(way)") { allTyped.hasSuffix("new") }
                XCTAssertEqual(allTyped, inTime ? "oldnew" : "new", "\(way)")
            }
        }
    }

    /// The person leaves while the new stream still asks the core where the text belongs among its events: that question fails with the
    /// connection, and the text is not lost for it.
    func testTextThatWaitsOutlivesAQuestionThatThePersonsLeavingCuts() async throws {
        core.initialPaint = nil
        core.update { $0.holdReplyOnIf = { server, call in call.method == "events.subscribe" && !server.attachChannels.isEmpty } }
        useHeldInput()
        await startTerminal()
        store.sendText("old", to: "t1")
        await waitUntil("the question is asked") {
            attachedServer().map { server, _ in core.lock.withLock { server.methods.last == "events.subscribe" } } == true
        }
        let whole = screen()
        core.update { $0.holdReplyOnIf = nil; $0.initialPaintForAttach = { _ in whole } }
        try await leave(.anotherSession)
        await waitUntil("it went") { allTyped == "old" }
        XCTAssertNil(store.inputError)
    }

    func testIsolated9001DoesNotReleasePasteWithoutPreamble() async throws {
        core.initialPaint = Data("\u{1b}[?9001h".utf8)
        await startTerminal()
        store.sendPaste("never", to: "t1")
        await waitUntil("the picture is not complete") { store.inputError == CoreTerminalPresentation.waitingForScreen }
        XCTAssertFalse(core.connections.contains { $0.recordedFrames().contains { $0.kind == .data } })
    }

    func testTerminalVisibilityFollowsLastVisibleWindow() {
        let first = NSObject(), second = NSObject()
        store.setTerminalPanelVisible(true, in: ObjectIdentifier(first))
        store.setTerminalPanelVisible(true, in: ObjectIdentifier(second))
        store.setTerminalPanelVisible(false, in: ObjectIdentifier(first))
        XCTAssertTrue(store.isTerminalPanelVisible)
        store.setTerminalPanelVisible(false, in: ObjectIdentifier(second))
        XCTAssertFalse(store.isTerminalPanelVisible)
    }

    func testHiddenTerminalReleasesFocusAndNeverWritesQueuedInput() async throws {
        await startTerminal()
        let (server, channel) = try XCTUnwrap(attachedServer())
        store.isTerminalPanelVisible = false
        store.sendPaste("held", to: "t1")
        await waitUntil("closed") { server.recordedFrames().contains { $0.channel == channel && $0.kind == .close } }
        XCTAssertTrue(server.recordedFrames().contains { $0.channel == channel && $0.kind == .focus && $0.payload == Data([0]) })
        XCTAssertFalse(server.recordedFrames().contains { $0.kind == .data })
        let count = core.callsTo("terminal.attach").count
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(core.callsTo("terminal.attach").count, count)
        store.isTerminalPanelVisible = true
        await waitUntil("input resumes once") { server.recordedFrames().filter { $0.kind == .data }.count == 1 }
        XCTAssertFalse(server.recordedFrames().contains { $0.channel == channel && $0.kind == .data })
    }

    func testInvalidGeometryPreservesLastValidTerminalSize() async throws {
        store.resizeSurface(cols: 120, rows: 40, cellWidth: 8, cellHeight: 16)
        store.resizeSurface(cols: 0, rows: 0, cellWidth: 8, cellHeight: 16)
        await startTerminal()
        XCTAssertEqual(core.callsTo("terminal.attach").last?.params["cols"] as? Int, 120)
        XCTAssertEqual(core.callsTo("terminal.attach").last?.params["rows"] as? Int, 40)
    }

    func testTabVisualIdentityDoesNotInvalidateConnectionActions() async throws {
        core.terminals.append(CoreTerminal(address: "t2", cols: 80, rows: 24))
        await startTerminal()
        let epoch = store.actionEpoch
        let firstBoot = store.surface?.bootID
        store.select(tabID: "tab-t2")
        await waitUntil("new tab surface") { store.surface?.paneIDs == ["t2"] }
        XCTAssertNotEqual(store.surface?.bootID, firstBoot)
        XCTAssertEqual(store.actionEpoch, epoch)
    }

    func testDelayedRestartInvalidatesQueuedPasteWithoutLosingMainSubscription() async throws {
        useHeldInput()
        await startTerminal()
        let (server, oldChannel) = try XCTUnwrap(attachedServer())
        store.isTerminalPanelVisible = false
        store.sendPaste("old shell", to: "t1")
        core.lock.withLock { server.holdsEvents = true }
        server.emit(type: "restarted", terminal: "t1")
        store.isTerminalPanelVisible = true
        await waitUntil("auxiliary seq query") { core.callsTo("events.subscribe").count >= 3 }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertFalse(server.recordedFrames().contains { $0.kind == .data })
        server.releaseEvents()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(server.recordedFrames().contains { $0.kind == .data })
        store.sendText("fresh shell", to: "t1")
        await waitUntil("new input once") { server.recordedFrames().filter { $0.kind == .data }.count == 1 }
        XCTAssertFalse(server.recordedFrames().contains { $0.channel == oldChannel && $0.kind == .data })
        let main = try XCTUnwrap(core.lock.withLock { server.eventsChannel })
        XCTAssertFalse(server.recordedFrames().contains { $0.channel == main && $0.kind == .close })
    }

    func testTenReplayChunksRestorePasteModeBeforeFIFOIsEncoded() async throws {
        core.initialPaint = nil
        await startTerminal()
        let (server, channel) = try XCTUnwrap(attachedServer())
        store.sendPaste("abc", to: "t1")
        store.sendKey("enter", to: "t1")
        server.send(Data("\u{18}\u{1b}[!p\u{1b}[?2004l".utf8), on: channel)
        for _ in 0..<8 { server.send(Data(repeating: 65, count: 16 * 1024), on: channel) }
        XCTAssertFalse(server.recordedFrames().contains { $0.kind == .data })
        server.send(Data("\u{1b}[?2004h\u{1b}[?9001l\u{1b}]7501;ready\u{7}".utf8), on: channel)
        await waitUntil("paste and enter") { server.recordedFrames().filter { $0.kind == .data }.count == 2 }
        XCTAssertEqual(server.recordedFrames().filter { $0.kind == .data }.map(\.payload),
                       [Data("\u{1b}[200~abc\u{1b}[201~".utf8), Data([13])])
    }

    func testActiveAttachInFlightIsClosedAfterNavigatingAwayWithoutInputOrResize() async throws {
        core.terminals += [CoreTerminal(address: "t2", cols: 120, rows: 40), CoreTerminal(address: "t3", cols: 120, rows: 40)]
        await startTerminal()
        let (server, _) = try XCTUnwrap(attachedServer())
        core.update { core in
            core.holdReplyIf = { $0.method == "terminal.attach" && $0.params["terminal"] as? String == "t2" && $0.params["observe"] as? Bool == false }
        }
        store.select(tabID: "tab-t2")
        store.sendPaste("for B only", to: "t2")
        await waitUntil("B active RPC") { core.callsTo("terminal.attach").last?.params["terminal"] as? String == "t2" }
        let stale = try XCTUnwrap(core.lock.withLock { server.attachChannels.last })
        store.select(tabID: "tab-t3")
        core.update { $0.holdReplyIf = nil }
        server.releaseReplies()
        await waitUntil("C shown") { store.surface?.paneIDs == ["t3"] }
        XCTAssertTrue(server.recordedFrames().contains { $0.channel == stale && $0.kind == .close })
        XCTAssertFalse(server.recordedFrames().contains { $0.channel == stale && ($0.kind == .data || $0.kind == .resize || ($0.kind == .focus && $0.payload == Data([1]))) })
        store.sendText("C", to: "t3")
        await waitUntil("C input") { server.recordedFrames().contains { $0.kind == .data && $0.payload == Data("C".utf8) } }
        store.select(tabID: "tab-t2")
        await waitUntil("B reopens and drains its own FIFO") { server.recordedFrames().contains { $0.kind == .data && $0.payload == Data("for B only".utf8) } }
    }

    func testAuthoritativePaintAtMatchingSizeAfterSilentExternalResizeRoundTrip() async throws {
        core.terminals = [CoreTerminal(address: "t1", cols: 80, rows: 24)]
        core.initialPaintForAttach = { params in
            let text = params["observe"] as? Bool == false ? String(repeating: " ", count: 99) + "X" : ""
            return Data(("\u{18}\u{1b}[!p" + text + "\u{1b}[?9001l").utf8)
        }
        await startTerminal(focused: false)
        let (server, observing) = try XCTUnwrap(attachedServer())
        // Another viewer silently takes 120x40, writes X at column 100, then returns to 80x24.
        // No size event reaches this observer; the attach result alone cannot establish freshness.
        core.update { $0.terminals = [CoreTerminal(address: "t1", cols: 120, rows: 40)] }
        core.update { $0.terminals = [CoreTerminal(address: "t1", cols: 80, rows: 24)] }
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        await waitUntil("fresh paint X") { store.surface?.cells[19, 1].symbol == "X" }
        XCTAssertEqual(store.surface?.cursor?.x, 20)
        XCTAssertEqual(store.surface?.cursor?.y, 1)
        XCTAssertEqual(core.callsTo("terminal.attach").last?.params["cols"] as? Int, 80)
        XCTAssertTrue(server.recordedFrames().contains { $0.channel == observing && $0.kind == .close })
    }

    func testAuthoritativePaintUsesTargetWidthWhenExternalSizeDiverges() async throws {
        core.terminals = [CoreTerminal(address: "t1", cols: 120, rows: 40)]
        core.initialPaintForAttach = { params in
            let text = params["observe"] as? Bool == false ? String(repeating: "A", count: 120) + String(repeating: "B", count: 40) + "END" : ""
            return Data(("\u{18}\u{1b}[!p" + text + "\u{1b}[?9001l").utf8)
        }
        await startTerminal(focused: false)
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        await waitUntil("fresh target-width paint") { store.surface?.cursor?.x == 3 && store.surface?.cursor?.y == 2 }
        XCTAssertEqual(store.surface?.cells.row(2).prefix(3).map(\.symbol).joined(), "END")
        XCTAssertEqual(core.callsTo("terminal.attach").last?.params["cols"] as? Int, 80)
        XCTAssertEqual(core.callsTo("terminal.attach").last?.params["rows"] as? Int, 24)
    }

    func testReturningToKeyWindowAuthoritativelyAttachesEveryVisibleSplitPane() async throws {
        await startTerminal()
        store.splitPane("right")
        // The surface lists the panes of the layout, so the new one shows before its attach.
        await waitUntil("split") { store.surface?.paneIDs == ["t1", "t2"] }
        // The split's new pane has the focus the store gave it. A surface composed from the tree
        // before the new pane was in it must not have moved the focus back to the first pane.
        await waitUntil("the surface focuses the pane the store selected (\(String(describing: store.selectedPaneID)))") {
            store.selectedPaneID == "t2" && store.surface?.focusedPaneID == "t2"
        }
        func attaches() -> [FakeCore.Call] { core.callsTo("terminal.attach") }
        await waitUntil("the split pane's own attach") { attaches().contains { $0.params["terminal"] as? String == "t2" } }
        let (server, _) = try XCTUnwrap(attachedServer())
        // The fake records the call and hands out the channel in one pass.
        func channels() -> [UInt32] { core.lock.withLock { server.attachChannels } }
        XCTAssertEqual(channels().count, attaches().count, "One channel for each attach, from one connection")
        // Recorded is not installed: an active attach whose reply lands after the window loses
        // focus is dropped, and the pane is attached again as a watcher. Installing is what
        // sends the pane its focus frame, so count from there.
        let first = try XCTUnwrap(attaches().firstIndex { $0.params["terminal"] as? String == "t2" })
        let firstChannel = channels()[first]
        await waitUntil("a focus frame on t2's first channel \(firstChannel): its attach was installed") {
            server.recordedFrames().contains { $0.channel == firstChannel && $0.kind == .focus }
        }
        let before = attaches().count
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.updateTerminalHost(theme: theme, focused: false)
        store.updateTerminalHost(theme: theme, focused: true)
        // The newest attach of each pane after the window came back.
        func renewed() -> [String: Int] {
            var latest: [String: Int] = [:]
            for (index, call) in attaches().enumerated() where index >= before {
                if let terminal = call.params["terminal"] as? String { latest[terminal] = index }
            }
            return latest
        }
        await waitUntil("a new attach of both t1 and t2 after the window returned") {
            Set(renewed().keys) == ["t1", "t2"]
        }
        let latest = renewed()
        for (terminal, index) in latest.sorted(by: { $0.key < $1.key }) {
            XCTAssertEqual(attaches()[index].params["observe"] as? Bool, false,
                           "\(terminal)'s newest attach after the window returned is an active one")
        }
        // Each newest channel must end up told whether its pane has the keyboard. Every attach
        // re-sends focus to all active panes, so wait for the right frame, not for any.
        let focused = store.selectedPaneID
        for (terminal, index) in latest.sorted(by: { $0.key < $1.key }) {
            let channel = channels()[index]
            let expected = Data([terminal == focused ? 1 : 0])
            await waitUntil("\(terminal)'s newest channel \(channel) ends focused=\(terminal == focused)") {
                server.recordedFrames().last { $0.channel == channel && $0.kind == .focus }?.payload == expected
            }
        }
        XCTAssertEqual(attaches().count, before + 2,
                       "The window's return attaches each visible pane once: \(attaches().dropFirst(before).map(\.params))")
    }

    /// The split's new pane is focused while the tree the presentation shows does not have it yet.
    /// A compose on that old tree used to fall back to the first pane, and the focus stayed there.
    /// Here the presentation's tree read is held until the store has selected the new pane, so the
    /// read comes back after the selection asked for another: it is rejected, and the presentation
    /// composes the old tree with the new pane focused.
    func testASplitPanesFocusSurvivesATreeReadThatTheSelectionOvertakes() async throws {
        await startTerminal()
        let (presentation, _) = try XCTUnwrap(attachedServer())
        let writesBefore = core.callsTo("doc.set").count
        // How many of the presentation's replies were held, counted under the core's lock.
        final class Held { var presentation = 0 }
        let held = Held()
        // From the moment the split is written: the presentation's read of the tree that has the
        // new pane, and the store's read of the layout that selects it, both wait.
        core.update { core in
            core.holdReplyOnIf = { [unowned core] server, call in
                guard call.method == "terminal.list", core.calls.filter({ $0.method == "doc.set" }).count > writesBefore
                else { return false }
                if server === presentation { held.presentation += 1 }
                return true
            }
        }
        store.splitPane("right")
        await waitUntil("the presentation's tree read after the split is waiting for its reply") {
            core.lock.withLock { held.presentation } > 0
        }
        // The store reads the layout and selects the new pane, which asks for another tree.
        core.update { $0.holdReplyOnIf = nil }
        for server in core.lock.withLock({ core.connections }) where server !== presentation { server.releaseReplies() }
        await waitUntil("the store selects the split's new pane") { store.selectedPaneID == "t2" }
        // The stale read returns now, is rejected for the newer selection, and the old tree is composed.
        func lists() -> Int { core.lock.withLock { presentation.methods.filter { $0 == "terminal.list" }.count } }
        let listsAtRelease = lists()
        presentation.releaseReplies()
        // The rejected read was counted when it was sent. The loop's next iteration reads again, so
        // that call shows the rejection was handled, and with it the same iteration's drain() on
        // the old tree. drain() composes only once the compose interval (16 ms) has passed since the
        // last compose; the loop was blocked in the held read for far longer, so it has.
        await waitUntil("the presentation read the tree again after the rejected read (terminal.list calls: \(listsAtRelease) at release)") {
            lists() >= listsAtRelease + 1
        }
        await waitUntil("the surface shows both panes") { store.surface?.paneIDs == ["t1", "t2"] }
        await waitUntil("the surface focuses the new pane (focused: \(String(describing: store.surface?.focusedPaneID)))") {
            store.surface?.focusedPaneID == "t2"
        }
    }

    func testAllContinuityBreakEventsDiscardRetainedPaneFIFO() async throws {
        useHeldInput()
        await startTerminal()
        let (server, _) = try XCTUnwrap(attachedServer())
        for type in ["lost", "restarted", "finished", "missed"] {
            let subscriptions = core.callsTo("events.subscribe").count
            store.isTerminalPanelVisible = false
            store.sendPaste("discard \(type)", to: "t1")
            core.lock.withLock { server.holdsEvents = true }
            server.emit(type: type, terminal: type == "missed" ? nil : "t1")
            store.isTerminalPanelVisible = true
            await waitUntil("seq query for \(type)") { core.callsTo("events.subscribe").count > subscriptions }
            server.releaseEvents()
            let lost = CoreTerminalPresentation.text(of: .discarded(partSent: false, reason: type == "missed" ? .events : .program))
            await waitUntil("says that it is lost, \(type)") { store.inputError == lost }
            XCTAssertFalse(server.recordedFrames().contains { $0.kind == .data && String(decoding: $0.payload, as: UTF8.self).contains("discard") })
            store.sendText("fresh \(type)", to: "t1")
            await waitUntil("current input after \(type)") { server.recordedFrames().contains { $0.kind == .data && $0.payload == Data("fresh \(type)".utf8) } }
        }
    }

    func testObserverProbeInFlightNeverPromotesHiddenPaneAndKeepsItsFIFO() async throws {
        core.terminals += [CoreTerminal(address: "t2", cols: 120, rows: 40), CoreTerminal(address: "t3", cols: 120, rows: 40)]
        await startTerminal()
        let (server, _) = try XCTUnwrap(attachedServer())
        store.select(tabID: "tab-t2")
        await waitUntil("warm B") { store.surface?.paneIDs == ["t2"] }
        store.select(tabID: "tab-t1")
        await waitUntil("A restored") { store.surface?.paneIDs == ["t1"] }
        let activeBefore = core.callsTo("terminal.attach").filter { $0.params["terminal"] as? String == "t2" && $0.params["observe"] as? Bool == false }.count
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        store.updateTerminalHost(theme: theme, focused: false)
        core.update { core in
            core.holdReplyIf = { $0.method == "terminal.attach" && $0.params["terminal"] as? String == "t2" && $0.params["observe"] as? Bool == true }
        }
        store.select(tabID: "tab-t2")
        store.sendPaste("B FIFO", to: "t2")
        await waitUntil("B observer probe in flight") { core.callsTo("terminal.attach").last?.params["terminal"] as? String == "t2" }
        let probe = try XCTUnwrap(core.lock.withLock { server.attachChannels.last })
        store.select(tabID: "tab-t3")
        core.update { $0.holdReplyIf = nil }
        server.releaseReplies()
        await waitUntil("C shown") { store.surface?.paneIDs == ["t3"] }
        XCTAssertEqual(core.callsTo("terminal.attach").filter { $0.params["terminal"] as? String == "t2" && $0.params["observe"] as? Bool == false }.count, activeBefore)
        XCTAssertFalse(server.recordedFrames().contains { $0.channel == probe && ($0.kind == .data || $0.kind == .resize || ($0.kind == .focus && $0.payload == Data([1]))) })
        store.select(tabID: "tab-t2")
        await waitUntil("B reopens in background") { store.surface?.paneIDs == ["t2"] }
        XCTAssertEqual(core.callsTo("terminal.attach").last?.params["observe"] as? Bool, true)
        XCTAssertFalse(server.recordedFrames().contains { $0.kind == .data && $0.payload == Data("B FIFO".utf8) })
        store.updateTerminalHost(theme: theme, focused: true)
        await waitUntil("B FIFO resumes") { server.recordedFrames().contains { $0.kind == .data && $0.payload == Data("B FIFO".utf8) } }
    }

    func testTabSwitchReusesCachedTreeAcrossSelectAndFocus() async throws {
        core.terminals += [CoreTerminal(address: "t2", cols: 120, rows: 40), CoreTerminal(address: "t3", cols: 120, rows: 40)]
        await startTerminal()
        let listsBeforeSwitch = core.callsTo("terminal.list").count
        let docsBeforeSwitch = core.callsTo("doc.get").count
        store.select(tabID: "tab-t2")
        await waitUntil("tab-t2 shown") { store.surface?.paneIDs == ["t2"] }
        store.select(tabID: "tab-t1")
        await waitUntil("tab-t1 restored") { store.surface?.paneIDs == ["t1"] }
        XCTAssertEqual(core.callsTo("terminal.list").count, listsBeforeSwitch)
        XCTAssertEqual(core.callsTo("doc.get").count, docsBeforeSwitch)

        core.terminals += [CoreTerminal(address: "t4", cols: 120, rows: 40)]
        store.surfaceStream?.reconcileSelection(tabID: "tab-t4", paneID: "t4")
        await waitUntil("unknown tab triggers tree read") { store.surface?.paneIDs == ["t4"] }
        XCTAssertGreaterThan(core.callsTo("terminal.list").count, listsBeforeSwitch)
        XCTAssertGreaterThan(core.callsTo("doc.get").count, docsBeforeSwitch)
    }

}
