import SwiftUI
import XCTest
@testable import wooloo

/// Shortcuts, menu commands and the window's rename, close and search decisions, against a fake
/// Herdr server and documents in a disposable repository.
@MainActor
final class ContentCommandsTests: XCTestCase {
    /// The server's state; the responder reads it on the server's threads.
    private final class State {
        let lock = NSLock()
        var tabs: [[String: Any]] = [["tab_id": "w1:t1", "workspace_id": "w1", "label": "one"],
                                     ["tab_id": "w1:t2", "workspace_id": "w1", "label": "two"],
                                     ["tab_id": "w1:t3", "workspace_id": "w1", "label": "three"]]
        var workspaces: [[String: Any]] = [["workspace_id": "w1", "label": "project", "active_tab_id": "w1:t1"]]
        var panes: [[String: Any]] = [["pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "cwd": "/tmp/project"],
                                      ["pane_id": "w1:p2", "workspace_id": "w1", "tab_id": "w1:t2"],
                                      ["pane_id": "w1:p3", "workspace_id": "w1", "tab_id": "w1:t3"]]
        /// The pane's directory `pane.get` answers, after a `cd` the snapshot has not seen.
        var paneDirectory = "/tmp/project"
        var agents: [[String: Any]] = []

        func update(_ change: (State) -> Void) {
            lock.withLock { change(self) }
        }

        func snapshot() -> [String: Any] {
            ["result": ["snapshot": [
                "workspaces": workspaces,
                "tabs": tabs,
                "panes": panes,
                "agents": agents, "layouts": [],
                "focused_workspace_id": "w1", "focused_tab_id": "w1:t1", "focused_pane_id": "w1:p1"
            ] as [String: Any]]]
        }
    }

    private func installFileContexts(_ locations: [WorkspaceFileLocation]) async throws {
        state.update { state in
            state.workspaces = locations.map { ["workspace_id": $0.workspaceID, "label": $0.workspaceLabel,
                                                "worktree": ["checkout_path": $0.root]] }
            state.tabs = locations.map { ["workspace_id": $0.workspaceID, "tab_id": $0.workspaceID + ":t1", "label": "shell"] }
            state.panes = locations.map { ["workspace_id": $0.workspaceID, "tab_id": $0.workspaceID + ":t1",
                                           "pane_id": $0.workspaceID + ":p1", "cwd": $0.root] }
        }
        server.emit(["event": "workspace.changed"])
        await waitUntil("file contexts received") { herdr.snapshot?.workspaces.first?.workspaceID == locations.first?.workspaceID }
    }

