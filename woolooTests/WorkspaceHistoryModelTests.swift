import XCTest
@testable import wooloo

/// The model of Explorer > History with reads that the tests answer.
@MainActor
final class WorkspaceHistoryModelTests: XCTestCase {
    /// Reads that wait until the test answers them, in order.
    private actor Reads {
        private(set) var requests: [(location: String, request: WorkspaceHistoryModel.Request)] = []
        private var waiting: [CheckedContinuation<Result<WorkspaceHistoryModel.Answer, Error>, Never>] = []

        func read(_ location: WorkspaceFileLocation, _ request: WorkspaceHistoryModel.Request) async -> Result<WorkspaceHistoryModel.Answer, Error> {
            requests.append((location.workspaceID, request))
            return await withCheckedContinuation { waiting.append($0) }
        }

        func answer(_ result: Result<WorkspaceHistoryModel.Answer, Error>) async {
            for _ in 0..<10_000 where waiting.isEmpty { await Task.yield() }
            guard !waiting.isEmpty else { return XCTFail("Nothing was read") }
            waiting.removeFirst().resume(returning: result)
        }
    }

    private let reads = Reads()
    private lazy var model = WorkspaceHistoryModel(read: { [reads] in await reads.read($0, $1) }, readPatches: { _, _ in nil })

    private func space(_ name: String) -> WorkspaceFileLocation {
        WorkspaceFileLocation(machine: nil, session: "test", workspaceID: name, workspaceLabel: name, root: "/" + name)
    }

    private func graph(_ signature: String, commits: Int = 3, limit: Int = 200) -> HistoryGraph {
        var reading = HistoryReading()
        reading.signature = signature
        reading.base = HistoryBase(name: "origin/main", branch: Data("main".utf8), isHead: false)
        reading.mainLimit = limit
        reading.workLimit = 200
        func commit(_ id: String, _ parent: String?, _ date: Int) -> HistoryCommit {
            HistoryCommit(id: id, shortHash: id, parents: parent.map { [$0] } ?? [], subject: id, author: "Ada",
                          date: Date(timeIntervalSince1970: Double(date)))
        }
        reading.main = (0..<commits).map { commit("m\($0)", "m\($0 + 1)", 1_000 - $0) }
        reading.work = [commit("t1", "m0", 2_000)]
        reading.branches = [HistoryBranch(name: Data("topic".utf8), head: "t1", hasUpstream: false)]
        reading.branchCount = 1
        return HistoryGraph(reading)
    }

    private func waitForReads(_ count: Int) async {
        for _ in 0..<10_000 { if await reads.requests.count >= count { return }; await Task.yield() }
        XCTFail("Nothing was read")
    }

    private func answer(_ graph: HistoryGraph?) async { await reads.answer(.success(.init(graph: graph))) }

    func testARefreshKeepsTheSelectionAndTheFolds() async throws {
        let first = model.refresh(at: space("a"))
        await answer(graph("1"))
        await first?.value
        let header = try XCTUnwrap(model.rows.first)
        model.selection = header.id
        model.fold(true)
        XCTAssertEqual(model.rows.first?.isFolded, true)
        XCTAssertFalse(model.rows.contains { $0.id == .commit("t1") })

        let second = model.refresh(at: space("a"))
        await answer(graph("2"))
        await second?.value
        XCTAssertEqual(model.rows.first?.isFolded, true)
        XCTAssertEqual(model.selection, header.id)
        let requests = await reads.requests
        XCTAssertEqual(requests.map(\.request.signature), [nil, "1"])

        // Nothing changed: the graph stays.
        let third = model.refresh(at: space("a"))
        await answer(nil)
        await third?.value
        XCTAssertEqual(model.graph?.reading.signature, "2")
    }

    func testRefreshesDuringAReadShareTheNextOne() async {
        let worker = model.refresh(at: space("a"))
        await waitForReads(1)
        for _ in 0..<5 { model.refresh(at: space("a")) }
        await answer(graph("1"))
        await answer(graph("2"))
        await worker?.value
        let requests = await reads.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(model.graph?.reading.signature, "2")
    }

    func testALateAnswerOfAnotherSpaceIsDropped() async {
        let old = model.refresh(at: space("a"))
        await waitForReads(1)
        let new = model.refresh(at: space("b"))
        XCTAssertNil(model.graph)
        await answer(graph("of a"))
        await old?.value
        XCTAssertNil(model.graph)
        await answer(graph("of b"))
        await new?.value
        XCTAssertEqual(model.graph?.reading.signature, "of b")
        model.refresh(at: nil)
        XCTAssertNil(model.graph)
        XCTAssertEqual(model.rows, [])
    }

    func testAFailureKeepsTheGraph() async {
        let first = model.refresh(at: space("a"))
        await answer(graph("1"))
        await first?.value
        let second = model.refresh(at: space("a"))
        await reads.answer(.failure(WorkspaceFileError.message("The line is down")))
        await second?.value
        XCTAssertEqual(model.error, "The line is down")
        XCTAssertEqual(model.graph?.reading.signature, "1")
        let third = model.refresh(at: space("a"))
        await answer(nil)
        await third?.value
        XCTAssertNil(model.error)
    }

