import XCTest
@testable import wooloo

/// Splitting the main area into the main panel, which alone shows Herdr's terminals, and panels
/// of documents and Search, and the same rules for every tab type.
@MainActor
final class ContentPanelsTests: XCTestCase {
    private let a = PanelContent.document(UUID())
    private let b = PanelContent.document(UUID())

    // MARK: Layout

    func testPlacingSplitsTheTargetOnThatSide() {
        XCTAssertEqual(PanelLayout.single.placing(a, beside: .main, edge: .right),
                       .split(.horizontal, ratio: 0.5, .panel(.main), .panel(a)))
        XCTAssertEqual(PanelLayout.single.placing(a, beside: .main, edge: .left),
                       .split(.horizontal, ratio: 0.5, .panel(a), .panel(.main)))
        XCTAssertEqual(PanelLayout.single.placing(a, beside: .main, edge: .top),
                       .split(.vertical, ratio: 0.5, .panel(a), .panel(.main)))
        let nested = PanelLayout.single.placing(a, beside: .main, edge: .right).placing(b, beside: a, edge: .bottom)
        XCTAssertEqual(nested, .split(.horizontal, ratio: 0.5, .panel(.main),
                                      .split(.vertical, ratio: 0.5, .panel(a), .panel(b))))
    }

    func testATabShowsInOnePanelOnly() {
        let layout = PanelLayout.single.placing(a, beside: .main, edge: .right).placing(b, beside: a, edge: .bottom)
        let moved = layout.placing(a, beside: .main, edge: .left)
        XCTAssertEqual(moved.contents, [a, .main, b], "Moving a panel closes its old place")
        XCTAssertEqual(layout.replacing(b, with: a).contents, [.main, a], "Replacing with a shown tab moves it")
        XCTAssertEqual(layout.placing(a, beside: a, edge: .left), layout, "A panel never splits beside itself")
        XCTAssertEqual(layout.placing(.main, beside: a, edge: .left), layout, "The main panel never moves")
    }

    func testTheMainPanelIsNeverRemoved() {
        let layout = PanelLayout.single.placing(a, beside: .main, edge: .right)
        XCTAssertEqual(layout.removing(.main), layout)
        XCTAssertEqual(layout.removing(a), .single)
        XCTAssertEqual(layout.keeping { _ in false }, .single)
        XCTAssertEqual(layout.replacing(.main, with: b), layout, "The main panel's content is the tab bar's")
    }

    func testRemovingAPanelGivesItsPlaceToTheOtherHalf() {
        let layout = PanelLayout.single.placing(a, beside: .main, edge: .right).placing(b, beside: a, edge: .bottom)
            .settingRatio(0.3, at: [])
        XCTAssertEqual(layout.removing(a), .split(.horizontal, ratio: 0.3, .panel(.main), .panel(b)))
    }

    func testPanelsAndDividersAreArrangedInWholePoints() {
        let layout = PanelLayout.single.placing(a, beside: .main, edge: .right).placing(b, beside: a, edge: .bottom)
            .settingRatio(0.25, at: [])
        let arranged = layout.arranged(in: CGRect(x: 0, y: 0, width: 401, height: 201))
        XCTAssertEqual(arranged.panels.map(\.content), [.main, a, b])
        XCTAssertEqual(arranged.panels.map(\.frame), [CGRect(x: 0, y: 0, width: 100, height: 201),
                                                      CGRect(x: 101, y: 0, width: 300, height: 100),
                                                      CGRect(x: 101, y: 101, width: 300, height: 100)])
        XCTAssertEqual(arranged.dividers.map(\.path), [[], [true]])
        XCTAssertEqual(arranged.dividers.map(\.frame), [CGRect(x: 100, y: 0, width: 1, height: 201),
                                                        CGRect(x: 101, y: 100, width: 300, height: 1)])
    }

    func testDraggingADividerKeepsBothHalvesUsable() {
        XCTAssertEqual(PanelDrop.ratio(0.5, dragged: 100, in: 1001), 0.6, accuracy: 0.0001)
        XCTAssertEqual(PanelDrop.ratio(0.5, dragged: -1000, in: 1001), 0.16, accuracy: 0.0001)
        XCTAssertEqual(PanelDrop.ratio(0.5, dragged: 1000, in: 1001), 0.84, accuracy: 0.0001)
        XCTAssertEqual(PanelDrop.ratio(0.5, dragged: -1000, in: 401), 0.25, accuracy: 0.0001)
    }

    // MARK: Dropping

    func testTheMiddleReplacesAndTheSidesSplit() {
        let panel = CGRect(x: 0, y: 0, width: 400, height: 200)
        XCTAssertEqual(PanelDrop.zone(in: panel, at: CGPoint(x: 200, y: 100)), .center)
        XCTAssertEqual(PanelDrop.zone(in: panel, at: CGPoint(x: 390, y: 100)), .edge(.right))
        XCTAssertEqual(PanelDrop.zone(in: panel, at: CGPoint(x: 200, y: 10)), .edge(.top))
        XCTAssertEqual(PanelDrop.highlight(of: panel, zone: .center), panel)
        XCTAssertEqual(PanelDrop.highlight(of: panel, zone: .edge(.right)), CGRect(x: 200, y: 0, width: 200, height: 200))
    }

    func testOnlyDropsThatChangeSomethingAreAccepted() {
        XCTAssertTrue(PanelDrop.accepts(a, on: .main, zone: .edge(.right), mainShows: a),
                      "The main panel's document can leave it for a panel beside it")
        XCTAssertFalse(PanelDrop.accepts(a, on: .main, zone: .center, mainShows: a))
        XCTAssertTrue(PanelDrop.accepts(a, on: .main, zone: .center, mainShows: nil))
        XCTAssertFalse(PanelDrop.accepts(a, on: a, zone: .edge(.left), mainShows: nil))
        XCTAssertFalse(PanelDrop.accepts(a, on: a, zone: .center, mainShows: nil))
        XCTAssertTrue(PanelDrop.accepts(.search, on: a, zone: .center, mainShows: nil))
        XCTAssertFalse(PanelDrop.accepts(.main, on: a, zone: .edge(.left), mainShows: nil))
    }

    func testOnlyDocumentAndSearchDragsReachThePanels() {
        let drag = TabDragModel()
        _ = drag.begin(.terminal, id: "w1:t2")
        XCTAssertNil(drag.draggedPanelTab, "Terminal tabs split inside Herdr instead")
        XCTAssertEqual(drag.draggedTerminalTab, "w1:t2")
        _ = drag.begin(.search, id: WorkspaceSearchModel.tabID)
        XCTAssertEqual(drag.dropPanelTab(), WorkspaceSearchModel.tabID)
        XCTAssertNil(drag.draggedPanelTab, "Dropping ends the drag")
        XCTAssertEqual(TabDragModel.type(of: .terminal), TabDragModel.type)
        XCTAssertEqual(TabDragModel.type(of: .document), TabDragModel.panelType)
        XCTAssertEqual(TabDragModel.type(of: .search), TabDragModel.panelType)
    }

    // MARK: Commands

    private let location = WorkspaceFileLocation(machine: nil, session: "test", workspaceID: "w1",
                                                 workspaceLabel: "w1", root: "/tmp/wooloo-panels")

    private func makeCommands() -> (ContentCommands, WorkspaceDocumentStore, ContentWindowModel) {
        let window = ContentWindowModel(defaults: UserDefaults(suiteName: "ContentPanelsTests-\(UUID())")!)
        let documents = WorkspaceDocumentStore(persistence: nil)
        documents.showSpace("test|w1")
        let commands = ContentCommands(window: window, herdr: HerdrStore(), documents: documents,
                                       search: WorkspaceSearchModel(), explorerLocation: location)
        return (commands, documents, window)
    }

    func testDraggingTheMainDocumentBesideItLeavesTheTerminalsInTheMainPanel() throws {
        let (commands, documents, window) = makeCommands()
        let id = documents.newUntitled(at: location)
        let document = try XCTUnwrap(documents.document(id))
        XCTAssertEqual(documents.activeID, id)

        XCTAssertTrue(commands.dropTab(id, on: .main, zone: .edge(.right)))
        XCTAssertEqual(commands.panelLayout.contents, [.main, .document(document.backupID)])
        XCTAssertNil(documents.activeID, "The main panel shows the terminals again")
        XCTAssertEqual(window.focusedPanel, .document(document.backupID))
        XCTAssertEqual(commands.focusedDocumentID, id, "Editor commands and ⌘W follow the focused panel")

        XCTAssertFalse(commands.dropTab(id, on: .document(document.backupID), zone: .edge(.left)))
        XCTAssertTrue(commands.dropTab(id, on: .main, zone: .center))
        XCTAssertEqual(commands.panelLayout, .single)
        XCTAssertEqual(documents.activeID, id)
        XCTAssertEqual(window.focusedPanel, .main)
    }