    /// A window returning to a connection has no live surface yet, and a herdr-core
    /// presentation attaches no terminal while the panel counts as hidden. The panel must count
    /// as shown, and report its size, before the first surface, or neither ever comes (wooloo
    /// 0.3.28 after switching to another connection and back).
    func testTerminalPanelCountsAsShownAndSizedBeforeTheFirstSurface() async throws {
        await connect()
        herdr.isTerminalPanelVisible = false
        // The size the window had when it left this connection, wider than this window's panel.
        herdr.resizeSurface(cols: 400, rows: 100, cellWidth: 8, cellHeight: 16)
        let host = NSHostingView(rootView: ContentView(herdr: herdr, documents: documents, window: window, search: search))
        let nativeWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650), styleMask: .borderless,
                                    backing: .buffered, defer: false)
        nativeWindow.isReleasedWhenClosed = false
        nativeWindow.contentView = host
        nativeWindow.orderFront(nil)
        defer { nativeWindow.close() }
        host.layoutSubtreeIfNeeded()
        await waitUntil("panel shown without a surface") { herdr.isTerminalPanelVisible }
        XCTAssertNil(herdr.surfaceLayout, "No live surface: the panel shows the pane text")
        await waitUntil("panel measured without a surface") { herdr.surfaceCols < 400 }
        window.showsSearchTab = true
        documents.activeID = WorkspaceSearchModel.tabID
        await waitUntil("Search hides the terminal") { !herdr.isTerminalPanelVisible }
        documents.activeID = nil
        await waitUntil("terminal returns after Search") { herdr.isTerminalPanelVisible }

    }

    func testHiddenSidebarTracksSpaceAndRootAndKeepsOtherWindowsIndependent() async throws {
        let other = try sandbox.repository("other", files: ["a.txt": "other\n"])
        await connect()
        try await installFileContexts([repo, other])
        herdr.select(workspaceID: repo.workspaceID)
        let firstLocation = try XCTUnwrap(WorkspaceContext(store: herdr).location)
        let otherLocation = WorkspaceFileLocation(machine: nil, session: herdr.sessionName, workspaceID: other.workspaceID,
                                                  workspaceLabel: other.workspaceLabel, root: other.root)
        window.showsFilesSidebar = false
        let secondDocuments = WorkspaceDocumentStore(persistence: nil)
        let secondWindow = ContentWindowModel()
        secondWindow.showsFilesSidebar = false
        let secondSearch = WorkspaceSearchModel()
        let hosts = [NSHostingView(rootView: ContentView(herdr: herdr, documents: documents, window: window, search: search)),
                     NSHostingView(rootView: ContentView(herdr: herdr, documents: secondDocuments, window: secondWindow, search: secondSearch))]
        let nativeWindows = hosts.map { host -> NSWindow in
            let result = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            result.isReleasedWhenClosed = false
            result.contentView = host
            result.orderFront(nil)
            host.layoutSubtreeIfNeeded()
            return result
        }
        defer { for nativeWindow in nativeWindows { nativeWindow.close() } }
        await waitUntil("initial hidden context") { search.location?.identity == firstLocation.identity && secondSearch.location?.identity == firstLocation.identity }
        let initial = WorkspaceContext(store: herdr)
        let liveCommands = ContentCommands(window: window, herdr: herdr, documents: documents, search: search,
                                          explorerLocation: initial.location, workspaceContext: initial)
        liveCommands.newUntitledFile()
        documents.documents[0].text = "unsaved in first window"
        XCTAssertTrue(secondDocuments.documents.isEmpty)
        window.quickOpen.present(at: firstLocation, recents: [], current: nil)
        herdr.select(workspaceID: other.workspaceID)
        // Before SwiftUI's transition runs, a captured command must already reject the old root.
        liveCommands.newUntitledFile()
        XCTAssertEqual(documents.documents.count, 1)
        // The Review buttons read the same answer: a captured command of the old Space cannot open a review either (#415).
        XCTAssertFalse(liveCommands.canOpenReview)
        liveCommands.openReview(root: repo.root, entering: nil)
        XCTAssertTrue(documents.documents.filter { $0.kind == .review }.isEmpty)
        await waitUntil("hidden sidebar follows space") { search.location?.identity == otherLocation.identity && documents.space == WorkspaceContext(store: herdr).space }
        XCTAssertFalse(window.quickOpen.isPresented)
        XCTAssertTrue(documents.visibleDocuments.isEmpty)
        let current = WorkspaceContext(store: herdr)
        let currentCommands = ContentCommands(window: window, herdr: herdr, documents: documents, search: search,
                                              explorerLocation: current.location, workspaceContext: current)
        currentCommands.newUntitledFile()
        XCTAssertTrue(currentCommands.canOpenReview)
        XCTAssertEqual(documents.visibleDocuments.first?.location.identity, otherLocation.identity)
        currentCommands.perform("quick_open")
        XCTAssertEqual(window.quickOpen.location?.identity, otherLocation.identity)
        // A root change within this Space must update file commands without moving its documents.
        state.update { state in
            state.workspaces[1]["worktree"] = ["checkout_path": repo.root]
        }
        server.emit(["event": "workspace.changed"])
        await waitUntil("same Space follows root") { search.location?.root == repo.root }
        XCTAssertFalse(window.quickOpen.isPresented)
        XCTAssertEqual(documents.visibleDocuments.first?.location.identity, otherLocation.identity)
        herdr.select(workspaceID: repo.workspaceID)
        await waitUntil("original dirty tab restored") { documents.visibleDocuments.first?.text == "unsaved in first window" }
        XCTAssertTrue(secondDocuments.documents.isEmpty)
    }

    func testRelatedDocumentUsesItsOwnRootButRejectsAnotherSpace() async throws {
        let other = try sandbox.repository("other", files: ["a.txt": "other\n"])
        await connect()
        try await installFileContexts([repo, other])
        herdr.select(workspaceID: repo.workspaceID)
        let context = WorkspaceContext(store: herdr)
        documents.showSpace(context.space)
        // An open document may be outside the current Space root (for example a terminal link).
        var source = WorkspaceDocument(space: context.space, location: other, path: "a.txt", kind: .file)
        source.isLoading = false
        documents.documents = [source]
        let scoped = ContentCommands(window: window, herdr: herdr, documents: documents, search: search,
                                     explorerLocation: context.location, workspaceContext: context)
        scoped.openRelatedDocument(.change, path: source.path, sourceID: source.backupID)
        XCTAssertEqual(documents.documents.count, 2)
        XCTAssertEqual(documents.documents.last?.location, other)
        herdr.select(workspaceID: other.workspaceID)
        scoped.openRelatedDocument(.file, path: "another.txt", sourceID: source.backupID)
        XCTAssertEqual(documents.documents.count, 2, "The live selection changed before the transition callback")
        await waitUntil("no document is loading") { !documents.documents.contains(where: { $0.isLoading }) }
    }

    func testSessionPickerFromRemoteUsesTheLastLocalSession() {
        let previousSSH = WorkspaceFiles.sshExecutable
        defer { WorkspaceFiles.sshExecutable = previousSSH }
        WorkspaceFiles.sshExecutable = "/usr/bin/false"
        sessionDefaults.set(sessionSuite, forKey: "HerdrLastSession")
        herdr.connect(to: HerdrMachineProfile(id: "remote", label: "Remote", target: "absent",
                                             session: "agents", enabled: true))
        commands.perform("switch_session")
        XCTAssertEqual(window.requestedSessionName, sessionSuite)
        XCTAssertEqual(herdr.sessionName, "agents")
        XCTAssertTrue(window.showsSessionPicker)
    }

    private let state = State()
    private var root: URL!
    private var savedRoot: URL!
    private let sessionSuite = "test-herdr-session-\(UUID().uuidString)"
    private var sessionDefaults: UserDefaults!
    private var server: FakeHerdrServer!
    private var herdr: HerdrStore!
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var window: ContentWindowModel!
    private var documents: WorkspaceDocumentStore!
    private var search: WorkspaceSearchModel!
    private var copied: [String] = []
    private var revealed: [String] = []
    private var beeps = 0
    private var focusedAgents: [String] = []
    private var appConfigReloads = 0
    private var updateChecks = 0
    private var setupReopens = 0
    private var canCheckForUpdates = true
    private var fileResultsForgotten = 0
    private var lineWrappingToggles = 0

    override func setUp() async throws {
        // Short, so socket paths stay under the 104-byte limit.
        root = URL(fileURLWithPath: "/private/tmp/wooloo-tests/\(UUID().uuidString.prefix(8))")
        sessionDefaults = try XCTUnwrap(UserDefaults(suiteName: sessionSuite))
        savedRoot = HerdrStore.sessionRoot
        HerdrStore.sessionRoot = root
        herdr = HerdrStore(sessionDefaults: sessionDefaults)
        server = try FakeHerdrServer(path: herdr.socketPath) { [state] method, _ in
            state.lock.lock()
            defer { state.lock.unlock() }
            switch method {
            case "session.snapshot": return state.snapshot()
            case "pane.read": return ["result": ["read": ["text": ""]]]
            case "pane.get":
                return ["result": ["pane": ["pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1",
                                            "cwd": state.paneDirectory]]]
            case "server.reload_config": return ["result": ["status": "applied"]]
            case "workspace.create": return ["result": ["workspace": ["workspace_id": "w1"]]]
            case "tab.create": return ["result": ["tab": ["tab_id": "w1:t1"]]]
            default: return ["result": [:]]
            }
        }
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        window = ContentWindowModel()
        documents = WorkspaceDocumentStore()
        search = WorkspaceSearchModel()
    }

    override func tearDown() async throws {
        herdr.stop()
        server.stop()
        HerdrStore.sessionRoot = savedRoot
        sessionDefaults?.removePersistentDomain(forName: sessionSuite)
        try? FileManager.default.removeItem(at: root)
        sandbox.tearDown()
    }

    private var commands: ContentCommands {
        ContentCommands(window: window, herdr: herdr, documents: documents, search: search,
                        explorerLocation: repo,
                        effects: ContentCommandEffects(
                            reloadAppConfig: { self.appConfigReloads += 1 },
                            focusAgent: {
                                self.focusedAgents.append($0.paneID)
                                return true
                            },
                            forgetRecentFileResults: { self.fileResultsForgotten += 1 },
                            toggleLineWrapping: { self.lineWrappingToggles += 1 },
                            copy: { self.copied.append($0) },
                            reveal: { self.revealed.append($0) },
                            beep: { self.beeps += 1 },
                            canCheckForUpdates: { self.canCheckForUpdates },
                            checkForUpdates: { self.updateChecks += 1 },
                            reopenSetup: { self.setupReopens += 1 }))
    }

    /// Next Agent Needing You goes through every waiting agent of the connection in the
    /// sidebar's order, wrapping around, and applies only while one waits.
    func testNextWaitingAgentCyclesThroughBlockedAgents() async throws {
        await connect()
        let item = try XCTUnwrap(WoolooCommandItem.named("next_waiting_agent"))
        XCTAssertFalse(item.isAvailable(commands.availability), "No agent waits yet")
        commands.perform("next_waiting_agent")
        XCTAssertEqual(beeps, 1)
        XCTAssertEqual(focusedAgents, [])

        state.update { state in
            state.agents = ["w1:p1": "working", "w1:p2": "blocked", "w1:p3": "blocked"].sorted { $0.key < $1.key }.map {
                ["pane_id": $0.key, "workspace_id": "w1", "tab_id": "w1:t" + $0.key.suffix(1),
                 "agent": "claude", "display_agent": "Claude", "agent_status": $0.value]
            }
        }
        server.emit(["event": "pane.agent_status_changed"])
        await waitUntil("agents received") { herdr.session?.agents.count == 3 }
        XCTAssertTrue(item.isAvailable(commands.availability))

        commands.perform("next_waiting_agent")
        XCTAssertEqual(focusedAgents, ["w1:p2"], "From a pane that does not wait, the first request")
        herdr.select(workspaceID: "w1", tabID: "w1:t3", paneID: "w1:p3")
        commands.perform("next_waiting_agent")
        XCTAssertEqual(focusedAgents, ["w1:p2", "w1:p2"], "After the last request it wraps to the first")
    }

    func testNextFinishedAgentOpensAgentsReadyToReview() async throws {
        await connect()
        let item = try XCTUnwrap(WoolooCommandItem.named("next_finished_agent"))
        XCTAssertFalse(item.isAvailable(commands.availability), "Nothing finished yet")
        state.update { state in
            state.agents = ["w1:p1": "working", "w1:p2": "done", "w1:p3": "blocked"].sorted { $0.key < $1.key }.map {
                ["pane_id": $0.key, "workspace_id": "w1", "tab_id": "w1:t" + $0.key.suffix(1),
                 "agent": "claude", "display_agent": "Claude", "agent_status": $0.value]
            }
        }
        server.emit(["event": "pane.agent_status_changed"])
        await waitUntil("agents received") { herdr.session?.agents.count == 3 }
        XCTAssertTrue(item.isAvailable(commands.availability))
        commands.perform("next_finished_agent")
        XCTAssertEqual(focusedAgents, ["w1:p2"], "Only the finished agent, not the waiting one")
    }

    private func connect() async {
        herdr.start()
        await waitUntil("connected") { herdr.isConnected && herdr.selectedTabID == "w1:t1" }
    }

    private func requests(_ method: String) -> [FakeHerdrServer.Request] {
        server.requests.filter { $0.method == method }
    }

    /// Opens a.txt and, when `edited`, gives it unsaved edits.
    private func openDocument(edited: Bool = false) async throws -> String {
        documents.open(.file, path: "a.txt", at: repo)
        await waitUntil("loaded") { documents.documents.first?.isLoading == false }
        let id = try XCTUnwrap(documents.documents.first?.id)
        if edited { documents.documents[0].text = "edited\n" }
        return id
    }

    func testPendingCloseAndRenameKeepOriginalDestinationWithCollidingIDs() async throws {
        await connect()
        let other = HerdrStore(sessionDefaults: sessionDefaults)
        other.setPresentationActive(false)
        let otherServer = try FakeHerdrServer(path: root.appendingPathComponent("sessions/other/herdr.sock").path) { [state] method, _ in
            method == "session.snapshot" ? state.snapshot() : ["result": [:]]
        }
        defer { other.stop(); otherServer.stop() }
        other.connect(to: "other")
        await waitUntil("other destination connected") { other.isConnected }
        window.commandStore = herdr
        window.closeTarget = .workspace("w1", "project")
        window.renameTarget = .workspace("w1")
        window.renameText = "original destination"
        window.commandStore = other
        let otherCommands = ContentCommands(window: window, herdr: other, documents: documents, search: search)
        otherCommands.commitClose()
        otherCommands.commitRename()
        await waitUntil("commands reached original server") {
            self.requests("workspace.close").count == 1 && self.requests("workspace.rename").count == 1
        }
        XCTAssertFalse(otherServer.requests.contains { $0.method == "workspace.close" || $0.method == "workspace.rename" })
    }

    func testPendingActionIsRejectedAfterConnectionGenerationChanges() async {
        await connect()
        window.commandStore = herdr
        window.closeTarget = .workspace("w1", "project")
        herdr.stop()
        herdr.start()
        await waitUntil("reconnected") { herdr.isConnected }
        commands.commitClose()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(requests("workspace.close").isEmpty)
    }

    // MARK: Terminal links

    /// A Command-clicked path starts from the pane's directory now, opens inside the Space at its
    /// line, or on its own outside it; a folder shows in Finder, and a missing path beeps.
    func testTerminalPathsOpenInTheSpaceOrOnTheirOwn() async throws {
        await connect()
        try sandbox.write(["nested/c.txt": "c\n"], in: "repo")
        try sandbox.write(["b.txt": "b\n"], in: "other")
        state.update { $0.paneDirectory = repo.root + "/nested" }

        await commands.openTerminalFile(TerminalFileReference(path: "../a.txt", line: 1, column: 3), paneID: "w1:p1").value
        let inside = try XCTUnwrap(documents.documents.last)
        XCTAssertEqual(inside.location, repo)
        XCTAssertEqual(inside.path, "a.txt")
        XCTAssertEqual(inside.reveal?.line, 1)
        XCTAssertEqual(inside.reveal?.range, NSRange(location: 2, length: 0))

        await commands.openTerminalFile(TerminalFileReference(path: sandbox.path("other/b.txt")), paneID: "w1:p1").value
        let outside = try XCTUnwrap(documents.documents.last)
        XCTAssertEqual(outside.location.root, sandbox.path("other"))
        XCTAssertEqual(outside.location.workspaceID, repo.workspaceID)
        XCTAssertEqual(outside.path, "b.txt")
        XCTAssertEqual(documents.activeID, outside.id)

        await commands.openTerminalFile(TerminalFileReference(path: "."), paneID: "w1:p1").value
        XCTAssertEqual(revealed, [repo.root + "/nested"])
        await commands.openTerminalFile(TerminalFileReference(path: "missing.txt"), paneID: "w1:p1").value
        XCTAssertEqual(beeps, 1)
        XCTAssertEqual(documents.documents.count, 2)
    }

    func testHoverUsesCurrentDirectoryWithoutANewSnapshotAndClickReusesIt() async throws {
        await connect()
        try sandbox.write(["sub/a.txt": "hello"], in: "repo")
        state.update { $0.paneDirectory = repo.root + "/sub" }
        let file = TerminalFileReference(path: "a.txt", line: 4)
        var answered = false
        XCTAssertNil(herdr.terminalFileLinks.exists(file, paneID: "w1:p1") { answered = true })
        await waitUntil("the path is checked") { answered }
        XCTAssertTrue(answered)
        XCTAssertEqual(herdr.terminalFileLinks.known(file, paneID: "w1:p1"), true)
        // A different server directory must not affect the already resolved click.
        state.update { $0.paneDirectory = "/missing" }
        var opening: Task<Void, Never>?
        XCTAssertTrue(herdr.terminalFileLinks.open(file, paneID: "w1:p1") { resolved in
            opening = self.commands.openTerminalFile(file, paneID: "w1:p1", resolved: resolved)
        })
        await opening?.value
        XCTAssertEqual(documents.documents.last?.path, "sub/a.txt")
        XCTAssertEqual(beeps, 0)
    }

    // MARK: Tabs

    func testPreviousAndNextTabWrapAroundTheSpace() async {
        await connect()
        documents.activeID = "doc"
        commands.perform("previous_tab")
        XCTAssertEqual(herdr.selectedTabID, "w1:t3", "Previous from the first tab wraps to the last")
        XCTAssertNil(documents.activeID, "Switching tabs shows the terminal")
        commands.perform("next_tab")
        XCTAssertEqual(herdr.selectedTabID, "w1:t1", "Next from the last tab wraps to the first")
        commands.perform("next_tab")
        XCTAssertEqual(herdr.selectedTabID, "w1:t2")
        commands.perform("previous_tab")
        XCTAssertEqual(herdr.selectedTabID, "w1:t1")
    }

    func testSwitchTabSelectsByPositionAndIgnoresMissingOnes() async {
        await connect()
        documents.activeID = "doc"
        commands.perform("switch_tab_9")
        XCTAssertEqual(herdr.selectedTabID, "w1:t1")
        XCTAssertEqual(documents.activeID, "doc", "An absent tab leaves the main panel alone")
        commands.perform("switch_tab_3")
        XCTAssertEqual(herdr.selectedTabID, "w1:t3")
        XCTAssertEqual(herdr.selectedPaneID, "w1:p3")
        XCTAssertNil(documents.activeID)
    }

    func testNewSpaceAndTabShowTheTerminalAndAskHerdr() async {
        await connect()
        documents.activeID = "doc"
        commands.perform("new_tab")
        XCTAssertEqual(documents.activeID, "doc", "Keep the document until creation succeeds")
        await waitUntil("tab opens terminal after success") { documents.activeID == nil }
        documents.activeID = "doc"
        commands.perform("new_workspace")
        XCTAssertEqual(documents.activeID, "doc", "Keep the document until creation succeeds")
        await waitUntil("Space opens terminal after success") { documents.activeID == nil }
        await waitUntil("created") { !requests("tab.create").isEmpty && !requests("workspace.create").isEmpty }
        XCTAssertEqual(requests("tab.create").first?.params["workspace_id"] as? String, "w1")
    }

    // MARK: Without a selection

    func testSelectionCommandsDoNothingBeforeASpaceIsSelected() {
        documents.activeID = "doc"
        for action in ["previous_tab", "next_tab", "switch_tab_1", "rename_workspace", "close_workspace",
                       "rename_tab", "close_tab", "close_pane", "copy_pane_cwd", "reveal_pane_cwd",
                       "not_a_command"] {
            commands.perform(action)
        }
        XCTAssertNil(window.renameTarget)
        XCTAssertEqual(window.renameText, "")
        XCTAssertNil(window.closeTarget)
        XCTAssertEqual(documents.activeID, "doc")
        XCTAssertEqual(copied + revealed, [])
    }

    // MARK: Rename and close

    func testRenameAndCloseAskAboutTheSelection() async {
        await connect()
        commands.perform("rename_workspace")
        XCTAssertEqual(window.renameTarget, .workspace("w1"))
        XCTAssertEqual(window.renameText, "project")
        commands.perform("rename_tab")
        XCTAssertEqual(window.renameTarget, .tab("w1:t1"))
        XCTAssertEqual(window.renameText, "one")
        commands.perform("close_workspace")
        XCTAssertEqual(window.closeTarget, .workspace("w1", "project"))
        commands.perform("close_tab")
        XCTAssertEqual(window.closeTarget, .tab("w1:t1", "one"))
        commands.perform("close_pane")
        XCTAssertEqual(window.closeTarget, .pane("w1:p1"))
        XCTAssertTrue(server.requests.allSatisfy { !$0.method.hasSuffix(".close") && !$0.method.hasSuffix(".rename") },
                      "Nothing changes before confirmation")
    }

    func testTheOnlyTabAsksToCloseItsSpaceAndCancellationKeepsTheSession() async {
        state.update { $0.tabs.removeLast(2) }
        await connect()
        commands.perform("close_tab")
        XCTAssertEqual(window.closeTarget, .lastTab("w1", "project"))
        documents.activeID = "doc"
        commands.cancelClose()
        XCTAssertNil(window.closeTarget)
        XCTAssertNil(documents.activeID)
        XCTAssertEqual(herdr.selectedTabID, "w1:t1")
        XCTAssertEqual(herdr.selectedPaneID, "w1:p1")
        XCTAssertTrue(server.requests.allSatisfy { !$0.method.hasSuffix(".close") && $0.method != "tab.create" },
                      "Keeping the Space must preserve the exact running session")
    }

    func testConfirmingLastTabClosesWorkspaceInsteadOfTab() async {
        state.update { $0.tabs.removeLast(2) }
        await connect()
        commands.perform("close_current_tab")
        XCTAssertEqual(window.closeTarget, .lastTab("w1", "project"))
        commands.commitClose()
        await waitUntil("space closed") { !requests("workspace.close").isEmpty }
        XCTAssertEqual(requests("workspace.close").first?.params["workspace_id"] as? String, "w1")
        XCTAssertTrue(requests("tab.close").isEmpty)
    }

    func testLastPaneAsksAboutSpaceButSplitPaneClosesOnlyPane() async {
        await connect()
        commands.requestClosePane("w1:p1")
        XCTAssertEqual(window.closeTarget, .pane("w1:p1"))
        let previous = try! XCTUnwrap(herdr.snapshot)
        herdr.receive(HerdrSnapshot(workspaces: previous.workspaces, tabs: [previous.tabs[0]],
                                    panes: [previous.panes[0]], agents: [], layouts: [],
                                    focusedWorkspaceID: "w1", focusedTabID: "w1:t1", focusedPaneID: "w1:p1"))
        commands.requestClosePane("w1:p1")
        XCTAssertEqual(window.closeTarget, .lastTab("w1", "project"))
    }

    func testCommitRenameTrimsTheNameAndSkipsEmptyOnes() async {
        await connect()
        window.renameTarget = .workspace("w1")
        window.renameText = "   "
        commands.commitRename()
        XCTAssertNil(window.renameTarget)
        window.renameTarget = .tab("w1:t2")
        window.renameText = "\n"
        commands.commitRename()
        window.renameTarget = .workspace("w1")
        window.renameText = "  renamed \n"
        commands.commitRename()
        XCTAssertNil(window.renameTarget)
        window.renameTarget = .tab("w1:t2")
        window.renameText = "two"
        commands.commitRename()
        await waitUntil("renamed") { !requests("workspace.rename").isEmpty && !requests("tab.rename").isEmpty }
        XCTAssertEqual(requests("workspace.rename").count, 1, "An empty name does not rename a Space")
        XCTAssertEqual(requests("workspace.rename").first?.params["label"] as? String, "renamed")
        XCTAssertEqual(requests("tab.rename").count, 1, "An empty name does not rename a tab")
        XCTAssertEqual(requests("tab.rename").first?.params["tab_id"] as? String, "w1:t2")
        XCTAssertEqual(requests("tab.rename").first?.params["label"] as? String, "two",
                       "An unchanged name is still sent")
    }

    func testAnEmptyAgentNameRestoresTheDetectedName() async {
        await connect()
        window.renameTarget = .agent("w1:p1")
        window.renameText = " "
        commands.commitRename()
        window.renameTarget = .agent("w1:p2")
        window.renameText = " reviewer "
        commands.commitRename()
        XCTAssertNil(window.renameTarget)
        await waitUntil("renamed") { requests("agent.rename").count == 2 }
        let renames = requests("agent.rename").sorted { ($0.params["target"] as? String ?? "") < ($1.params["target"] as? String ?? "") }
        XCTAssertEqual(renames[0].params["target"] as? String, "w1:p1")
        XCTAssertTrue(renames[0].params["name"] is NSNull)
        XCTAssertEqual(renames[1].params["name"] as? String, "reviewer")
    }

    func testCommitRenameWithoutATargetDoesNothing() async {
        await connect()
        window.renameText = "name"
        commands.commitRename()
        commands.commitClose()
        window.closeTarget = .pane("w1:p2")
        commands.commitClose()
        await waitUntil("closed") { !requests("pane.close").isEmpty }
        XCTAssertTrue(server.requests.allSatisfy { !$0.method.hasSuffix(".rename") })
    }

    func testCommitCloseClosesTheTargetAndClearsIt() async {
        await connect()
        documents.activeID = "doc"
        window.closeTarget = .tab("w1:t2", "two")
        commands.commitClose()
        XCTAssertNil(window.closeTarget)
        XCTAssertEqual(documents.activeID, "doc")
        window.closeTarget = .pane("w1:p3")
        commands.commitClose()
        window.closeTarget = .workspace("w1", "project")
        commands.commitClose()
        XCTAssertNil(window.closeTarget)
        XCTAssertEqual(documents.activeID, "doc", "Sending a close must preserve the document until a successful snapshot transition")
        await waitUntil("closed") {
            !requests("tab.close").isEmpty && !requests("pane.close").isEmpty && !requests("workspace.close").isEmpty
        }
        XCTAssertEqual(requests("tab.close").first?.params["tab_id"] as? String, "w1:t2")
        XCTAssertEqual(requests("pane.close").first?.params["pane_id"] as? String, "w1:p3")
        XCTAssertEqual(requests("workspace.close").first?.params["workspace_id"] as? String, "w1")
    }

    // MARK: Close current tab

    func testCloseCurrentTabClosesSearchThenDocumentsThenTheTerminalTab() async throws {
        await connect()
        let id = try await openDocument()
        commands.openSearch(replace: false)
        commands.perform("close_current_tab")
        XCTAssertFalse(window.showsSearchTab)
        XCTAssertNil(documents.activeID)
        XCTAssertEqual(documents.documents.count, 1, "Closing search keeps documents open")

        documents.activeID = id
        commands.perform("close_current_tab")
        XCTAssertTrue(documents.documents.isEmpty)
        XCTAssertNil(window.closeTarget)

        commands.perform("close_current_tab")
        XCTAssertEqual(window.closeTarget, .tab("w1:t1", "one"))
    }

    func testClosingAnEditedDocumentAsksFirst() async throws {
        let id = try await openDocument(edited: true)
        commands.perform("close_current_tab")
        XCTAssertEqual(window.pendingCloseDocumentID, id)
        XCTAssertEqual(documents.documents.count, 1)
        commands.closeDocument(id, force: true)
        XCTAssertTrue(documents.documents.isEmpty)
    }

    func testClosingSearchWhileADocumentIsShownKeepsTheDocument() async throws {
        let id = try await openDocument()
        commands.openSearch(replace: false)
        documents.activeID = id
        commands.closeSearch()
        XCTAssertFalse(window.showsSearchTab)
        XCTAssertEqual(documents.activeID, id)
    }

    func testImageTabsDisableTextEditingAndFindCommands() async throws {
        try ImageFixtures.data().write(to: URL(fileURLWithPath: repo.absolutePath("sample.png")))
        documents.open(.file, path: "sample.png", at: repo)
        await waitUntil("no document is loading") { !documents.documents.contains(where: \.isLoading) }
        XCTAssertNotNil(documents.documents.first?.image)
        let available = commands.availability
        XCTAssertTrue(available.hasReadOnlyDocument)
        for command in ["editor_save", "editor_find", "editor_find_next", "editor_find_previous", "editor_find_replace",
                        "editor_go_to_line"] {
            XCTAssertFalse(try XCTUnwrap(WoolooCommandItem.named(command)).isAvailable(available), command)
        }
    }

    // MARK: Untitled files

    /// New Untitled File opens an empty tab at the explorer's location; saving it asks where,
    /// then refreshes the explorer and leaves the file's own tab.
    func testNewUntitledFileSavesWhereTheSheetSays() async throws {
        commands.perform("new_untitled_file")
        let id = try XCTUnwrap(documents.activeID)
        XCTAssertEqual(documents.document(id)?.title, "Untitled-1")
        XCTAssertEqual(documents.document(id)?.location.identity, repo.identity)
        XCTAssertTrue(commands.availability.hasFileDocument, "Editor commands apply to an untitled file")

        documents.documents[0].text = "hello\n"
        commands.saveDocument(id)
        XCTAssertEqual(window.saveAsDocumentID, id, "Saving an untitled file asks for a path")
        XCTAssertEqual(window.fileRefreshVersion, 0)

        let refused = await commands.saveUntitled(as: "a.txt")
        XCTAssertNotNil(refused)
        XCTAssertEqual(window.saveAsDocumentID, id, "The sheet stays open on an error")

        let error = await commands.saveUntitled(as: "hello.txt")
        XCTAssertNil(error)
        XCTAssertNil(window.saveAsDocumentID)
        XCTAssertEqual(window.fileRefreshVersion, 1)
        XCTAssertEqual(try sandbox.read("hello.txt", in: "repo"), "hello\n")
        XCTAssertEqual(documents.activeID.flatMap(documents.document)?.path, "hello.txt")
    }

    /// Save and Save As… in the File menu (#585): each only while it has something to write, and Save As… only for a file
    /// that has no path yet.
    func testSaveAppliesToAFileWithEditsAndSaveAsToAnUntitledOne() async throws {
        func applies() -> [String] {
            let availability = commands.availability
            return ["editor_save", "editor_save_as"].filter { WoolooCommandItem.named($0)?.isAvailable(availability) == true }
        }
        XCTAssertEqual(applies(), [], "no file")
        let id = try await openDocument()
        XCTAssertEqual(applies(), [], "nothing to save")
        let index = try XCTUnwrap(documents.documents.firstIndex { $0.id == id })
        documents.documents[index].text += "edited\n"
        XCTAssertEqual(applies(), ["editor_save"])
        XCTAssertNil(commands.availability.titles["editor_save"])

        commands.perform("new_untitled_file")
        XCTAssertEqual(applies(), ["editor_save", "editor_save_as"])
        XCTAssertEqual(commands.availability.titles["editor_save"], "Save…", "it asks where")

        // Each reaches the shown editor once.
        var performed: [EditorCommand] = []
        let editor = UUID()
        window.editor.register(editor) { performed.append($0) }
        defer { window.editor.unregister(editor) }
        commands.perform("editor_save")
        commands.perform("editor_save_as")
        XCTAssertEqual(performed, [.save, .saveAs])

        window.saveAsDocumentID = documents.activeID
        commands.perform("editor_save")
        XCTAssertEqual(performed.count, 2, "the sheet that asks where covers the file")
    }

    func testNewUntitledFileNeedsTheExplorersLocation() {
        let commands = ContentCommands(window: window, herdr: herdr, documents: documents, search: search)
        commands.perform("new_untitled_file")
        XCTAssertTrue(documents.documents.isEmpty)
        XCTAssertFalse(WoolooCommandItem.named("new_untitled_file")!.isAvailable(commands.availability))
    }

    // MARK: Search

    func testOpenSearchShowsTheSearchTabOnTheExplorersLocation() {
        commands.perform("project_search")
        XCTAssertTrue(window.showsSearchTab)
        XCTAssertFalse(search.showsReplace)
        XCTAssertEqual(documents.activeID, WorkspaceSearchModel.tabID)
        XCTAssertEqual(search.location?.identity, repo.identity)
        XCTAssertEqual(search.focusRequest, 1)

        commands.perform("project_replace")
        XCTAssertTrue(search.showsReplace)
        XCTAssertEqual(search.focusRequest, 2)
        commands.perform("project_search")
        XCTAssertTrue(search.showsReplace, "Find keeps the replace field once shown")
        XCTAssertEqual(search.focusRequest, 3)
    }

    func testSearchSeesUnsavedEditsAndReloadsReplacedFiles() async throws {
        _ = try await openDocument(edited: true)
        XCTAssertFalse(search.hasUnsavedEdits(repo, "a.txt"), "Hooks are installed when search opens")
        commands.openSearch(replace: true)
        XCTAssertTrue(search.hasUnsavedEdits(repo, "a.txt"))
        XCTAssertFalse(search.hasUnsavedEdits(repo, "b.txt"))
        search.didModifyFiles(repo, ["a.txt"])
        XCTAssertEqual(window.fileRefreshVersion, 1)
        XCTAssertEqual(documents.documents.first?.text, "edited\n", "Unsaved edits are not reloaded")
    }

    /// Overwrite, from the alert a save over a newer file shows, writes through the store and
    /// refreshes the explorer.
    func testOverwritingANewerFileSavesTheBufferAndRefreshes() async throws {
        let id = try await openDocument(edited: true)
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        commands.saveDocument(id)
        await waitUntil("asks") { documents.documents.first?.asksToOverwrite == true }
        commands.overwriteDocument(id)
        await waitUntil("saved") { window.fileRefreshVersion == 1 }
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "edited\n")
        XCTAssertEqual(documents.documents.first?.asksToOverwrite, false)
    }

    /// The alert asks about the document whose save would overwrite a newer file; Reload
    /// discards the edits and Cancel, also Escape, keeps them unsaved.
    func testTheOverwriteAlertsButtonsReloadOrKeepTheEdits() async throws {
        XCTAssertEqual(DocumentOverwriteChoice.allCases.map(\.title), ["Overwrite", "Reload", "Cancel"])
        XCTAssertEqual(DocumentOverwriteChoice.allCases.map(\.role), [nil, .destructive, .cancel])
        let id = try await openDocument(edited: true)
        XCTAssertNil(commands.overwriteTarget)
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        commands.saveDocument(id)
        await waitUntil("asks") { commands.overwriteTarget?.id == id }
        XCTAssertEqual(commands.overwriteTarget.map(DocumentOverwriteChoice.title), "“a.txt” changed on disk")

        commands.resolveOverwrite(id, .cancel)
        XCTAssertNil(commands.overwriteTarget)
        XCTAssertEqual(documents.documents.first?.text, "edited\n", "Cancel keeps the edits")
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "theirs\n")

        commands.saveDocument(id)
        await waitUntil("asks again") { commands.overwriteTarget?.id == id }
        commands.resolveOverwrite(id, .reload)
        await waitUntil("reloaded") { documents.documents.first?.text == "theirs\n" }
        XCTAssertNil(commands.overwriteTarget)
        XCTAssertFalse(documents.documents.first?.isDirty ?? true)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "theirs\n")
    }

    // MARK: Window and effects

    func testWindowCommandsChangeTheWindowsState() async {
        await connect()
        commands.perform("help")
        XCTAssertTrue(window.showsSettings)
        XCTAssertTrue(window.settingsShowShortcuts)
        window.showsSettings = false
        commands.perform("settings")
        XCTAssertTrue(window.showsSettings)
        XCTAssertFalse(window.settingsShowShortcuts)
        window.showsSettings = false
        commands.perform("editor_help")
        XCTAssertTrue(window.showsEditorHelp, "the Help menu's editor help opens its own sheet")
        XCTAssertEqual(window.editorHelpTopic, .changedOnDisk)
        XCTAssertFalse(window.showsSettings)
        window.showsEditorHelp = false
        commands.showEditorHelp(EditorHelp.bannerTopic)
        XCTAssertEqual(window.editorHelpTopic, .keepMine, "the banner's topic")
        window.showsEditorHelp = false
        window.showsSettings = true
        commands.showEditorHelp()
        XCTAssertFalse(window.showsEditorHelp, "no help is queued behind another sheet")
        XCTAssertTrue(commands.availability.hasSheet)
        window.showsSettings = false
        window.saveAsDocumentID = "a-document"
        XCTAssertTrue(window.hasSheet, "Save As is a sheet too")
        commands.showEditorHelp()
        XCTAssertFalse(window.showsEditorHelp, "nor behind Save As")
        window.saveAsDocumentID = nil
        XCTAssertFalse(window.hasSheet)
        window.showsSettings = false
        commands.perform("remote_access")
        XCTAssertTrue(window.showsSettings)
        XCTAssertTrue(window.settingsShowRemoteAccess)
        XCTAssertFalse(window.settingsShowShortcuts)
        window.showsSettings = false

        commands.perform("toggle_sidebar")
        XCTAssertFalse(window.showsSidebar)
        commands.perform("toggle_files_sidebar")
        XCTAssertFalse(window.showsFilesSidebar)
        commands.perform("toggle_files_sidebar")
        XCTAssertTrue(window.showsFilesSidebar)

        commands.perform("switch_session")
        XCTAssertTrue(window.showsSidebar, "The session picker lives in the sidebar")
        XCTAssertTrue(window.showsSessionPicker)
        XCTAssertEqual(window.requestedSessionName, herdr.sessionName)
        window.showsSessionPicker = false

        commands.perform("refresh_files")
        XCTAssertEqual(fileResultsForgotten, 1)
        XCTAssertEqual(window.fileRefreshVersion, 1)
    }

    func testWrapLinesTurnsTheAppWideSettingOverWithOrWithoutADocument() throws {
        XCTAssertTrue(WoolooCommandItem.named("toggle_wrap_lines")?.isAvailable(commands.availability) == true)
        commands.perform("toggle_wrap_lines")
        XCTAssertEqual(lineWrappingToggles, 1)

        let suite = "ContentCommandsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(defaults.bool(forKey: EditorLineWrapping.storageKey), "off until turned on")
        EditorLineWrapping.toggle(in: defaults)
        XCTAssertTrue(defaults.bool(forKey: EditorLineWrapping.storageKey))
        EditorLineWrapping.toggle(in: defaults)
        XCTAssertFalse(defaults.bool(forKey: EditorLineWrapping.storageKey))
    }

    func testReloadConfigReloadsTheAppAndHerdr() async {
        await connect()
        commands.perform("reload_config")
        XCTAssertEqual(appConfigReloads, 1)
        await waitUntil("reloaded") { !requests("server.reload_config").isEmpty }
    }

    /// herdr-core reads no configuration: Reload Config reads wooloo's part again and asks nothing of the session, whose
    /// backend would refuse it with an error (#585).
    func testReloadConfigOnHerdrCoreReloadsOnlyTheApp() async throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", argv: ["/bin/zsh"], cols: 100, rows: 30, cwd: "/src/app")]
        let makeBackend = HerdrStore.makeCoreBackend
        defer { HerdrStore.makeCoreBackend = makeBackend }
        HerdrStore.makeCoreBackend = { session, _ in
            CoreSessionBackend(target: .local(hc: "/fake/hc", session: session), makeTransport: { _ in core.connect() })
        }
        herdr.connect(toCore: "wooloo-ui-test")
        await waitUntil("connected") { herdr.isConnected }
        XCTAssertEqual(herdr.backendKind, .core)
        var errors: [String] = []
        let watching = herdr.$actionError.sink { if let error = $0 { errors.append(error) } }
        defer { watching.cancel() }
        commands.perform("reload_config")
        XCTAssertEqual(appConfigReloads, 1)
        // A refusal comes from a thread of its own.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(errors, [])
        XCTAssertNil(herdr.actionError)
    }

    func testCheckForUpdatesFollowsTheUpdaterWithoutHerdr() {
        let item = WoolooCommandItem.named("check_for_updates")!
        XCTAssertTrue(item.isAvailable(commands.availability), "No Herdr connection is needed")
        commands.perform("check_for_updates")
        XCTAssertEqual(updateChecks, 1)

        // Debug builds, tests, and a check under way: the menu item is disabled, so the palette is too.
        canCheckForUpdates = false
        XCTAssertFalse(item.isAvailable(commands.availability))
        commands.perform("check_for_updates")
        XCTAssertEqual(updateChecks, 1)
    }

    func testSetUpLocalHerdrReopensSetupWithoutAConnection() throws {
        let item = try XCTUnwrap(WoolooCommandItem.named("setup_herdr"))
        XCTAssertEqual(item.title, "Set Up Local Herdr…")
        XCTAssertTrue(item.isAvailable(commands.availability), "No Herdr connection is needed")
        commands.perform("setup_herdr")
        XCTAssertEqual(setupReopens, 1)
    }

    func testPaneCommandsGoToTheSelectedPane() async {
        await connect()
        commands.perform("focus_pane_right")
        commands.perform("split_horizontal")
        commands.perform("zoom")
        await waitUntil("sent") {
            !requests("pane.focus_direction").isEmpty && !requests("pane.split").isEmpty && !requests("pane.zoom").isEmpty
        }
        XCTAssertEqual(requests("pane.focus_direction").first?.params["direction"] as? String, "right")
        XCTAssertEqual(requests("pane.split").first?.params["direction"] as? String, "down")
        XCTAssertEqual(requests("pane.zoom").first?.params["pane_id"] as? String, "w1:p1")
    }

    func testPaneDirectoryIsCopiedOrRevealedWhenKnown() async {
        await connect()
        commands.perform("copy_pane_cwd")
        commands.perform("reveal_pane_cwd")
        XCTAssertEqual(copied, ["/tmp/project"])
        XCTAssertEqual(revealed, ["/tmp/project"])
        commands.perform("switch_tab_2")
        commands.perform("copy_pane_cwd")
        XCTAssertEqual(copied, ["/tmp/project"], "A pane without a directory copies nothing")
    }

    // MARK: Review

    /// Open Review Changes and Review Worktree… open a review with no review view shown to take them: the
    /// view that would register for the other commands does not exist yet.
    func testTheOpeningReviewCommandsWorkWithNoReviewViewShown() async throws {
        await connect()
        XCTAssertTrue(commands.availability.canOpenReview)
        XCTAssertFalse(window.review.isAvailable(.openReviewChanges), "No view is registered")
        commands.perform(ReviewCommand.openReviewChanges.rawValue)
        await waitUntil("the review opens") { documents.documents.contains { $0.kind == .review } }
        let review = try XCTUnwrap(documents.documents.first { $0.kind == .review })
        XCTAssertEqual(review.location.root, ReviewWorktrees.normalized(repo.root))
        XCTAssertEqual(review.path, ".")
        XCTAssertFalse(review.isLoading)

        _ = documents.close(review.id, force: true)
        XCTAssertTrue(documents.documents.filter { $0.kind == .review }.isEmpty)
        commands.perform(ReviewCommand.reviewWorktree.rawValue)
        await waitUntil("the only worktree opens at once") { documents.documents.contains { $0.kind == .review } }
        XCTAssertNil(window.reviewChoices)
    }

    /// A second Open Review Changes shows the tab that is open.
    func testOpeningTheSameReviewTwiceKeepsOneTab() async throws {
        await connect()
        commands.perform(ReviewCommand.openReviewChanges.rawValue)
        commands.perform(ReviewCommand.openReviewChanges.rawValue)
        await waitUntil("the review opens") { documents.documents.contains { $0.kind == .review } }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(documents.documents.filter { $0.kind == .review }.count, 1)
    }

    // MARK: Review entry points (#415)

    /// A double click or Open on a file of Changes opens the review of its worktree and reveals that file, and opens no
    /// diff tab of its own.
    func testOpeningAFileFromChangesOpensTheReviewAtThatFile() async throws {
        await connect()
        try sandbox.write(["a.txt": "uno\n", "z.txt": "new\n"], in: "repo")
        commands.openReview(root: repo.root, entering: ReviewEntry.Target(path: "z.txt", stagedOnly: false))
        await waitUntil("the review opens") { documents.documents.contains { $0.kind == .review } }
        let review = try XCTUnwrap(documents.documents.first { $0.kind == .review })
        let session = window.reviews.session(for: review.location, spaceRoot: nil)
        session.open()
        await waitUntil("the listing") { !session.isLoading && session.state.files.count == 2 }
        await waitUntil("the file is revealed") { session.selectedPath == "z.txt" }
        XCTAssertEqual(session.scope, .unstaged)
        XCTAssertNil(session.actionMessage)
        XCTAssertTrue(documents.documents.filter { $0.kind == .change }.isEmpty, "no diff tab")
        session.close()
    }

    /// A file whose changes are all staged is not in the review's default scope: the review opens on Staged, with one
    /// listing of it, and reveals the file.
    func testAStagedOnlyFileOpensTheReviewInStagedAndRevealsIt() async throws {
        await connect()
        try sandbox.write(["a.txt": "uno\n"], in: "repo")
        _ = try sandbox.sh("git add a.txt", in: "repo")
        commands.openReview(root: repo.root, entering: ReviewEntry.Target(path: "a.txt", stagedOnly: true))
        await waitUntil("the review opens") { documents.documents.contains { $0.kind == .review } }
        let review = try XCTUnwrap(documents.documents.first { $0.kind == .review })
        let session = window.reviews.session(for: review.location, spaceRoot: nil)
        XCTAssertEqual(session.scope, .staged, "set before the first read, so that read is the one in Staged")
        session.open()
        await waitUntil("the listing") { !session.isLoading && session.state.files.count == 1 }
        await waitUntil("the file is revealed") { session.selectedPath == "a.txt" }
        XCTAssertEqual(session.scope, .staged)
        XCTAssertNil(session.actionMessage)
        session.close()
    }

    /// Opening with no target is Open Review Changes of that worktree.
    func testOpeningTheReviewFromTheButtonNeedsNoFile() async throws {
        await connect()
        commands.openReview(root: repo.root, entering: nil)
        await waitUntil("the review opens") { documents.documents.contains { $0.kind == .review } }
        XCTAssertEqual(documents.documents.first { $0.kind == .review }?.location.root, ReviewWorktrees.normalized(repo.root))
    }

    // MARK: Review from the editor (#452)

    /// The editor opens the worktree's one review tab, the one the Changes tab opens, at the helper's path, and a change
    /// that is only staged enters Staged; none of them opens a second tab.
    func testReviewFromTheEditorReusesTheWorktreesTab() async throws {
        await connect()
        try sandbox.write(["a.txt": "uno\n"], in: "repo")
        commands.openReview(root: repo.root, entering: nil)
        await waitUntil("the review opens") { documents.documents.contains { $0.kind == .review } }
        commands.openReview(from: EditorWorktree.Resolved(root: repo.root, path: "a.txt"), line: 1, scope: .unstaged)
        XCTAssertEqual(documents.documents.filter { $0.kind == .review }.count, 1, "the Changes tab's review is shown")
        let review = try XCTUnwrap(documents.documents.first { $0.kind == .review })
        let session = window.reviews.session(for: review.location, spaceRoot: nil)
        session.open()
        await waitUntil("the listing") { !session.isLoading && session.state.files.count == 1 }
        await waitUntil("the file is revealed") { session.selectedPath == "a.txt" }
        _ = try sandbox.sh("git add a.txt", in: "repo")
        commands.openReview(from: EditorWorktree.Resolved(root: repo.root, path: "a.txt"), line: 1, scope: .staged)
        XCTAssertEqual(documents.documents.filter { $0.kind == .review }.count, 1, "a staged change opens no second tab")
        await waitUntil("the staged scope") { session.scope == .staged }
        session.close()
    }

    // MARK: The notes popover's review session (#481 N12)

    /// A worktree the Space lists has one session: the review tab's, and the popover sends through it with the send context
    /// of that worktree's location, not the Space's.
    func testTheNoteSessionOfAListedWorktreeIsTheTabsAndHasItsOwnContext() async throws {
        await connect()
        _ = try sandbox.sh("git worktree add -q --detach ../linked", in: "repo")
        let linked = URL(fileURLWithPath: repo.root).deletingLastPathComponent().appendingPathComponent("linked").path
        let space = try XCTUnwrap(commands.explorerLocation)
        let location = WorkspaceFileLocation(machine: space.machine, session: space.session, workspaceID: space.workspaceID,
                                             workspaceLabel: space.workspaceLabel, root: ReviewWorktrees.normalized(linked),
                                             backend: space.backend)

        let session = try XCTUnwrap(commands.reviewNoteSession(root: linked))
        XCTAssertTrue(session === commands.reviewSession(for: location, in: space), "the tab's session, not a second one")
        XCTAssertEqual(session.location.root, ReviewWorktrees.normalized(linked), "the listed worktree, not the Space's root")
        XCTAssertNotEqual(session.location.root, ReviewWorktrees.normalized(repo.root))
        XCTAssertEqual(session.noteContext?.identity, commands.reviewNoteContext(for: location).identity)
        session.close()
    }

    /// Asking again with the context already set leaves it as it is, so what a review tab on screen set is not replaced.
    func testTheNoteSessionKeepsAContextThatIsAlreadySet() async throws {
        await connect()
        let session = try XCTUnwrap(commands.reviewNoteSession(root: repo.root))
        let identity = try XCTUnwrap(session.noteContext?.identity)
        var copied: [String] = []
        session.noteContext = ReviewNoteSendContext(identity: identity, read: { .init(label: "") },
                                                    deliver: { _, _ in .clipboard(.noTarget) }, copy: { copied.append($0) })
        _ = commands.reviewNoteSession(root: repo.root)
        session.noteContext?.copy("kept")
        XCTAssertEqual(copied, ["kept"])
        session.close()
    }

    // MARK: Mark Viewed and Go to Next File (#481 N11)

    /// ⌥⌘V's next file opens in an editor tab, focused, with the deadline of its first change; a plain open has none.
    func testTheNextFileOpensWithTheDeadlineOfItsFirstChange() async throws {
        await connect()
        commands.openNextReviewFile("a.txt", root: repo.root)
        let opened = try XCTUnwrap(documents.documents.first { $0.path == "a.txt" })
        XCTAssertEqual(documents.activeID, opened.id)
        let deadline = try XCTUnwrap(opened.revealsFirstChangeUntil)
        XCTAssertGreaterThan(deadline, Date())
        XCTAssertLessThanOrEqual(deadline.timeIntervalSinceNow, EditorFirstChange.window)

        commands.openReviewFile("b.txt", in: try XCTUnwrap(commands.explorerLocation))
        let plain = try XCTUnwrap(documents.documents.first { $0.path == "b.txt" })
        XCTAssertNil(plain.revealsFirstChangeUntil, "Review's own open does not wait for a first change")
    }

    // MARK: A file outside a Space's folder (#489)

    /// A Space at `<repo>/app` and a file of the repository outside it, opened from the Space's Review: the tab is at the top level
    /// and keeps the Review's root, the editor's worktree for it is the Review's, and Open in Review shows the Review's one tab.
    /// A file inside the folder is the Space's own tab with no root, and the same file from a Review of the top level is another tab.
    func testAFileOutsideTheSpacesFolderOpenedFromItsReviewKeepsThatReview() async throws {
        await connect()
        _ = try sandbox.repository("mono", files: ["app/x.swift": "one\n", "lib/y.swift": "one\n"])
        try sandbox.write(["lib/y.swift": "one\ntwo\n"], in: "mono")
        repo = sandbox.location("mono/app")
        let space = try XCTUnwrap(commands.explorerLocation)
        let spaceReview = commands.reviewLocation(root: space.root, in: space)
        commands.openReview(root: space.root)
        let session = commands.reviewSession(for: spaceReview, in: space)
        let found = await session.repositoryPaths()
        XCTAssertEqual(found?.prefix, "app/")

        commands.openReviewFile("lib/y.swift", in: spaceReview)
        let outside = try XCTUnwrap(documents.documents.first { $0.kind == .file && $0.path == "lib/y.swift" })
        XCTAssertEqual(outside.location.root, sandbox.path("mono"), "opened at the repository's top level")
        XCTAssertEqual(outside.reviewRoot, ReviewWorktrees.normalized(space.root), "and it keeps the Review it came from")
        XCTAssertEqual(documents.activeID, outside.id)

        // The closure `ContentView` gives the editor for that tab.
        let worktreeOfFile = EditorWorktree.worktreeOfFile(location: outside.location, reviewRoot: outside.reviewRoot)
        let resolved = await worktreeOfFile(outside.path)
        XCTAssertEqual(resolved, EditorWorktree.Resolved(root: ReviewWorktrees.normalized(space.root), path: "lib/y.swift"))

        // Open in Review from that tab: the Review tab that is open, not a second one.
        let reviewTabs = documents.documents.filter { $0.kind == .review }
        XCTAssertEqual(reviewTabs.count, 1)
        commands.openReview(from: try XCTUnwrap(resolved), line: 2, scope: .unstaged)
        XCTAssertEqual(documents.documents.filter { $0.kind == .review }.map(\.id), reviewTabs.map(\.id))

        // ⌥⌘V's next file is the same open: the tab with the root, and the deadline of its first change.
        commands.openNextReviewFile("lib/y.swift", root: space.root)
        let next = documents.documents.filter { $0.kind == .file && $0.path == "lib/y.swift" }
        XCTAssertEqual(next.map(\.id), [outside.id], "the same tab, not another")
        XCTAssertEqual(next.first?.reviewRoot, ReviewWorktrees.normalized(space.root))
        XCTAssertNotNil(next.first?.revealsFirstChangeUntil)

        commands.openReviewFile("app/x.swift", in: spaceReview)
        let inside = try XCTUnwrap(documents.documents.first { $0.kind == .file && $0.path == "x.swift" })
        XCTAssertEqual(inside.location, space, "the tab the explorer opens")
        XCTAssertNil(inside.reviewRoot)

        let topReview = commands.reviewLocation(root: sandbox.path("mono"), in: space)
        let topSession = commands.reviewSession(for: topReview, in: space)
        _ = await topSession.repositoryPaths()
        commands.openReviewFile("lib/y.swift", in: topReview)
        let twins = documents.documents.filter { $0.kind == .file && $0.path == "lib/y.swift" }
        XCTAssertEqual(twins.count, 2, "from a Review of the top level it is that Review's tab")
        XCTAssertEqual(Set(twins.map(\.reviewRoot)), [ReviewWorktrees.normalized(space.root), nil])
        session.close()
        topSession.close()
    }

    // MARK: Save and Add Note (#481 N13)

    /// A tab before the saved one closes while the save is under way (a slow SSH save): the completion still gets the document
    /// that was saved, found by its id, not whatever is now at its old index.
    func testSaveThenGivesTheSavedDocumentEvenWhenAnEarlierTabClosesMeanwhile() async throws {
        await connect()
        try sandbox.write(["b.txt": "bee\n"], in: "repo")
        documents.open(.file, path: "a.txt", at: repo)
        documents.open(.file, path: "b.txt", at: repo)
        await waitUntil("loaded") { documents.documents.count == 2 && documents.documents.allSatisfy { !$0.isLoading } }
        let first = try XCTUnwrap(documents.documents.first { $0.path == "a.txt" })
        let second = try XCTUnwrap(documents.documents.first { $0.path == "b.txt" })
        let index = try XCTUnwrap(documents.documents.firstIndex { $0.id == second.id })
        documents.documents[index].text = "edited bee\n"

        var received: [WorkspaceDocument] = []
        XCTAssertTrue(commands.saveDocument(second.id) { received.append($0) })
        XCTAssertTrue(documents.close(first.id, force: true), "the tab before it goes while the save is under way")
        await waitUntil("the save ends") { !received.isEmpty }

        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received.first?.id, second.id)
        XCTAssertEqual(received.first?.path, "b.txt")
        XCTAssertEqual(received.first?.savedText, "edited bee\n")
        XCTAssertEqual(received.first?.isDirty, false)
    }

    /// A save that does not start says so, and runs nothing.
    func testSaveThenReportsAnUntitledDocumentAsNotStarted() async throws {
        await connect()
        var ran = false
        XCTAssertFalse(commands.saveDocument("no-such-tab") { _ in ran = true })
        XCTAssertFalse(ran)
    }

    // MARK: Review keyboard (#394)

    /// A keyed review command is offered only while the diff table has the keyboard, and the window builds its
    /// commands again when that changes.
    func testAKeyedReviewCommandAppliesOnlyWhileTheTableHasTheKeyboard() async throws {
        await connect()
        var hasKeyboard = false
        let token = UUID()
        window.review.register(token, available: { $0 == .stageAndNext && hasKeyboard }) { _ in }
        defer { window.review.unregister(token) }
        let before = window.reviewRevision
        XCTAssertFalse(commands.availability.reviewActions.contains(ReviewCommand.stageAndNext.rawValue))
        hasKeyboard = true
        window.review.invalidate()
        XCTAssertGreaterThan(window.reviewRevision, before, "the window is told, so it builds its menu again")
        XCTAssertTrue(commands.availability.reviewActions.contains(ReviewCommand.stageAndNext.rawValue))
        let item = try XCTUnwrap(WoolooCommandItem.named(ReviewCommand.stageAndNext.rawValue))
        XCTAssertTrue(item.isAvailable(commands.availability))
        hasKeyboard = false
        XCTAssertFalse(item.isAvailable(commands.availability), "a terminal, an editor or a text field has the key")
    }

    /// Opening the palette moves the keyboard to its field, but the commands it lists and runs are judged by what
    /// applied when it opened; opened from a terminal, the keyed ones are neither listed nor run.
    func testThePaletteRunsAKeyedCommandAgainstWhatAppliedWhenItOpened() async throws {
        await connect()
        var hasKeyboard = true
        var performed: [ReviewCommand] = []
        var restored = 0
        let token = UUID()
        window.review.restoreFocus = { restored += 1 }
        window.review.register(token, available: { _ in hasKeyboard }) { performed.append($0) }
        defer { window.review.unregister(token) }

        var opened = commands.availability
        window.commandPalette.present(WoolooCommandItem.all.filter { $0.isAvailable(opened) }, bindings: [:], availability: opened)
        hasKeyboard = false
        window.commandPalette.query = "Stage and Go to Next"
        XCTAssertEqual(window.commandPalette.selectedMatch?.item.action, ReviewCommand.stageAndNext.rawValue)
        commands.runCommandPaletteSelection()
        XCTAssertEqual(performed, [.stageAndNext])
        XCTAssertEqual(restored, 1, "the table has the keyboard again")

        // Opened from somewhere else: the review's keyboard commands are not offered.
        opened = commands.availability
        window.commandPalette.present(WoolooCommandItem.all.filter { $0.isAvailable(opened) }, bindings: [:], availability: opened)
        window.commandPalette.query = "Stage and Go to Next"
        XCTAssertNotEqual(window.commandPalette.selectedMatch?.item.action, ReviewCommand.stageAndNext.rawValue)
        window.commandPalette.dismiss()
    }

    /// With a sheet over the window no command reaches what is behind it, whichever view had the keyboard and whichever view
    /// presents the sheet (#585): not from the menu or the palette, and not by a key the menu still shows as enabled.
    func testNoCommandReachesTheContentBehindASheet() async throws {
        let id = try await openDocument()
        let index = try XCTUnwrap(documents.documents.firstIndex { $0.id == id })
        documents.documents[index].text += "edited\n"
        var performed: [String] = []
        let (editor, review) = (UUID(), UUID())
        window.editor.register(editor) { performed.append($0.rawValue) }
        window.review.register(review) { performed.append($0.rawValue) }
        defer { window.editor.unregister(editor); window.review.unregister(review) }
        func available() -> Set<String> {
            let availability = commands.availability
            return Set(WoolooCommandItem.all.filter { $0.isAvailable(availability) }.map(\.action))
        }
        let behind: Set<String> = ["editor_find", "editor_save", "close_current_tab", "command_palette",
                                   ReviewCommand.stageAndNext.rawValue, "settings", "refresh_files"]
        XCTAssertTrue(available().isSuperset(of: behind))

        let nativeWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless,
                                    backing: .buffered, defer: false)
        nativeWindow.isReleasedWhenClosed = false
        defer { nativeWindow.close() }
        let began = Notification(name: NSWindow.willBeginSheetNotification, object: nativeWindow)
        window.sheetChanged(began, in: nil)
        window.sheetChanged(Notification(name: NSWindow.willBeginSheetNotification, object: NSWindow()), in: nativeWindow)
        XCTAssertFalse(window.hasSheet, "another window's sheet")
        window.sheetChanged(began, in: nativeWindow)
        XCTAssertTrue(window.hasSheet)

        XCTAssertTrue(available().isSubset(of: WoolooCommandItem.worksOverSheet), "\(available())")
        XCTAssertTrue(available().contains("toggle_wrap_lines"))
        for action in behind { commands.perform(action) }
        XCTAssertEqual(performed, [])
        XCTAssertEqual(documents.activeID, id)
        XCTAssertFalse(window.commandPalette.isPresented)
        XCTAssertFalse(window.showsSettings)
        XCTAssertEqual(window.fileRefreshVersion, 0)

        window.sheetChanged(Notification(name: NSWindow.didEndSheetNotification, object: nativeWindow), in: nativeWindow)
        XCTAssertTrue(available().isSuperset(of: behind))
        commands.perform("editor_find")
        XCTAssertEqual(performed, ["editor_find"])
    }

    /// ⌘F belongs to exactly one of the editor, a terminal and the review, whichever has the keyboard.
    func testFindIsAvailableForExactlyOneOfTheEditorTheTerminalAndTheReview() {
        func finds(_ availability: WoolooCommandAvailability) -> [String] {
            ["editor_find", "find_in_terminal", ReviewCommand.find.rawValue].filter {
                WoolooCommandItem.named($0)?.isAvailable(availability) == true
            }
        }
        var base = WoolooCommandAvailability()
        base.isConnected = true
        base.hasSpace = true
        base.hasPane = true
        base.hasFiles = true

        var editor = base
        editor.hasFileDocument = true
        editor.showsSource = true
        editor.hasFocusedDocument = true
        XCTAssertEqual(finds(editor), ["editor_find"])

        var terminal = base
        terminal.findsInTerminal = true
        XCTAssertEqual(finds(terminal), ["find_in_terminal"])

        var review = base
        review.hasFocusedDocument = true
        review.reviewActions = [ReviewCommand.find.rawValue]
        XCTAssertEqual(finds(review), [ReviewCommand.find.rawValue])

        XCTAssertEqual(finds(base), [], "nothing has the keyboard")
    }
}