    /// A page is another question, so an equal signature must not answer "nothing changed".
    func testAFurtherPageIsReadWholeAndKeptByRefreshes() async {
        let first = model.refresh(at: space("a"))
        await answer(graph("1", commits: 200))
        await first?.value
        let more = model.showMore()
        XCTAssertTrue(model.isLoadingMore)
        XCTAssertNil(model.showMore())
        await answer(graph("1", commits: 400, limit: 400))
        await more?.value
        XCTAssertFalse(model.isLoadingMore)
        let last = model.refresh(at: space("a"))
        await answer(nil)
        await last?.value
        let requests = await reads.requests
        XCTAssertEqual(requests.map(\.request), [.init(signature: nil, limit: 200), .init(signature: nil, limit: 400),
                                                 .init(signature: "1", limit: 400)])
    }

    func testAPageThatFailsCanBeAskedForAgain() async {
        let first = model.refresh(at: space("a"))
        await answer(graph("1", commits: 200))
        await first?.value
        let more = model.showMore()
        await reads.answer(.failure(WorkspaceFileError.message("The line is down")))
        await more?.value
        XCTAssertFalse(model.isLoadingMore)
        XCTAssertNotNil(model.showMore())
        await answer(graph("1", commits: 400, limit: 400))
    }

    func testASelectionThatIsGoneIsCleared() async {
        let first = model.refresh(at: space("a"))
        await answer(graph("1"))
        await first?.value
        model.selection = .commit("m2")
        let second = model.refresh(at: space("a"))
        await answer(graph("2", commits: 1))
        await second?.value
        XCTAssertNil(model.selection)
    }

    /// The mark comes after the graph, folds the branch and stays while a further commit is looked at.
    func testAMergedBranchFoldsOnceItsPatchIsFound() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        try sandbox.repository("repo")
        try sandbox.sh("""
            git switch -q -c topic && echo two > b.txt && git add . && git commit -qm Topic
            git switch -q main && git merge -q --squash topic >/dev/null && git commit -qm 'Topic (#12)'
            """, in: "repo")
        let model = WorkspaceHistoryModel()
        await model.refresh(at: sandbox.location("repo"))?.value
        let header = HistoryRowID.group(HistoryGraph.branchID(Data("topic".utf8)))
        await model.merging?.value
        XCTAssertEqual(model.merged.values.map(\.number), [12])
        XCTAssertEqual(model.rows.first { $0.id == header }?.isFolded, true)

        try sandbox.sh("git commit -q --allow-empty -m More", in: "repo")
        await model.refresh(at: sandbox.location("repo"))?.value
        await model.merging?.value
        XCTAssertEqual(model.merged.values.map(\.number), [12])
        let row = try XCTUnwrap(model.rows.first { $0.id == header })
        model.toggle(row)
        XCTAssertEqual(model.rows.first { $0.id == header }?.isFolded, false)
    }

    func testWithoutPatchesThereIsNoMark() async {
        let first = model.refresh(at: space("a"))
        await answer(graph("1"))
        await first?.value
        await model.merging?.value
        XCTAssertEqual(model.merged, [:])
        XCTAssertNil(model.error)
    }

    /// The state of an agent changes without another read, whichever way its folder is spelled.
    func testTheAgentsOfTheWorktreesFollowTheSession() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        try sandbox.repository("repo")
        try sandbox.sh("git worktree add -q -b topic ../topic && ln -s ../topic link && mkdir ../topic/src", in: "repo")
        let model = WorkspaceHistoryModel()
        await model.show([.init(cwd: sandbox.path("repo/link/src/"), agent: "dev", agentStatus: "working")])?.value
        await model.refresh(at: sandbox.location("repo"))?.value
        XCTAssertEqual(model.agents, [sandbox.path("topic"): HistoryAgent(name: "dev", state: .working)])
        await model.show([.init(cwd: sandbox.path("repo/link/src/"), agent: "dev", agentStatus: "blocked")])?.value
        XCTAssertEqual(model.agents, [sandbox.path("topic"): HistoryAgent(name: "dev", state: .blocked)])
        await model.show([])?.value
        XCTAssertEqual(model.agents, [:])
    }

    /// The base of the crew goes first, as in Review.
    func testTheReadUsesTheCrewsBase() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        try sandbox.repository("repo")
        try sandbox.sh("git update-ref refs/remotes/origin/develop HEAD && git update-ref refs/remotes/origin/main HEAD", in: "repo")
        let model = WorkspaceHistoryModel()
        await model.refresh(at: sandbox.location("repo"))?.value
        XCTAssertEqual(model.graph?.reading.base?.name, "main")
        try sandbox.write([".herdr/crew.toml": """
            version = 1
            [workspace]
            label = "p"
            [board]
            tab = "p-status"
            writer = "p-lead"
            [worktrees]
            dir = ".worktrees"
            base = "origin/develop"
            [[roles]]
            name = "p-lead"
            prompt = "You are {{NAME}}."
            [[roles]]
            name = "p-dev"
            prompt = "You are {{NAME}}."
            worktree = true
            """], in: "repo")
        XCTAssertEqual(HistoryCrew.read(at: sandbox.location("repo")).roles[sandbox.path("repo/.worktrees/p-dev")], "p-dev")
        await model.refresh(at: sandbox.location("repo"))?.value
        XCTAssertNil(model.error)
        XCTAssertEqual(model.graph?.reading.base?.name, "origin/develop")
        XCTAssertFalse(model.rows.isEmpty)
    }
}