    func testSelectingATabWithAPanelFocusesThatPanel() throws {
        let (commands, documents, window) = makeCommands()
        let first = documents.newUntitled(at: location)
        let second = documents.newUntitled(at: location)
        let firstContent = try XCTUnwrap(commands.panelContent(forTab: first))
        commands.dropTab(first, on: .main, zone: .edge(.bottom))
        commands.selectTab(second)
        XCTAssertEqual(documents.activeID, second)
        XCTAssertEqual(window.focusedPanel, .main)

        commands.selectTab(first)
        XCTAssertEqual(documents.activeID, second, "The main panel keeps its document")
        XCTAssertEqual(window.focusedPanel, firstContent)
        XCTAssertEqual(commands.focusedTabID, first, "The titlebar follows the focused split, not the main selection")
        commands.focusPanel(.main)
        XCTAssertEqual(commands.focusedTabID, second)
        commands.focusPanel(firstContent)

        // Opening it some other way, as from the explorer, does the same.
        commands.focusPanel(.main)
        documents.activeID = first
        commands.activeDocumentChanged(from: second, to: first)
        XCTAssertEqual(documents.activeID, second)
        XCTAssertEqual(window.focusedPanel, firstContent)
    }

    func testClosingATabClosesItsPanel() throws {
        let (commands, documents, window) = makeCommands()
        let id = documents.newUntitled(at: location)
        commands.splitTab(id, edge: .right)
        XCTAssertTrue(commands.panelLayout.isSplit)
        documents.close(id, force: true)
        commands.prunePanels()
        XCTAssertEqual(commands.panelLayout, .single)
        XCTAssertEqual(window.focusedPanel, .main)
        XCTAssertTrue(window.panelLayouts.isEmpty)
    }

    func testSelectingSearchInASplitRequestsFocusWithoutReplacingTheMainEditor() {
        let (commands, documents, window) = makeCommands()
        commands.openSearch(replace: true)
        commands.splitTab(WorkspaceSearchModel.tabID, edge: .right)
        let document = documents.newUntitled(at: location)
        commands.selectTab(document)
        let previousFocusRequest = commands.search.focusRequest

        // The all-tabs menu selects an existing Search view without making it reappear.
        commands.selectTab(WorkspaceSearchModel.tabID)

        XCTAssertEqual(documents.activeID, document, "The main editor must stay open")
        XCTAssertEqual(window.focusedPanel, .search)
        XCTAssertEqual(commands.search.focusRequest, previousFocusRequest + 1,
                       "Selecting the panel must also request keyboard focus for its search field")
        XCTAssertTrue(commands.search.showsReplace, "Selecting Search preserves its existing state")

        commands.selectTab(WorkspaceSearchModel.tabID)
        XCTAssertEqual(commands.search.focusRequest, previousFocusRequest + 2,
                       "Reselecting Search must focus its query field even if its panel is already selected")
    }

    func testSearchSplitsLikeADocument() {
        let (commands, documents, window) = makeCommands()
        commands.openSearch(replace: false)
        XCTAssertEqual(documents.activeID, WorkspaceSearchModel.tabID)
        commands.splitTab(WorkspaceSearchModel.tabID, edge: .right)
        XCTAssertEqual(commands.panelLayout.contents, [.main, .search])
        XCTAssertNil(documents.activeID)
        commands.openSearch(replace: true)
        XCTAssertNil(documents.activeID, "Opening Search again focuses its panel")
        XCTAssertEqual(window.focusedPanel, .search)
        commands.closeSearch()
        XCTAssertEqual(commands.panelLayout, .single)
    }

    func testEmptyAgentsListSaysHowToStartOnlyWhileThereAreNone() {
        let titles = [(false, false), (false, true), (true, false), (true, true)].map {
            AgentListEmptyState.title(filtersByView: $0.0, selectedSpaceOnly: $0.1)
        }
        XCTAssertEqual(titles, ["No agents", "No agents in this Space", "No agents match this view",
                                "No agents match this view in this Space"])
        func hint(view: Bool = false, agents: Bool = false, spaces: Bool = true) -> String? {
            AgentListEmptyState.hint(filtersByView: view, connectionHasAgents: agents, connectionHasSpaces: spaces)
        }
        XCTAssertEqual(hint(), "Start an agent CLI such as claude or codex in a terminal. It shows here with its state.")
        XCTAssertNil(hint(agents: true))
        XCTAssertNil(hint(view: true))
        XCTAssertNil(hint(view: true, agents: true))
        // With no Space there is no terminal: SPACES offers New Space instead.
        XCTAssertNil(hint(spaces: false))
    }

    func testSidebarMetersCollapseWhenAgentRowsWouldNotShow() {
        func collapses(_ sidebar: CGFloat, spaces: CGFloat = 100, meters: CGFloat?, other: CGFloat = 33) -> Bool {
            SidebarMeterFit.collapses(sidebar: sidebar, spaces: spaces, agentsHeader: 24, agentRows: 154,
                                      meters: meters, other: other)
        }
        // 7 + 100 of SPACES + 13 + 24 + 3 + 154 of agent rows.
        XCTAssertEqual(SidebarMeterFit.listMinimum(sidebar: 800, spaces: 100, agentsHeader: 24, agentRows: 154), 301)
        XCTAssertFalse(collapses(800, meters: 250))
        XCTAssertFalse(collapses(800, meters: 466), "Exactly the minimum still fits")
        XCTAssertTrue(collapses(800, meters: 467))
        XCTAssertTrue(collapses(800, meters: 466, other: 90), "A notice takes room too")
        // The same room is enough under a short SPACES and not under a longer one.
        XCTAssertFalse(collapses(700, spaces: 30, meters: 400))
        XCTAssertTrue(collapses(700, spaces: 100, meters: 400))
        // A long SPACES asks for no more than 0.6 of the sidebar.
        XCTAssertEqual(SidebarMeterFit.listMinimum(sidebar: 600, spaces: 900, agentsHeader: 24, agentRows: 154),
                       360, accuracy: 0.001)
        XCTAssertFalse(collapses(600, spaces: 900, meters: 206))
        XCTAssertTrue(collapses(600, spaces: 900, meters: 208))
        // A window about 480 pt tall, HOST expanded: the agents come first.
        XCTAssertTrue(collapses(446, spaces: 100, meters: 200))
        XCTAssertFalse(collapses(400, meters: nil), "Nothing is collapsed before the meters are measured")
        XCTAssertFalse(collapses(0, meters: 250))
    }

    func testAgentsScopeLineNamesWhatLimitsTheList() {
        XCTAssertNil(AgentListScope.caption(connection: nil, space: nil))
        XCTAssertEqual(AgentListScope.caption(connection: "Local · work", space: nil), "On Local · work")
        XCTAssertEqual(AgentListScope.caption(connection: nil, space: "greeter"), "In greeter")
        XCTAssertEqual(AgentListScope.caption(connection: "Local · work", space: "greeter"), "Local · work › greeter")
    }

    func testAgentsScopeIsSpokenFromItsParts() {
        XCTAssertNil(AgentListScope.spoken(connection: nil, space: nil))
        XCTAssertEqual(AgentListScope.spoken(connection: (nil, "work"), space: nil), "Showing agents on Local, work")
        XCTAssertEqual(AgentListScope.spoken(connection: ("Devbox", "agents"), space: nil),
                       "Showing agents on Devbox, agents")
        XCTAssertEqual(AgentListScope.spoken(connection: nil, space: "greeter"), "Showing agents in greeter")
        XCTAssertEqual(AgentListScope.spoken(connection: (nil, "work"), space: "greeter"),
                       "Showing agents on Local, work, in greeter")
    }

    func testFunnelTooltipsNameTheSpace() {
        XCTAssertEqual(AgentListScope.agentsFunnelHelp(spaceOnly: false, space: "greeter"), "Show Only Agents in greeter")
        XCTAssertEqual(AgentListScope.agentsFunnelHelp(spaceOnly: true, space: "greeter"), "Show Agents in All Spaces")
        XCTAssertEqual(AgentListScope.quotasFunnelHelp(spaceOnly: false, space: "greeter"),
                       "Show Only Quotas for Agents in greeter")
        XCTAssertEqual(AgentListScope.quotasFunnelHelp(spaceOnly: true, space: "greeter"), "Show All Quotas")
        XCTAssertEqual(AgentListScope.quotasFunnelHelp(spaceOnly: false, space: nil),
                       "Show Only Quotas for Agents in This Space")
    }

    func testEmptyAgentsListNamesTheSelectedSpace() {
        XCTAssertEqual(AgentListEmptyState.title(filtersByView: false, selectedSpaceOnly: true, space: "greeter"),
                       "No agents in greeter")
        XCTAssertEqual(AgentListEmptyState.title(filtersByView: true, selectedSpaceOnly: true, space: "greeter"),
                       "No agents match this view in greeter")
        XCTAssertEqual(AgentListEmptyState.title(filtersByView: false, selectedSpaceOnly: true, space: nil),
                       "No agents in this Space")
        XCTAssertEqual(AgentListEmptyState.title(filtersByView: false, selectedSpaceOnly: false, space: "greeter"),
                       "No agents")
    }

    func testTheAgentViewLabelSaysWhetherItIsFollowed() {
        XCTAssertEqual(AgentViewCopy.label(label: "Active", unavailable: false, following: true), "Active")
        XCTAssertEqual(AgentViewCopy.label(label: "Active", unavailable: false, following: false), "Active · Off")
        XCTAssertEqual(AgentViewCopy.label(label: "Active", unavailable: true, following: true), "View unavailable")
        XCTAssertEqual(AgentViewCopy.label(label: "Active", unavailable: true, following: false), "View unavailable")
        XCTAssertEqual(AgentViewCopy.spoken(label: "Active", unavailable: false, following: true), "Active")
        XCTAssertEqual(AgentViewCopy.spoken(label: "Active", unavailable: false, following: false), "Active, off")
        XCTAssertEqual(AgentViewCopy.spoken(label: "Active", unavailable: true, following: false), "View unavailable")
    }