/// SwiftUI's sheets, alerts and confirmations are sheets of the window for AppKit, which is how the window knows it is
/// covered whichever view presents them (#585).
@MainActor
final class WindowSheetTests: XCTestCase {
    private final class Shown: ObservableObject {
        @Published var sheet = false
        @Published var alert = false
        @Published var confirmation = false
        var saves = 0
        var sheetSaves = 0
    }

    private struct Fixture: View {
        @ObservedObject var shown: Shown
        var body: some View {
            Button("Save") { shown.saves += 1 }
                .keyboardShortcut("s", modifiers: .command)
                .frame(width: 400, height: 300)
                .background {
                    SwiftUI.Color.clear.sheet(isPresented: $shown.sheet) {
                        Button("Save") { shown.sheetSaves += 1 }
                            .keyboardShortcut("s", modifiers: .command)
                            .frame(width: 200, height: 100)
                    }
                }
                .background { SwiftUI.Color.clear.alert("Alert", isPresented: $shown.alert) { Button("OK") {} } }
                .background { SwiftUI.Color.clear.confirmationDialog("Sure?", isPresented: $shown.confirmation) { Button("Yes") {} } }
        }
    }

    /// The window's content, which follows its sheets as `ContentView` does and is drawn from what they change.
    private struct Followed: View {
        let shown: Shown
        @ObservedObject var model: ContentWindowModel
        let window: () -> NSWindow?
        var body: some View {
            Fixture(shown: shown)
                .opacity(model.hasSheet ? 0.9 : 1)
                .onReceive(ContentWindowModel.sheetChanges) { model.sheetChanged($0, in: window()) }
        }
    }

