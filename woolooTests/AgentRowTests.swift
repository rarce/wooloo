import XCTest
@testable import wooloo

/// What an agent's row says, for how long, and in which group (`agent-rows`).
final class AgentRowTests: XCTestCase {
    private func agent(_ pane: String = "p", kind: String? = "claude", name: String = "claude", task: String? = nil, says: String? = nil,
                       state: AgentState = .working, label: String = "working", space: String = "s1", pinned: Bool = false) -> WoolooAgent {
        WoolooAgent(paneID: pane, spaceID: space, tabID: "t", kind: kind, name: name, detail: nil, task: task, says: says, state: state,
                    statusLabel: label, progress: 0, pinned: pinned)
    }

    // MARK: Words

    func testTheTaskLeadsAndTheProgramFollows() {
        let row = AgentRowText(agent(task: "Fix the parser"), tab: "build")
        XCTAssertEqual(row.title, "Fix the parser")
        XCTAssertNil(row.task)
        XCTAssertEqual(row.state, "Working")
        XCTAssertEqual(row.facts, ["claude", "build"])
    }

    func testAGivenNameLeadsItsTask() {
        let row = AgentRowText(agent(name: "reviewer", task: "Check the links"), space: "docs", tab: "reviewer")
        XCTAssertEqual(row.title, "reviewer")
        XCTAssertEqual(row.task, "Check the links")
        XCTAssertEqual(row.facts, ["claude", "docs"], "a tab named for its agent says nothing more")
        XCTAssertEqual(AgentRowText(agent(name: "lead")).facts, ["claude"])
    }

    func testWithoutATaskTheProgramIsTheTitleOnce() {
        let row = AgentRowText(agent(kind: "claude-code", name: "claude-code"), tab: "tab 2")
        XCTAssertEqual(row.title, "claude")
        XCTAssertEqual(row.facts, ["tab 2"])
        XCTAssertEqual(AgentRowText(agent(kind: nil, name: "zsh")).title, "zsh")
        XCTAssertEqual(AgentRowText(agent(task: "Fix the parser"), tab: "Fix the parser").facts, ["claude"],
                       "herdr-core names a tab for its agent's task")
    }

    func testOneWordPerStateAndTheBackendsOwnWhenItHasOne() {
        let words = [AgentState.working, .blocked, .error, .done, .idle, .unknown, .other("paused")].map { AgentRowText.word($0) }
        XCTAssertEqual(words, ["Working", "Needs you", "Error", "Done", "Idle", "Unknown", "Paused"])
        XCTAssertEqual(AgentRowText.word(.blocked, label: "blocked"), "Needs you")
        XCTAssertEqual(AgentRowText.word(.working, label: "compiling"), "compiling")
        XCTAssertEqual(AgentRowText.word(.idle, label: ""), "Idle")
    }

    func testAQuestionThatIsAlsoTheTaskShowsOnce() {
        XCTAssertEqual(AgentRowText(agent(task: "Fix it", says: "Run the tests?")).says, "Run the tests?")
        XCTAssertNil(AgentRowText(agent(task: "Fix it", says: "Fix it")).says)
        XCTAssertNil(AgentRowText(agent(says: "")).says)
    }

    // MARK: What the backends give