    func testABlockedAgentMarksItsSpaceWithoutAnAlert() {
        // The larger of the two, never their sum: one waiting agent usually has one alert.
        XCTAssertEqual(SpaceAttention.marks(alerts: (0, 2), blockedAgents: 1).requests, 1)
        XCTAssertEqual(SpaceAttention.marks(alerts: (1, 2), blockedAgents: 1).requests, 1)
        XCTAssertEqual(SpaceAttention.marks(alerts: (3, 0), blockedAgents: 1).requests, 3)
        XCTAssertEqual(SpaceAttention.marks(alerts: (0, 2), blockedAgents: 0).requests, 0)
        XCTAssertEqual(SpaceAttention.marks(alerts: (0, 2), blockedAgents: 4).done, 2, "Finished work is left as it was")
        XCTAssertEqual(SpaceAttention.help(requests: 0), nil)
        XCTAssertEqual(SpaceAttention.help(requests: 1), "1 agent needs you")
        XCTAssertEqual(SpaceAttention.help(requests: 3), "3 agents need you")
    }

    func testBlockedAgentsAreCountedPerSpace() {
        func agent(_ id: String, _ space: String?, _ state: AgentState) -> WoolooAgent {
            WoolooAgent(paneID: id, spaceID: space, tabID: nil, kind: "claude", name: id, detail: nil,
                        state: state, statusLabel: "", progress: 0)
        }
        let counts = SpaceAttention.blockedAgents(in: [
            agent("a", "w1", .blocked), agent("b", "w1", .blocked), agent("c", "w1", .working),
            agent("d", "w2", .done), agent("e", "w3", .blocked), agent("f", nil, .blocked)])
        XCTAssertEqual(counts, ["w1": 2, "w3": 1])
        XCTAssertEqual(SpaceAttention.blockedAgents(in: []), [:])
    }

    /// #382: the notice names the missing folder and the one used, shortened under home.
    func testFolderFallbackNoticeNamesBothFolders() {
        XCTAssertEqual(SidebarSpaceCopy.folderFallback(missing: "/Users/me/x", used: "/Users/me", item: "Space", home: "/Users/me"),
                       "~/x no longer exists, so the new Space opened in ~.")
        XCTAssertEqual(SidebarSpaceCopy.folderFallback(missing: "/private/tmp/x", used: "/Users/me/src", item: "tab", home: "/Users/me"),
                       "/private/tmp/x no longer exists, so the new tab opened in ~/src.")
        XCTAssertEqual(SidebarSpaceCopy.folderFallback(missing: "/Users/meow", used: nil, item: "tab", home: "/Users/me"),
                       "/Users/meow no longer exists, so the new tab opened in the home folder.")
        XCTAssertEqual(SidebarSpaceCopy.folderFallback(missing: "/srv/x", used: "/srv", item: "Space", home: nil),
                       "/srv/x no longer exists, so the new Space opened in /srv.")
    }

    func testSpaceTooltipSaysWhereTheBranchStands() {
        XCTAssertEqual(SidebarSpaceCopy.gitDivergence(ahead: 3, behind: 1), "3 commits ahead, 1 behind upstream")
        XCTAssertEqual(SidebarSpaceCopy.gitDivergence(ahead: 1, behind: 4), "1 commit ahead, 4 behind upstream")
        XCTAssertEqual(SidebarSpaceCopy.gitDivergence(ahead: 1, behind: 0), "1 commit ahead of upstream")
        XCTAssertEqual(SidebarSpaceCopy.gitDivergence(ahead: 2, behind: 0), "2 commits ahead of upstream")
        XCTAssertEqual(SidebarSpaceCopy.gitDivergence(ahead: 0, behind: 1), "1 commit behind upstream")
        XCTAssertEqual(SidebarSpaceCopy.gitDivergence(ahead: 0, behind: 2), "2 commits behind upstream")
        XCTAssertNil(SidebarSpaceCopy.gitDivergence(ahead: 0, behind: 0))
        XCTAssertEqual(SidebarSpaceCopy.spaceTooltip(label: "work", path: "~/devel/work", divergence: "1 commit ahead of upstream"),
                       "work\n~/devel/work\n1 commit ahead of upstream")
        XCTAssertEqual(SidebarSpaceCopy.spaceTooltip(label: "work", path: nil, divergence: nil), "work")
        XCTAssertEqual(SidebarSpaceCopy.spaceTooltip(label: "work", path: nil, divergence: "2 commits behind upstream"),
                       "work\n2 commits behind upstream")
    }

    func testSpacesCopyNamesTheConnectionOnlyAmongSeveral() {
        XCTAssertEqual(SidebarSpaceCopy.connection(machine: nil, session: "work"), "Local · work")
        XCTAssertEqual(SidebarSpaceCopy.connection(machine: "Devbox", session: "agents"), "Devbox · agents")
        XCTAssertEqual(SidebarSpaceCopy.addSpace(connections: 1, connection: "Local · work"), "New Space")
        XCTAssertEqual(SidebarSpaceCopy.addSpace(connections: 2, connection: "Local · work"), "New Space on Local · work")
        XCTAssertEqual(SidebarSpaceCopy.noSpaces, "No Spaces ·")
        XCTAssertTrue(SidebarSpaceCopy.showsNoSpaces(connected: true, spaces: 0))
        XCTAssertFalse(SidebarSpaceCopy.showsNoSpaces(connected: true, spaces: 2))
        XCTAssertFalse(SidebarSpaceCopy.showsNoSpaces(connected: true, spaces: nil))
        XCTAssertFalse(SidebarSpaceCopy.showsNoSpaces(connected: false, spaces: 0))
        XCTAssertEqual(SidebarSpaceCopy.actionFailed(action: "rename the Space", connection: "Local · work",
                                                     error: "Name taken."),
                       "Couldn’t rename the Space on Local · work. Name taken.")
        XCTAssertEqual(SidebarSpaceCopy.actionFailed(action: nil, connection: "Local · work",
                                                     error: "The move was sent."),
                       "Local · work: The move was sent.")
    }

    func testSpaceMenuGroupsAndOrder() {
        XCTAssertEqual(SpaceMenuItem.groups(crew: true, path: true, local: true, forwarding: false, host: true, connected: true),
                       [[.newTab, .rename, .crewBoard, .manageCrew], [.moveUp, .moveDown], [.copyPath, .reveal], [.close],
                        [.connections, .removeHost]])
        XCTAssertEqual(SpaceMenuItem.groups(crew: false, path: true, local: false, forwarding: true, host: true, connected: false),
                       [[.newTab, .rename], [.moveUp, .moveDown], [.copyPath, .portForwarding], [.close],
                        [.connections, .removeHost, .reconnect]])
        XCTAssertEqual(SpaceMenuItem.groups(crew: false, path: false, local: false, forwarding: false, host: false, connected: true),
                       [[.newTab, .rename], [.moveUp, .moveDown], [.close]])
    }

    func testAMovedSpaceIsAnnounced() {
        XCTAssertEqual(SidebarSpaceCopy.moved("work", by: -1), "Moved work up")
        XCTAssertEqual(SidebarSpaceCopy.moved("work", by: 1), "Moved work down")
    }

    func testSessionMenuListsOpenConnectionsThenTheLatestClosed() {
        func local(_ name: String) -> HerdrWindowConnection { HerdrWindowConnection(session: name) }
        let menu = HerdrSessionMenu(open: [local("work"), local("default")],
                                    closed: ["a", "b", "c", "d", "default", "e", "f"].map(local))
        XCTAssertEqual(menu.open.map(\.session), ["work", "default"])
        XCTAssertEqual(menu.recent.map(\.session), ["f", "e", "d", "c", "b"])
        XCTAssertEqual(HerdrSessionMenu(open: [local("work")], closed: []).recent, [])
    }

    // MARK: Starting a crew