    /// The alert and the confirmation close with a button, as a person closes them. Closed by their state instead, SwiftUI
    /// writes it again while it updates the view and logs “Publishing changes from within view updates”, which is about that
    /// state and not about following the sheet.
    func testEveryKindOfSwiftUISheetCoversTheWindow() async throws {
        let shown = Shown()
        let model = ContentWindowModel(defaults: try XCTUnwrap(UserDefaults(suiteName: "WindowSheetTests")))
        let nativeWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .titled,
                                    backing: .buffered, defer: false)
        nativeWindow.isReleasedWhenClosed = false
        nativeWindow.contentView = NSHostingView(rootView: Followed(shown: shown, model: model, window: { [weak nativeWindow] in nativeWindow }))
        nativeWindow.orderFront(nil)
        defer { nativeWindow.close() }
        func button(_ title: String, in view: NSView?) -> NSButton? {
            guard let view else { return nil }
            if let found = view as? NSButton, found.title == title { return found }
            return view.subviews.lazy.compactMap { button(title, in: $0) }.first
        }

        for (name, path, closing) in [("sheet", \Shown.sheet, nil), ("alert", \Shown.alert, "OK"),
                                      ("confirmation", \Shown.confirmation, "Yes")] {
            XCTAssertFalse(model.hasSheet, name)
            shown[keyPath: path] = true
            await waitUntil("\(name) shown") { model.hasSheet && nativeWindow.attachedSheet != nil }
            if let closing {
                try XCTUnwrap(button(closing, in: nativeWindow.attachedSheet?.contentView), name).performClick(nil)
            } else {
                shown[keyPath: path] = false
            }
            await waitUntil("\(name) gone") { !model.hasSheet && nativeWindow.attachedSheet == nil }
            XCTAssertFalse(shown[keyPath: path], name)
        }
    }

    /// ⌘S reaches one Save (#585): the menu's or the document's button, which save the same file, and the button when the menu's
    /// is off. With a sheet up it is the sheet's own, never the file's behind it. Which of the two comes first depends on
    /// whether the window has the keyboard, which a test can't choose: in CI it sometimes does.
    func testCommandSReachesOneSave() async throws {
        let shown = Shown()
        let nativeWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .titled,
                                    backing: .buffered, defer: false)
        nativeWindow.isReleasedWhenClosed = false
        nativeWindow.contentView = NSHostingView(rootView: Fixture(shown: shown))
        nativeWindow.makeKeyAndOrderFront(nil)
        defer {
            TestHostCommands.shared.context = nil
            nativeWindow.close()
        }
        // SwiftUI brings a menu up to date when AppKit asks its delegate, as opening it does.
        func menuOffersSave() -> Bool? {
            guard let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu else { return nil }
            file.delegate?.menuNeedsUpdate?(file)
            file.update()
            return file.items.first { $0.keyEquivalent == "s" && $0.keyEquivalentModifierMask == .command }?.isEnabled
        }
        var menuSaves = 0
        func press(in window: NSWindow, savable: Bool, sheet: Bool = false) async throws -> [Int] {
            var availability = WoolooCommandAvailability(isConnected: true)
            availability.hasFileDocument = true
            availability.canSaveDocument = savable
            availability.hasSheet = sheet
            TestHostCommands.shared.context = WoolooCommandContext(availability: availability, showsSidebar: true, showsFilesSidebar: true,
                                                                   perform: { if $0 == "editor_save" { menuSaves += 1 } })
            // On a busy machine SwiftUI takes longer to tell the menu than any fixed time (#585).
            await waitUntil("Save \(savable && !sheet ? "enabled" : "disabled") in the menu") { menuOffersSave() == (savable && !sheet) }
            (menuSaves, shown.saves, shown.sheetSaves) = (0, 0, 0)
            let key = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 1, keyDown: true))
            key.flags = .maskCommand
            key.setIntegerValueField(try XCTUnwrap(CGEventField(rawValue: 51)), value: Int64(window.windowNumber))
            let event = try XCTUnwrap(NSEvent(cgEvent: key))
            XCTAssertTrue(event.window === window)
            NSApp.sendEvent(event)
            try await Task.sleep(nanoseconds: 100_000_000)
            return [menuSaves, shown.saves, shown.sheetSaves]
        }
        let enabled = try await press(in: nativeWindow, savable: true)
        XCTAssertTrue([[1, 0, 0], [0, 1, 0]].contains(enabled), "one of the two, and not both: \(enabled)")
        let disabled = try await press(in: nativeWindow, savable: false)
        XCTAssertEqual(disabled, [0, 1, 0], "a menu that does not know of the edit yet loses no key")

        shown.sheet = true
        await waitUntil("the sheet") { nativeWindow.attachedSheet != nil }
        let sheet = try XCTUnwrap(nativeWindow.attachedSheet)
        let covered = try await press(in: sheet, savable: true, sheet: true)
        XCTAssertEqual(covered, [0, 0, 1])
    }
}