    func testAWaitingAgentOfTheTUIKeepsItsTaskApartFromItsQuestion() throws {
        func row(_ fields: String, asks: AgentQuestion? = nil) throws -> WoolooAgent {
            var agent = try JSONDecoder().decode(HerdrAgent.self, from: Data(#"{"pane_id":"p","agent":"claude",\#(fields)}"#.utf8))
            agent.question = asks
            return agent.woolooAgent
        }
        let asking = try row(#""agent_status":"blocked","title":"Run the tests?","terminal_title_stripped":"Fix the parser""#)
        XCTAssertEqual([asking.task, asking.says], ["Fix the parser", "Run the tests?"])
        let only = try row(#""agent_status":"blocked","title":"Run the tests?""#)
        XCTAssertEqual([only.task, only.says], [nil, "Run the tests?"])
        let titled = try row(#""agent_status":"blocked","terminal_title_stripped":"Fix the parser""#)
        XCTAssertEqual([titled.task, titled.says], ["Fix the parser", nil], "the program's title is its task, not a question")
        for noTask in ["Claude Code", "~/src/api", "me@host: ~/src"] {
            let idle = try row(#""agent_status":"idle","terminal_title_stripped":"\#(noTask)""#)
            XCTAssertNil(idle.task, noTask)
        }
        let working = try row(#""agent_status":"working","title":"Fix the parser""#)
        XCTAssertEqual([working.task, working.says], ["Fix the parser", nil])
        // wooloo read the question on the screen (`TUIQuestionWatch`): Herdr's words are still the task's.
        let read = try row(#""agent_status":"blocked","title":"Fix the parser""#, asks: AgentQuestion(kind: nil, text: "Which one?"))
        XCTAssertEqual([read.task, read.says], ["Fix the parser", "Which one?"])
        let unread = try row(#""agent_status":"blocked","title":"Fix the parser""#, asks: AgentQuestion(kind: "question", text: nil))
        XCTAssertEqual([unread.task, unread.says], ["Fix the parser", "Waiting for your answer"])
    }

    func testAnAgentOfTheCoreTakesItsTaskFromItsTitle() throws {
        let structure = CoreStructure(spaces: [.init(id: "s1", name: "api", folder: "/src", tabs: [.init(id: "a", name: nil, root: .terminal("t1"))])])
        func row(_ state: String, title: String?, msg: String?, kind: String? = nil) throws -> WoolooAgent {
            let terminal = CoreTerminal(address: "t1", argv: ["claude"], cwd: "/src",
                                        status: CoreStatus(state: state, app: "claude-code", msg: msg, title: nil, kind: kind), title: title)
            return try XCTUnwrap(CoreSessionBackend.snapshot(of: structure, terminals: [terminal], core: nil).agents.first).woolooAgent
        }
        let working = try row("working", title: "✳ Fix the parser", msg: "Editing Parser.swift")
        XCTAssertEqual([working.task, working.says], ["Fix the parser", nil], "the title says the task; the message, a step of it")
        XCTAssertEqual(try row("working", title: "~/src", msg: "Editing Parser.swift").task, "Editing Parser.swift")
        XCTAssertNil(try row("working", title: "~/src", msg: nil).task, "a folder is no task")
        let asking = try row("blocked", title: "✳ Fix the parser", msg: "Run the tests?")
        XCTAssertEqual([asking.task, asking.says], ["Fix the parser", "Run the tests?"])
        let permission = try row("blocked", title: nil, msg: nil, kind: "permission")
        XCTAssertEqual([permission.task, permission.says], [nil, "Waiting for permission"])
        let failed = try row("error", title: "✳ Fix the parser", msg: "Rate limited")
        XCTAssertEqual([failed.task, failed.says], ["Fix the parser", "Rate limited"])
    }

    // MARK: Time

    private let start = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    func testATimeShowsFromItsFirstMinute() {
        XCTAssertNil(AgentRowText.time(since: nil, now: start))
        XCTAssertNil(AgentRowText.time(since: start, now: at(0.9)))
        XCTAssertEqual(AgentRowText.time(since: start, now: at(4.5)), "4m")
        XCTAssertEqual(AgentRowText.time(since: start, now: at(125)), "2h")
    }

    func testOnlyAChangeThatWasSeenHasATime() {
        var times = AgentTimes()
        times.observe([("a", .working, 1)], at: at(0))
        XCTAssertNil(times.since("a", in: .working), "it was already working when the window opened")
        times.observe([("a", .working, 1), ("b", .working, 1)], at: at(1))
        XCTAssertNil(times.since("a", in: .working))
        XCTAssertEqual(times.since("b", in: .working), at(1), "a new agent")
        times.observe([("a", .blocked, 2), ("b", .working, 1)], at: at(5))
        XCTAssertEqual(times.since("a", in: .blocked), at(5))
        XCTAssertEqual(times.since("b", in: .working), at(1))
        XCTAssertNil(times.since("a", in: .working), "not the state that was seen")
        XCTAssertNil(times.since("gone", in: .idle))
    }

    func testAnAgentRestsSinceItFinishedAlsoOnceSeen() {
        var times = AgentTimes()
        times.observe([("a", .working, 1)], at: at(0))
        times.observe([("a", .done, 2)], at: at(3))
        times.observe([("a", .idle, 3)], at: at(9))
        XCTAssertEqual(times.since("a", in: .idle), at(3))
        XCTAssertEqual(times.since("a", in: .done), at(3), "the view may still call it finished")
        times.observe([("a", .done, 3)], at: at(10))
        XCTAssertEqual(times.since("a", in: .done), at(3), "marked as unread")
        times.observe([("a", .done, 5)], at: at(12))
        XCTAssertEqual(times.since("a", in: .done), at(12), "another turn, whose work was not seen")
    }

    func testWhatChangedWhileTheConnectionWasLostHasNoTime() {
        var times = AgentTimes()
        times.observe([], at: at(0))
        times.observe([("a", .working, 1), ("b", .blocked, 1)], at: at(1))
        times.interrupt()
        times.observe([("a", .working, 1), ("b", .done, 2), ("c", .idle, 1)], at: at(30))
        XCTAssertEqual(times.since("a", in: .working), at(1), "the same turn goes on")
        XCTAssertNil(times.since("b", in: .done))
        XCTAssertNil(times.since("c", in: .idle))
        times.observe([("a", .idle, 2), ("b", .done, 2)], at: at(31))
        XCTAssertEqual(times.since("a", in: .idle), at(31))
    }

    // MARK: Groups

    private func sections(_ agents: [WoolooAgent], reordered: Bool = false, one: Bool = false) -> [AgentListSection] {
        AgentListSection.sections(agents, isReordered: reordered, isOneSpace: one) { ($0.spaceID ?? "", "Space " + ($0.spaceID ?? "")) }
    }

    func testAGroupPerSpaceKeepsTheOrderOfTheList() {
        let list = [agent("a", space: "1"), agent("b", space: "1"), agent("c", space: "2")]
        let groups = sections(list)
        XCTAssertEqual(groups.map(\.title), ["Space 1", "Space 2"])
        XCTAssertEqual(groups.flatMap(\.agents).map(\.paneID), ["a", "b", "c"])
        XCTAssertFalse(groups.contains(where: \.namesSpace))
        XCTAssertEqual(sections([]), [])
    }

    func testPinnedAgentsHaveTheirOwnGroupAndNameTheirSpace() {
        let groups = sections([agent("p", space: "2", pinned: true), agent("a", space: "1"), agent("c", space: "2")])
        XCTAssertEqual(groups.map(\.title), ["Pinned", "Space 1", "Space 2"])
        XCTAssertEqual(groups.map(\.namesSpace), [true, false, false])
        XCTAssertEqual(Set(groups.map(\.id)).count, 3)
    }

    func testAListInAnotherOrderHasNoGroups() {
        let list = [agent("a", space: "1"), agent("c", space: "2"), agent("b", space: "1")]
        XCTAssertEqual(sections(list, reordered: true), [AgentListSection(id: "all", title: nil, namesSpace: true, agents: list)])
        XCTAssertEqual(sections(list, one: true).map(\.namesSpace), [false], "the line above says which Space")
        let apart = sections(list)
        XCTAssertEqual(apart.flatMap(\.agents), list, "no row moves to join its group")
        XCTAssertEqual(Set(apart.map(\.id)).count, 3)
    }
}