    private func plan(_ pairs: [(String, String)]) throws -> [CrewReply.Action] {
        let json = pairs.map { #"{"role":"\#($0.0)","action":"\#($0.1)"}"# }.joined(separator: ",")
        return try JSONDecoder().decode([CrewReply.Action].self, from: Data("[\(json)]".utf8))
    }

    private func reply(_ actions: [(String, String)], roles: [String] = []) throws -> CrewReply {
        let payload: [String: Any] = [
            "version": 1, "root": "/p", "crew": "p", "supported": true, "exists": true, "revision": "r",
            "instances": [], "warnings": [], "roles": roles.map { ["name": $0, "agent": "claude"] },
            "actions": actions.map { ["role": $0.0, "action": $0.1] }]
        return try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    func testOnlyARoleThatWouldResumeOffersANewConversation() throws {
        let roles = ["lead", "dev", "reviewer", "qa"]
        let actions = try plan([("lead", "resume"), ("dev", "running"), ("reviewer", "stopped"), ("qa", "create"),
                                ("lead-board", "create")])
        func offers(_ role: String, chosen: Set<String> = []) -> Bool {
            CrewPlanWords.canStartFresh(actions.first { $0.role == role }!, roles: roles, chosen: chosen)
        }
        XCTAssertTrue(offers("lead"))
        XCTAssertFalse(offers("dev"), "A running role closes its tab first")
        XCTAssertFalse(offers("reviewer"))
        XCTAssertFalse(offers("qa"), "A role with no conversation to resume has no choice")
        XCTAssertFalse(offers("lead-board"), "The board is no role")
        // Once chosen, the plan reads `create` or `new`, and the choice stays offered so as to be taken back.
        XCTAssertTrue(offers("qa", chosen: ["qa"]))
        XCTAssertFalse(offers("dev", chosen: ["dev"]), "A role that came to run since has none")
        // Left alone, only when a new conversation is what would start it.
        let left = try JSONDecoder().decode([CrewReply.Action].self, from: Data(
            #"[{"role":"dev","action":"skip","freshStartsIt":true},{"role":"qa","action":"skip"}]"#.utf8))
        XCTAssertEqual(left.map { CrewPlanWords.canStartFresh($0, roles: roles, chosen: []) }, [true, false])
    }

    func testThePlanSaysWhatStartWillDoInItsOwnVerbs() throws {
        XCTAssertEqual(CrewPlanWords.verb("create"), "Starts in a new terminal")
        XCTAssertEqual(CrewPlanWords.verb("running"), "Already running")
        XCTAssertEqual(CrewPlanWords.verb("stopped"), "No agent in its terminal; left as it is")
        XCTAssertEqual(CrewPlanWords.verb("resume"), "Resumes its session")
        XCTAssertEqual(CrewPlanWords.verb("repair"), "Starts in its idle terminal")
        XCTAssertEqual(CrewPlanWords.verb("skip"), "Left alone")
        XCTAssertEqual(CrewPlanWords.verb("new"), "Starts a new conversation in its idle terminal")
        XCTAssertEqual(CrewPlanWords.verb("launch"), "Launch", "A verb of a later engine passes through")
        let mixed = try plan([("lead", "create"), ("dev", "create"), ("reviewer", "running")])
        XCTAssertEqual(CrewPlanWords.rolesToStart(mixed, roles: []), ["lead", "dev"])
        XCTAssertEqual(CrewPlanWords.summary(mixed, roles: []), "Will start lead and dev. reviewer is already running.")
        XCTAssertEqual(CrewPlanWords.startTitle(mixed, roles: []), "Start 2 Roles")
        XCTAssertEqual(CrewPlanWords.startTitle(try plan([("lead", "create")]), roles: []), "Start 1 Role")
        XCTAssertEqual(CrewPlanWords.startTitle([], roles: []), "Start Crew")
        XCTAssertNil(CrewPlanWords.summary([], roles: []))
    }

    func testTheBoardIsNotARoleInThePlan() throws {
        let roles = ["lead", "dev"]
        let board = try plan([("lead", "create"), ("dev", "create"), ("board", "create")])
        XCTAssertTrue(CrewPlanWords.isBoard(board[2], roles: roles))
        XCTAssertFalse(CrewPlanWords.isBoard(board[0], roles: roles))
        XCTAssertEqual(CrewPlanWords.rolesToStart(board, roles: roles), ["lead", "dev"], "The board is not counted as a role")
        XCTAssertEqual(CrewPlanWords.boardToStart(board, roles: roles), "board")
        XCTAssertEqual(CrewPlanWords.startTitle(board, roles: roles), "Start 2 Roles and the Board")
        XCTAssertEqual(CrewPlanWords.summary(board, roles: roles), "Will start lead, dev and the board.")
        let recovering = try plan([("lead", "resume"), ("board", "repair")])
        XCTAssertEqual(CrewPlanWords.startTitle(recovering, roles: roles), "Recover 1 Role and the Board")
        let onlyBoard = try plan([("lead", "running"), ("dev", "running"), ("board", "create")])
        XCTAssertEqual(CrewPlanWords.startTitle(onlyBoard, roles: roles), "Start the Board")
        XCTAssertEqual(CrewPlanWords.startTitle(try plan([("lead", "running"), ("board", "repair")]), roles: roles),
                       "Recover the Board")
        XCTAssertEqual(CrewPlanWords.rolesToStart(onlyBoard, roles: roles), [])
        let idle = try plan([("lead", "running"), ("dev", "running"), ("board", "running")])
        XCTAssertNil(CrewPlanWords.startTitle(idle, roles: roles), "A running board leaves nothing to start")
        XCTAssertNil(CrewPlanWords.boardToStart(idle, roles: roles))
        XCTAssertEqual(CrewPlanWords.summary(idle, roles: roles), "lead, dev and the board are already running.")
        XCTAssertEqual(CrewPlanWords.summary(try plan([("board", "running"), ("lead", "create")]), roles: roles),
                       "Will start lead. The board is already running.")
        XCTAssertEqual(CrewPlanWords.summary(try plan([("lead", "running"), ("board", "skip")]), roles: roles),
                       "lead is already running. The board is left alone.")
        XCTAssertEqual(CrewPlanWords.result(board, roles: roles), "Crew started: 2 started, the board started.")
        XCTAssertEqual(CrewPlanWords.result(try plan([("lead", "running"), ("board", "stopped")]), roles: roles),
                       "Crew started: 1 already running, the board without an agent.")
        XCTAssertFalse(CrewPlanWords.isBoard(board[2], roles: []), "Without the manifest's roles nothing is the board")
    }

    @MainActor
    func testTheProgressWatchesTheBoardToo() async throws {
        let model = CrewStartModel()
        model.pollInterval = .milliseconds(10)
        model.announce = { _ in }
        let gate = Gate()
        final class Roles { var live: Set<String> = ["other"]; var reads = 0 }
        let roles = Roles()
        let finished = try reply([("lead", "create"), ("board", "create")], roles: ["lead"])
        model.begin(identity: ["c"], space: "api", roles: ["lead"], board: "board",
                    start: { _ in await gate.wait(); return finished }, live: { roles.reads += 1; return roles.live })
        XCTAssertEqual(model.run?.board, "board")
        await waitUntil("baseline read") { roles.reads >= 1 }
        roles.live = ["lead", "board", "other"]
        await waitUntil("both counted") { model.run?.started == 2 }
        gate.open()
        await waitUntil("result") { model.outcome != nil }
        XCTAssertEqual(model.outcome?.message, "Crew started: 1 started, the board started.")
    }

    func testEverySevenVerbHasItsEffectAndItsLine() throws {
        let all = try plan([("a", "create"), ("b", "resume"), ("c", "repair"), ("d", "running"), ("e", "stopped"),
                            ("f", "skip"), ("g", "new")])
        XCTAssertEqual(all.map { CrewPlanWords.effect($0.action) },
                       [.start, .recover, .recover, .none, .none, .none, .start])
        XCTAssertEqual(CrewPlanWords.rolesToStart(all, roles: []), ["a", "b", "c", "g"], "Start acts on these only")
        XCTAssertEqual(CrewPlanWords.summary(all, roles: []),
                       "Will start a. Will start a new conversation for g. Will resume b. "
                       + "Will start c in its idle terminal. d is already running. "
                       + "e has no agent; start leaves it and the warnings say how to restart. f is left alone.")
        XCTAssertEqual(CrewPlanWords.startTitle(all, roles: []), "Start 2, Recover 2")
        XCTAssertEqual(CrewPlanWords.summary(try plan([("g", "new"), ("h", "new")]), roles: []),
                       "Will start new conversations for g and h.")
        XCTAssertEqual(CrewPlanWords.startTitle(try plan([("b", "resume"), ("c", "repair")]), roles: []), "Recover 2 Roles")
        XCTAssertEqual(CrewPlanWords.startTitle(try plan([("b", "resume")]), roles: []), "Recover 1 Role")
        XCTAssertEqual(CrewPlanWords.effect("launch"), .other)
        XCTAssertEqual(CrewPlanWords.startTitle(try plan([("a", "create"), ("n", "launch")]), roles: []), "Start 2 Roles",
                       "An unknown verb is assumed to act")
        XCTAssertEqual(CrewPlanWords.summary(try plan([("n", "launch")]), roles: []), "n: Launch.")
        XCTAssertEqual(CrewPlanWords.summary(try plan([("d", "running"), ("e", "running")]), roles: []),
                       "d and e are already running.")
        XCTAssertEqual(CrewPlanWords.summary(try plan([("e", "stopped"), ("g", "stopped")]), roles: []),
                       "e and g have no agent; start leaves them and the warnings say how to restart.")
        XCTAssertEqual(CrewPlanWords.summary(try plan([("f", "skip"), ("h", "skip")]), roles: []), "f and h are left alone.")
    }

    func testAPlanWithNothingToStartSaysWhy() throws {
        let running = try plan([("lead", "running"), ("dev", "running")])
        XCTAssertNil(CrewPlanWords.startTitle(running, roles: []))
        XCTAssertEqual(CrewPlanWords.idleNote(running), "Every role is already running.")
        let idle = try plan([("lead", "running"), ("dev", "stopped"), ("board", "skip")])
        XCTAssertNil(CrewPlanWords.startTitle(idle, roles: []))
        XCTAssertEqual(CrewPlanWords.idleNote(idle), "There is nothing for start to do.")
        XCTAssertEqual(CrewPlanWords.rolesToStart(idle, roles: []), [])
    }

    func testAFinishedStartReportsWhatItDid() throws {
        XCTAssertEqual(CrewPlanWords.result(try plan([("a", "create"), ("b", "create"), ("c", "running")]), roles: []),
                       "Crew started: 2 started, 1 already running.")
        XCTAssertEqual(CrewPlanWords.result(try plan([("a", "resume")]), roles: []), "Crew started: 1 recovered.")
        XCTAssertEqual(CrewPlanWords.result(try plan([("a", "create"), ("b", "resume"), ("c", "repair"), ("d", "running"),
                                                       ("e", "stopped"), ("f", "skip")]), roles: []),
                       "Crew started: 1 started, 2 recovered, 1 already running, 1 without an agent, 1 left alone.")
        XCTAssertEqual(CrewPlanWords.result(try plan([("a", "create"), ("n", "new")]), roles: []),
                       "Crew started: 2 started.", "A new conversation counts as started")
        XCTAssertEqual(CrewPlanWords.result(try plan([("a", "create"), ("n", "launch")]), roles: []),
                       "Crew started: 1 started, 1 launch.", "An unknown verb is neither started nor recovered")
        XCTAssertEqual(CrewPlanWords.result([], roles: []), "Crew started.")
    }

    @MainActor
    private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var opened = false
        func wait() async {
            if opened { return }
            await withCheckedContinuation { continuation = $0 }
        }
        func open() {
            opened = true
            continuation?.resume()
            continuation = nil
        }
    }

    @MainActor
    func testAStartRunsOutsideTheSheetAndReportsProgressAndResult() async throws {
        let model = CrewStartModel()
        model.pollInterval = .milliseconds(10)
        final class Said { var lines: [String] = [] }
        let said = Said()
        model.announce = { said.lines.append($0) }
        let gate = Gate()
        final class Roles { var live: Set<String> = ["reviewer"]; var reads = 0 }
        let roles = Roles()
        let finished = try reply([("lead", "create"), ("dev", "create"), ("reviewer", "running")])
        XCTAssertTrue(model.begin(identity: ["c", "s1", "/p"], space: "api", roles: ["lead", "dev"],
                                  start: { _ in await gate.wait(); return finished },
                                  live: { roles.reads += 1; return roles.live }))
        XCTAssertEqual(model.run?.roles, ["lead", "dev"])
        XCTAssertEqual(model.run?.started, 0)
        XCTAssertFalse(model.begin(identity: ["c", "s2", "/q"], space: "docs", roles: ["x"],
                                   start: { _ in finished }, live: { [] }), "One start at a time")
        // The start reads who is live before it begins, as it does with a real terminal list,
        // which takes a moment: only roles that appear after that read are counted.
        await waitUntil("baseline read") { roles.reads >= 1 }
        roles.live.insert("lead")
        await waitUntil("progress") { model.run?.started == 1 }
        gate.open()
        await waitUntil("result") { model.outcome != nil }
        XCTAssertNil(model.run)
        XCTAssertEqual(model.outcome?.kind, .started)
        XCTAssertEqual(model.outcome?.message, "Crew started: 2 started, 1 already running.")
        XCTAssertEqual(model.outcome?.identity, ["c", "s1", "/p"])
        XCTAssertEqual(said.lines, ["Starting the crew in api.", "Crew started: 2 started, 1 already running."])
        model.dismissOutcome()
        XCTAssertNil(model.outcome)
        XCTAssertTrue(model.begin(identity: ["c", "s1", "/p"], space: "api", roles: [],
                                  start: { _ in finished }, live: { [] }), "Free again")
        await waitUntil("second result") { model.outcome != nil }
    }

    @MainActor
    func testCancellingAStartStopsTheHelperAndKeepsWhatRan() async throws {
        let model = CrewStartModel()
        model.pollInterval = .milliseconds(10)
        model.announce = { _ in }
        XCTAssertTrue(model.begin(identity: ["c"], space: "api", roles: ["lead"], start: { cancellation in
            while !cancellation.isCancelled { try await Task.sleep(for: .milliseconds(5)) }
            throw WorkspaceFileError.message("The command was terminated")
        }, live: { [] }))
        model.cancel()
        XCTAssertEqual(model.run?.cancelling, true, "It says it is stopping")
        await waitUntil("stopped") { model.outcome != nil }
        XCTAssertEqual(model.outcome?.kind, .stopped)
        XCTAssertEqual(model.outcome?.message, CrewStartModel.stoppedMessage)
        XCTAssertNil(model.run)
        model.cancel()
        XCTAssertNil(model.run, "Nothing to cancel")
    }

    @MainActor
    func testAFailedStartKeepsItsErrorAndSaysToPreviewAgain() async throws {
        let model = CrewStartModel()
        model.announce = { _ in }
        model.begin(identity: ["c"], space: "api", roles: ["lead"],
                    start: { _ in throw WorkspaceFileError.message("hc could not start") }, live: { [] })
        await waitUntil("failed") { model.outcome != nil }
        XCTAssertEqual(model.outcome?.kind, .failed)
        XCTAssertTrue(model.outcome?.message.contains("hc could not start") == true)
        XCTAssertTrue(model.outcome?.message.contains("Start Crew… again shows what’s left") == true)
    }

    func testCrewRosterActions() {
        XCTAssertEqual(CrewRosterAction.actions(exists: false, supported: true).map(\.title), ["Set Up Crew…"])
        XCTAssertEqual(CrewRosterAction.actions(exists: false, supported: false).map(\.title), ["Set Up Crew…"])
        // Bring Crew Up is Start Crew…, so only Start Crew… is listed.
        XCTAssertEqual(CrewRosterAction.actions(exists: true, supported: true).map(\.title),
                       ["Manage Crew…", "Start Crew…", "Crew Board…"])
        // A crew wooloo can't edit, it can't start either: herdr-crew, installed separately, does.
        XCTAssertEqual(CrewRosterAction.actions(exists: true, supported: false).map(\.title),
                       ["Manage Crew…", "Crew Board…"])
        XCTAssertEqual(CrewRosterAction.actions(exists: nil, supported: false).map(\.title),
                       ["Manage Crew…", "Crew Board…"])
        // Whatever else is offered: a crew wooloo can't edit, or whose plan is refused, can still have a machine that reaches this Mac.
        for supported in [true, false] {
            XCTAssertEqual(CrewRosterAction.actions(exists: true, supported: supported, givesAccess: true).last?.title, "Revoke Machine Access…")
        }
        XCTAssertEqual(CrewRosterAction.actions(exists: nil, supported: false, givesAccess: true).last, .revoke)
    }

    // MARK: Behaviour of the sheet

    private func makeDraft(_ names: [String]) throws -> CrewDraft {
        let roles = names.map { ["name": $0, "agent": "claude", "prompt": "p"] }
        let payload: [String: Any] = [
            "version": 1, "root": "/p", "crew": "p", "supported": true, "exists": true, "revision": "r",
            "instances": [], "warnings": [], "roles": roles, "actions": [], "writer": names.first ?? ""]
        return CrewDraft(reply: try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject: payload)))
    }

    func testRoleNamesAreCheckedBeforeSaving() throws {
        var draft = try makeDraft(["lead", "dev"])
        XCTAssertNil(draft.saveBlocker)
        XCTAssertNil(draft.nameProblem(for: draft.roles[0].id))
        draft.roles[1].name = "  "
        XCTAssertEqual(draft.nameProblem(for: draft.roles[1].id), "Give this role a name.")
        XCTAssertNil(draft.nameProblem(for: draft.roles[0].id), "Only the role that has the problem")
        XCTAssertEqual(draft.saveBlocker, "Name every role to save the crew.")
        draft.roles[1].name = "Lead "
        XCTAssertEqual(draft.nameProblem(for: draft.roles[1].id), "Another role is already called “Lead”.",
                       "Case and spaces don’t make a different role")
        XCTAssertEqual(draft.nameProblem(for: draft.roles[0].id), "Another role is already called “lead”.")
        XCTAssertEqual(draft.saveBlocker, "Two roles are called “Lead”: rename one to save the crew.")
        draft.roles[1].name = "reviewer"
        XCTAssertNil(draft.saveBlocker)
        draft.roles = []
        XCTAssertEqual(draft.saveBlocker, "Add a role to save the crew.")
    }

    func testRolesReorderByDragLikeTheListHandsThemOver() throws {
        var draft = try makeDraft(["lead", "dev", "reviewer"])
        let writer = draft.writer
        draft.moveRoles(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        XCTAssertEqual(draft.roles.map(\.name), ["reviewer", "lead", "dev"])
        draft.moveRoles(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        XCTAssertEqual(draft.roles.map(\.name), ["lead", "dev", "reviewer"])
        XCTAssertEqual(draft.writer, writer, "The writer is the same role wherever it sits")
    }

    private func crew(supported: Bool, agents: [(String, String)], memory: String?) throws -> CrewReply {
        var payload: [String: Any] = [
            "version": 1, "root": "/p", "crew": "p", "supported": supported, "exists": true, "revision": "r",
            "instances": [], "warnings": [], "roles": agents.map { ["name": $0.0, "agent": $0.1] }, "actions": []]
        payload["memory"] = memory
        return try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    func testAReadOnlyCrewSaysWhyAndWhatToDo() throws {
        XCTAssertNil(try crew(supported: true, agents: [("lead", "claude")], memory: "JSON").readOnlyReason)
        let codex = try XCTUnwrap(crew(supported: false, agents: [("lead", "claude"), ("dev", "codex")], memory: "JSON").readOnlyReason)
        XCTAssertTrue(codex.contains("Codex roles (dev)"), codex)
        XCTAssertFalse(codex.contains("Wiki memory"), codex)
        XCTAssertTrue(codex.contains("herdr-crew command-line tool, installed separately"), codex)
        XCTAssertFalse(codex.contains("Bring Up in Terminal"), codex)
        let wiki = try XCTUnwrap(crew(supported: false, agents: [("lead", "claude")], memory: "Wiki").readOnlyReason)
        XCTAssertTrue(wiki.contains("Wiki memory"), wiki)
        XCTAssertFalse(wiki.contains("roles ("), wiki)
        let both = try XCTUnwrap(crew(supported: false, agents: [("dev", "codex")], memory: "Wiki").readOnlyReason)
        XCTAssertTrue(both.contains("Codex roles (dev) and Wiki memory"), both)
        let unknown = try XCTUnwrap(crew(supported: false, agents: [("lead", "claude")], memory: nil).readOnlyReason)
        XCTAssertTrue(unknown.hasPrefix("wooloo can’t edit or start this crew."), unknown)
    }

    func testTerminalsAreNamedByRoleNotByAddress() throws {
        XCTAssertEqual(CrewTerminalNames.openTitles(roles: ["dev"]), ["Open dev Terminal"])
        XCTAssertEqual(CrewTerminalNames.openTitles(roles: ["dev", "lead", "dev"]),
                       ["Open dev Terminal 1", "Open lead Terminal", "Open dev Terminal 2"])
        let rows = CrewRoster.rows(roles: ["dev"], writer: nil,
                                   terminals: [roleTerminal("t7", role: "dev", state: nil)], board: nil)
        XCTAssertEqual(rows.first?.openTitles, ["Open dev Terminal"], "One terminal: one plain title, and the row itself opens it")
        XCTAssertEqual(CrewRoster.address(of: "dev", terminals: [roleTerminal("t7", role: "dev", state: nil)]), "t7")
        XCTAssertNil(CrewRoster.address(of: "lead", terminals: [roleTerminal("t7", role: "dev", state: nil)]))
        XCTAssertEqual(CrewBoardWords.terminalLine(tab: "dev", state: "live"), "dev · live")
        XCTAssertEqual(CrewBoardWords.terminalLine(tab: nil, state: "live"), "Terminal · live")
    }

    func testAnEmptyPlanSaysSo() throws {
        XCTAssertNil(CrewPlanWords.summary([], roles: []))
        XCTAssertEqual(CrewPlanWords.emptyPlan, "The plan lists no role actions.")
        XCTAssertEqual(CrewPlanWords.idleNote(try plan([("lead", "running"), ("dev", "running")])), "Every role is already running.")
    }

    // MARK: The Crew tab's rows

    private func board(sessions: [(role: String, state: String, now: String)], urgent: [String] = []) throws -> CrewBoard.Content {
        let payload: [String: Any] = [
            "updatedAt": "2026-12-11T10:00:00Z",
            "sessions": sessions.map { ["role": $0.role, "state": $0.state, "now": $0.now, "next": []] },
            "owner": ["urgent": urgent, "beforeMain": [], "optional": []],
            "recent": []]
        return try JSONDecoder().decode(CrewBoard.Content.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private func roleTerminal(_ address: String, role: String, state: String?, turn: UInt64 = 1,
                              labels: [String: String] = [:]) -> CoreTerminal {
        CoreTerminal(address: address, labels: ["crew.tab": role].merging(labels) { $1 },
                     status: state.map { CoreStatus(state: $0, app: "claude", msg: nil, title: nil) }, turn: turn)
    }

    func testARoleShowsItsTerminalsStateAndTheBoardsCurrentTask() throws {
        let content = try board(sessions: [("lead", "working", "Plan the release"), ("dev", "idle", "Fix the parser"),
                                           ("reviewer", "blocked", "  ")])
        let rows = CrewRoster.rows(roles: ["lead", "dev", "reviewer"], writer: "lead",
                                   terminals: [roleTerminal("t1", role: "lead", state: "working"),
                                               roleTerminal("t2", role: "dev", state: "working")],
                                   board: content)
        let lead = try XCTUnwrap(rows.first { $0.name == "lead" })
        XCTAssertEqual(lead.state, .working)
        XCTAssertTrue(lead.live)
        XCTAssertTrue(lead.isWriter)
        XCTAssertEqual(lead.now, "Plan the release")
        XCTAssertEqual(lead.addresses, ["t1"])
        let dev = try XCTUnwrap(rows.first { $0.name == "dev" })
        XCTAssertEqual(dev.state, .working, "The terminal's state wins over what the board declares")
        XCTAssertEqual(dev.now, "Fix the parser")
        let reviewer = try XCTUnwrap(rows.first { $0.name == "reviewer" })
        XCTAssertNil(reviewer.state, "With no terminal the role has no state of its own")
        XCTAssertEqual(reviewer.declared, "blocked")
        XCTAssertEqual(reviewer.notRunningLine, "Not running · board: blocked")
        XCTAssertFalse(reviewer.live)
        XCTAssertFalse(reviewer.needsYou, "The board's word is not Herdr's state")
        XCTAssertNil(reviewer.now, "A blank task is no task")
        XCTAssertEqual(reviewer.addresses, [])
        XCTAssertEqual(reviewer.spokenState, "not running, the board says blocked")
        XCTAssertNil(lead.notRunningLine)
        XCTAssertEqual(lead.spokenState, "working")
    }

    /// A role on a machine is a row like the others: its state is its terminal's, which can't be opened nor restarted from here.
    func testARoleOnAMachineIsARowWithNothingToOpen() throws {
        let place = CrewRosterStar.Place(machine: "build-box", address: "build-box/t2", openCommand: "hc attach build-box/t2")
        let far = roleTerminal("build-box/t2", role: "dev", state: "blocked", labels: [CrewRestart.versionLabel: "2.1.0"])
        let row = try XCTUnwrap(CrewRoster.rows(roles: ["dev"], writer: nil, terminals: [far], board: nil, installed: .init(2, 2, 0),
                                                star: CrewRosterStar(places: ["dev": place])).first)
        XCTAssertTrue(row.live)
        XCTAssertTrue(row.needsYou)
        XCTAssertEqual(row.addresses, [])
        XCTAssertNil(row.restart)
        XCTAssertEqual(row.place, place)
        XCTAssertNil(row.notRunningLine)
        XCTAssertNil(row.placeLine)
        XCTAssertNil(CrewRoster.writerAddress(writer: "dev", terminals: [far]))
        XCTAssertEqual(CrewBoardWords.terminalLine(tab: "dev", state: "live", machine: "build-box"), "dev on build-box · live")
    }

    /// Its restart names the machine, and never a newer Claude: no machine is asked which one it has.
    func testARoleOnAMachineOffersItsRestartOnlyInItsOwnTerminal() throws {
        func offer(canRestart: Bool = true, at address: String = "build-box/t2", state: String = "idle") throws -> CrewRestart.Offer? {
            var far = CoreTerminal(address: address, labels: ["crew.tab": "dev", "crew.kind": "claude", "crew.session": "s-dev",
                                                              CrewRestart.versionLabel: "2.1.0", CrewRestart.pidLabel: "200"],
                                   status: CoreStatus(state: state, app: "claude-code", msg: nil, title: nil))
            far.pid = 100
            far.foreground = CoreTerminal.Foreground(cwd: nil, argv: ["claude", "--resume", "s-dev", "-n", "dev"], pid: 200)
            let place = CrewRosterStar.Place(machine: "build-box", address: "build-box/t2", canRestart: canRestart)
            let rows = CrewRoster.rows(roles: ["dev"], writer: nil, terminals: [far], board: nil, installed: .init(2, 2, 0), star: .init(places: ["dev": place]))
            XCTAssertEqual(CrewRestart.idleRoles(rows, role: \.name, offer: { $0.restart }), [], "Restart Idle Roles is for this Mac")
            return try XCTUnwrap(rows.first).restart
        }
        let ready = try XCTUnwrap(offer())
        XCTAssertEqual(ready.title, "Restart Claude on build-box")
        XCTAssertTrue(ready.isReady)
        XCTAssertNil(ready.caption)
        XCTAssertEqual(try offer(state: "working")?.unavailable, "Can't restart now: working")
        XCTAssertNil(try offer(canRestart: false), "the row says what to do")
        XCTAssertNil(try offer(at: "other-box/t2"))
    }

    func testARoleReadsHerdrSeenLikeTheAgentInbox() throws {
        // A finished turn nobody has looked at is done; once seen, idle.
        let unseen = roleTerminal("t1", role: "dev", state: "idle", turn: 5, labels: ["herdr.seen": "3"])
        let seen = roleTerminal("t2", role: "lead", state: "idle", turn: 5, labels: ["herdr.seen": "5"])
        let rows = CrewRoster.rows(roles: ["lead", "dev"], writer: nil, terminals: [unseen, seen], board: nil)
        XCTAssertEqual(rows.first { $0.name == "dev" }?.state, .done)
        XCTAssertEqual(rows.first { $0.name == "lead" }?.state, .idle)
        XCTAssertEqual(rows.map(\.name), ["lead", "dev"], "Manifest order when nobody needs you")
        XCTAssertNil(rows[0].now)
    }

    /// The roster keeps the manifest's order, whatever the states: a role that asks does not move (#500).
    func testRolesKeepTheManifestOrderWhateverTheirStates() throws {
        let rows = CrewRoster.rows(roles: ["lead", "dev", "reviewer", "designer"], writer: "lead",
                                   terminals: [roleTerminal("t1", role: "lead", state: "working"),
                                               roleTerminal("t2", role: "dev", state: "blocked"),
                                               roleTerminal("t3", role: "reviewer", state: "working"),
                                               roleTerminal("t4", role: "designer", state: "error")],
                                   board: nil)
        // An error is urgent (its dot) but is not a question: one rule for the roster and the sidebar (#497).
        XCTAssertEqual(rows.map(\.name), ["lead", "dev", "reviewer", "designer"])
        XCTAssertEqual(rows.map(\.needsYou), [false, true, false, false])
        for states in [["working", "working", "working", "working"], ["blocked", "done", "blocked", "idle"], ["idle", "idle", "error", "blocked"]] {
            let changed = CrewRoster.rows(roles: ["lead", "dev", "reviewer", "designer"], writer: "lead",
                                          terminals: zip(["lead", "dev", "reviewer", "designer"], states).enumerated().map {
                                              roleTerminal("t\($0.offset + 1)", role: $0.element.0, state: $0.element.1)
                                          }, board: nil)
            XCTAssertEqual(changed.map(\.name), ["lead", "dev", "reviewer", "designer"], "\(states)")
        }
    }

    func testARoleWithSeveralTerminalsShowsTheMostUrgentAndOpensTheFirst() throws {
        let rows = CrewRoster.rows(roles: ["dev"], writer: nil,
                                   terminals: [roleTerminal("t1", role: "dev", state: "working"),
                                               roleTerminal("t2", role: "dev", state: "blocked"),
                                               roleTerminal("t3", role: "other", state: "blocked")],
                                   board: nil)
        XCTAssertEqual(rows[0].state, .blocked)
        XCTAssertEqual(rows[0].addresses, ["t1", "t2"], "Clicking opens the first; the menu lists each")
    }

    func testAnUnknownDeclaredStateIsShownNotHidden() throws {
        let content = try board(sessions: [("dev", "Waiting", "Waiting for review")])
        let row = try XCTUnwrap(CrewRoster.rows(roles: ["dev"], writer: nil, terminals: [], board: content).first)
        XCTAssertNil(row.state)
        XCTAssertEqual(row.declared, "waiting")
        XCTAssertFalse(row.needsYou)
        XCTAssertEqual(row.spokenState, "not running, the board says waiting")
        XCTAssertEqual(row.notRunningLine, "Not running · board: waiting")
        let bare = try XCTUnwrap(CrewRoster.rows(roles: ["x"], writer: nil, terminals: [], board: nil).first)
        XCTAssertNil(bare.state)
        XCTAssertNil(bare.declared)
        XCTAssertEqual(bare.notRunningLine, "Not running")
        XCTAssertEqual(bare.spokenState, "not running")
    }

    /// #504: a role that runs an older Claude than the installed one says so, and whether it may restart now.
    func testARoleThatRunsAnOlderClaudeOffersARestart() throws {
        func terminal(_ role: String, started: String, state: String, front: Int64 = 200) -> CoreTerminal {
            var terminal = CoreTerminal(address: "t-\(role)", labels: ["crew.tab": role, "crew.kind": "claude", "crew.session": "s-\(role)",
                                                                       CrewRestart.versionLabel: started, CrewRestart.pidLabel: "200"],
                                        status: CoreStatus(state: state, app: "claude-code", msg: nil, title: nil))
            terminal.pid = 100
            terminal.foreground = CoreTerminal.Foreground(cwd: nil, argv: ["claude", "--resume", "s-\(role)", "-n", role], pid: front)
            return terminal
        }
        let rows = CrewRoster.rows(roles: ["lead", "dev", "reviewer", "designer"], writer: "lead",
                                   terminals: [terminal("lead", started: "2.1.69", state: "idle"),
                                               terminal("dev", started: "2.1.69", state: "working"),
                                               terminal("reviewer", started: "2.1.70", state: "idle"),
                                               terminal("designer", started: "2.1.69", state: "idle", front: 100)],
                                   board: nil, installed: CrewClaudeAvailability.Version(2, 1, 70))
        // The reviewer is up to date; the designer's shell is in front, so its recorded version is not trusted.
        XCTAssertEqual(rows.map { $0.restart?.caption },
                       ["Claude 2.1.70 installed · restart to apply", "Claude 2.1.70 installed · can't restart: working", nil, nil])
        XCTAssertEqual(CrewRestart.idleRoles(rows, role: \.name, offer: { $0.restart }), ["lead"])
        let without = CrewRoster.rows(roles: ["lead"], writer: nil, terminals: [terminal("lead", started: "2.1.69", state: "idle")], board: nil)
        XCTAssertNil(without[0].restart?.caption, "no installed version read, no notice")
    }

    func testABlockedBoardEntryWithoutATerminalDoesNotNeedYou() throws {
        let content = try board(sessions: [("lead", "working", "Plan"), ("reviewer", "blocked", "Waiting on you")])
        let rows = CrewRoster.rows(roles: ["lead", "reviewer"], writer: "lead",
                                   terminals: [roleTerminal("t1", role: "lead", state: "working")], board: content)
        XCTAssertEqual(rows.map(\.name), ["lead", "reviewer"])
        XCTAssertEqual(rows.map(\.needsYou), [false, false])
        // The same role with a live blocked terminal does.
        let live = CrewRoster.rows(roles: ["lead", "reviewer"], writer: "lead",
                                   terminals: [roleTerminal("t1", role: "lead", state: "working"),
                                               roleTerminal("t2", role: "reviewer", state: "blocked")], board: content)
        XCTAssertEqual(live.map(\.name), ["lead", "reviewer"], "it asks, and it stays where the manifest has it")
        XCTAssertEqual(live.map(\.needsYou), [false, true])
    }

    func testTheBoardsIdleIsNotATaskAndItsStatesMapExplicitly() throws {
        let content = try board(sessions: [("lead", "idle", "idle"), ("dev", "working", " Idle "), ("qa", "working", "idle tests")])
        let rows = CrewRoster.rows(roles: ["lead", "dev", "qa"], writer: nil, terminals: [], board: content)
        XCTAssertEqual(rows.map(\.now), [nil, nil, "idle tests"], "Only the bare word is hidden")
        XCTAssertEqual(CrewRoster.declaredState("working"), .working)
        XCTAssertEqual(CrewRoster.declaredState("Blocked"), .blocked)
        XCTAssertEqual(CrewRoster.declaredState("idle"), .idle)
        XCTAssertEqual(CrewRoster.declaredState("waiting"), .idle, "Waiting on someone else is at rest, not other")
        XCTAssertEqual(CrewRoster.declaredState("sleeping"), .unknown)
    }

    func testARolesLiveStateFollowsTheEventsNotTheTerminalListPoll() throws {
        let polled = roleTerminal("t1", role: "dev", state: "working")
        let rows = CrewRoster.rows(roles: ["dev"], writer: nil, terminals: [polled],
                                   states: ["t1": .blocked], board: nil)
        XCTAssertEqual(rows[0].state, .blocked, "The session's agent state is newer than the poll")
        XCTAssertTrue(rows[0].needsYou)
        let silent = CrewRoster.rows(roles: ["dev"], writer: nil, terminals: [polled], states: ["t9": .blocked], board: nil)
        XCTAssertEqual(silent[0].state, .working, "Without an event state the terminal's own report stands")
        let shell = CrewRoster.rows(roles: ["dev"], writer: nil, terminals: [roleTerminal("t3", role: "dev", state: nil)],
                                    board: nil)
        XCTAssertTrue(shell[0].live)
        XCTAssertNil(shell[0].state)
        XCTAssertEqual(shell[0].spokenState, "unknown")
    }

    func testTheCrewTabSaysWhenTheBoardCantBeUsed() {
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(CrewBoardNotice.make(message: nil, state: .ready, lastRead: when, hasContent: true))
        XCTAssertNil(CrewBoardNotice.make(message: nil, state: nil, lastRead: nil, hasContent: false), "Still loading")
        XCTAssertNil(CrewBoardNotice.make(message: nil, state: .noManifest, lastRead: nil, hasContent: false),
                     "The roster says there's no crew itself")
        let unreadable = CrewBoardNotice.make(message: "Missing board response.", state: nil, lastRead: nil, hasContent: false)
        XCTAssertEqual(unreadable?.title, "Couldn’t read the crew board")
        XCTAssertEqual(unreadable?.detail, "Missing board response.")
        XCTAssertEqual(unreadable?.offersRetry, true)
        XCTAssertEqual(unreadable?.offersBoard, true)
        XCTAssertNil(unreadable?.lastRead)
        let stale = CrewBoardNotice.make(message: "Invalid board.", state: .ready, lastRead: when, hasContent: true)
        XCTAssertEqual(stale?.lastRead, when, "The rows stay, and the line says how old they are")
        XCTAssertTrue(CrewBoardNotice.lastReadLine(when).hasPrefix("Showing the last read from "))
        let calendar = Calendar(identifier: .gregorian)
        let sameDay = CrewBoardNotice.lastReadLine(when, now: when.addingTimeInterval(60), calendar: calendar)
        XCTAssertEqual(sameDay, "Showing the last read from " + when.formatted(date: .omitted, time: .shortened))
        let earlier = CrewBoardNotice.lastReadLine(when, now: when.addingTimeInterval(3 * 86_400), calendar: calendar)
        XCTAssertEqual(earlier, "Showing the last read from " + when.formatted(date: .abbreviated, time: .shortened),
                       "An earlier day says which")
        XCTAssertNotEqual(earlier, sameDay)
        let noContent = CrewBoardNotice.make(message: "x", state: .ready, lastRead: when, hasContent: false)
        XCTAssertNil(noContent?.lastRead, "Nothing is shown, so nothing to date")
        let missing = CrewBoardNotice.make(message: nil, state: .missing, lastRead: nil, hasContent: false)
        XCTAssertEqual(missing?.title, "Waiting for the crew board")
        XCTAssertEqual(missing?.offersRetry, false)
        XCTAssertEqual(CrewBoardNotice.make(message: nil, state: .wiki, lastRead: nil, hasContent: false)?.title,
                       "Waiting for the crew wiki board")
        let invalid = CrewBoardNotice.make(message: nil, state: .invalid, lastRead: nil, hasContent: false)
        XCTAssertEqual(invalid?.kind, .unreadable)
        XCTAssertEqual(invalid?.detail, "Invalid board.")
    }

    func testBoardTimesReadRelativeWithTheFullTimeInTheTooltip() throws {
        let locale = Locale(identifier: "en_US")
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let written = try XCTUnwrap(CrewBoardWords.parse("2026-12-02T11:45:00Z"))
        let later = CrewBoardWords.time("2026-12-02T11:45:00Z", now: written.addingTimeInterval(2 * 3600),
                                        locale: locale, timeZone: utc)
        XCTAssertEqual(later.text, "2 hours ago")
        let help = try XCTUnwrap(later.help)
        XCTAssertTrue(help.contains("2026") && help.contains("11:45"), help)
        XCTAssertEqual(CrewBoardWords.time("2026-12-02T11:45:00Z", now: written.addingTimeInterval(3 * 86_400),
                                           locale: locale, timeZone: utc).text, "3 days ago")
        let zoned = try XCTUnwrap(CrewBoardWords.parse("2026-12-02T13:45:00+02:00"))
        XCTAssertEqual(zoned, written, "An offset is honoured")
        XCTAssertNotNil(CrewBoardWords.parse("2026-12-02T11:45:00.250Z"), "Fractional seconds parse too")
        let local = CrewBoardWords.time("2026-12-02T13:45:00+02:00", now: written.addingTimeInterval(2 * 3600),
                                        locale: locale, timeZone: utc)
        let localHelp = try XCTUnwrap(local.help)
        XCTAssertTrue(localHelp.contains("11:45"), "The tooltip is in the local zone")
    }

    func testBoardTimesThatAreNotISOShowAsWritten() {
        for raw in ["yesterday around noon", "", "2026-12-02"] {
            let time = CrewBoardWords.time(raw)
            XCTAssertEqual(time, CrewBoardWords.Time(text: raw, help: nil), raw)
        }
    }

    func testTheUpdatedLineDropsTheWriterWhenThereIsNone() {
        let time = CrewBoardWords.Time(text: "2 hours ago", help: nil)
        XCTAssertEqual(CrewBoardWords.updatedLine(writer: "lead", at: time), "Updated by lead · 2 hours ago")
        XCTAssertEqual(CrewBoardWords.updatedLine(writer: nil, at: time), "Updated · 2 hours ago")
        XCTAssertEqual(CrewBoardWords.updatedLine(writer: "  ", at: time), "Updated · 2 hours ago")
    }

    func testAnEmptyBoardNamesTheWriterAndTheNextStep() {
        XCTAssertEqual(CrewBoardWords.emptyBoard(.missing, writer: "lead"),
                       "lead creates the board on its first update. Start the crew if it isn’t running.")
        XCTAssertEqual(CrewBoardWords.emptyBoard(.missing, writer: nil),
                       "The board writer creates the board on its first update. Start the crew if it isn’t running.")
        XCTAssertTrue(CrewBoardWords.emptyBoard(.wiki, writer: "lead")?.hasPrefix("Waiting for the crew wiki board.") == true)
        XCTAssertEqual(CrewBoardWords.emptyBoard(.noManifest, writer: nil),
                       "This Space has no crew manifest. Set up a crew from the Crew tab.")
        XCTAssertNil(CrewBoardWords.emptyBoard(.ready, writer: "lead"))
        XCTAssertNil(CrewBoardWords.emptyBoard(.invalid, writer: "lead"))
    }

    func testUrgentDecisionsLeadAndAnswersGoToTheBoardWriter() throws {
        let content = try board(sessions: [], urgent: ["Ship 0.4 today?", "  ", "Drop the Windows build?"])
        XCTAssertEqual(CrewRoster.decisions(content), ["Ship 0.4 today?", "Drop the Windows build?"])
        XCTAssertEqual(CrewRoster.decisions(nil), [])
        let terminals = [roleTerminal("t7", role: "dev", state: nil), roleTerminal("t9", role: "lead", state: "idle")]
        XCTAssertEqual(CrewRoster.writerAddress(writer: "lead", terminals: terminals), "t9")
        XCTAssertNil(CrewRoster.writerAddress(writer: "reviewer", terminals: terminals), "No terminal: the board opens")
        XCTAssertNil(CrewRoster.writerAddress(writer: nil, terminals: terminals))
    }

    func testTheCrewTabCountsPendingDecisions() {
        XCTAssertNil(PanelTab.agents(crewDecisions: 0)[1].count)
        XCTAssertEqual(PanelTab.agents(crewDecisions: 2)[1].displayTitle, "Crew (2)")
        XCTAssertNil(PanelTab.agents(crewDecisions: 2)[0].count)
    }

    func testAgentsTabsMoveDecisionBadgeToBoardAndFitTitlesAtDefaultSidebarWidth() {
        let tabs = PanelTab.agents(crewDecisions: 2, showBoard: true)
        XCTAssertEqual(tabs.map(\.id), ["agents", "crew", "board"])
        XCTAssertNil(tabs[0].count)
        XCTAssertNil(tabs[1].count)
        XCTAssertEqual(tabs[2].displayTitle, "Board (2)")

        let strip = PanelTabStrip(tabs: tabs, selection: .constant("board"), prefersTitles: true)
        XCTAssertNotNil(strip.titlePadding(in: 190))
        XCTAssertEqual(strip.visibleTabs(in: 190), tabs)
    }

    func testCrewBoardTabPolicyHandlesActiveStatesAndSpaceSwitchLoading() {
        XCTAssertFalse(CrewBoardTabPolicy.isActive(hasLiveTerminals: false, isStarting: false,
                                                   boardState: .noManifest, hasBoardError: false))
        XCTAssertFalse(CrewBoardTabPolicy.isActive(hasLiveTerminals: false, isStarting: false,
                                                   boardState: .missing, hasBoardError: false))
        XCTAssertTrue(CrewBoardTabPolicy.isActive(hasLiveTerminals: true, isStarting: false,
                                                  boardState: .missing, hasBoardError: false))
        XCTAssertTrue(CrewBoardTabPolicy.isActive(hasLiveTerminals: false, isStarting: true,
                                                  boardState: .missing, hasBoardError: false))
        XCTAssertTrue(CrewBoardTabPolicy.isActive(hasLiveTerminals: false, isStarting: false,
                                                  boardState: .ready, hasBoardError: false))
        XCTAssertTrue(CrewBoardTabPolicy.isActive(hasLiveTerminals: false, isStarting: false,
                                                  boardState: .wiki, hasBoardError: false))
        XCTAssertTrue(CrewBoardTabPolicy.isActive(hasLiveTerminals: false, isStarting: false,
                                                  boardState: .invalid, hasBoardError: true))

        // Keeps Board tab visible and selected during Space switch while loading.
        XCTAssertTrue(CrewBoardTabPolicy.showsBoardTab(selected: .board, boardAvailable: false, isLoadingBoard: true))
        XCTAssertEqual(CrewBoardTabPolicy.effectiveTab(selected: .board, crewApplies: true,
                                                       boardAvailable: false, isLoadingBoard: true), .board)

        // Falls back once loading finishes without an active crew.
        XCTAssertEqual(CrewBoardTabPolicy.effectiveTab(selected: .board, crewApplies: true,
                                                       boardAvailable: false, isLoadingBoard: false), .crew)
        XCTAssertEqual(CrewBoardTabPolicy.effectiveTab(selected: .board, crewApplies: false,
                                                       boardAvailable: true, isLoadingBoard: false), .agents)
        XCTAssertEqual(CrewBoardTabPolicy.fallbackAfterLoad(selected: .board, boardAvailable: false,
                                                            hasManifest: true), .crew)
        XCTAssertEqual(CrewBoardTabPolicy.fallbackAfterLoad(selected: .board, boardAvailable: false,
                                                            hasManifest: false), .agents)
        XCTAssertEqual(CrewBoardTabPolicy.fallbackAfterLoad(selected: .board, boardAvailable: true,
                                                            hasManifest: true), .board)
    }
}
