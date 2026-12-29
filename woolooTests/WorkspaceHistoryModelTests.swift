import XCTest
@testable import wooloo

/// The model of Explorer > History with reads that the tests answer.
@MainActor
final class WorkspaceHistoryModelTests: XCTestCase {
    /// Reads that wait until the test answers them, in order.
    @MainActor
    private final class Reads {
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
        for _ in 0..<10_000 { if reads.requests.count >= count { return }; await Task.yield() }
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
        let requests = reads.requests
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
        let requests = reads.requests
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
        let requests = reads.requests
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

    /// The mark comes after the graph, folds the branch and stays when the base moves on.
    func testABranchThatLandedFoldsOnceItsPatchIsFound() async throws {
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
        await model.searching?.value
        XCTAssertEqual(model.landed.values.map(\.name), ["#12"])
        XCTAssertEqual(model.rows.first { $0.id == header }?.isFolded, true)

        try sandbox.sh("git commit -q --allow-empty -m More", in: "repo")
        await model.refresh(at: sandbox.location("repo"))?.value
        await model.searching?.value
        XCTAssertEqual(model.landed.values.map(\.name), ["#12"])
        let row = try XCTUnwrap(model.rows.first { $0.id == header })
        model.toggle(row)
        XCTAssertEqual(model.rows.first { $0.id == header }?.isFolded, false)
    }

    /// Answers about branches that landed that wait until the test gives them. `topic` is the squash `m1`.
    @MainActor
    private final class Patches {
        private(set) var questions: [HistoryLanded.Question] = []
        private var waiting: [CheckedContinuation<HistoryPatches?, Never>] = []

        func read(_ question: HistoryLanded.Question) async -> HistoryPatches? {
            questions.append(question)
            return await withCheckedContinuation { waiting.append($0) }
        }

        /// Answers the question that waits, or gives none.
        func answer(fails: Bool = false) async {
            for _ in 0..<10_000 where waiting.isEmpty { await Task.yield() }
            guard !waiting.isEmpty, let question = questions.last else { return XCTFail("Nothing was asked") }
            var patches = HistoryPatches()
            for commit in question.commits { patches.commits[commit.id] = commit.id == "m1" ? .id("same") : HistoryPatches.Patch.none }
            for branch in question.branches.map(\.branch) {
                patches.starts[branch] = "m2"
                patches.spans[.init(start: "m2", tip: branch.tip)] = .id("same")
            }
            for pair in question.pairs { patches.pairs[pair] = .yes }
            waiting.removeFirst().resume(returning: fails ? nil : patches)
        }
    }

    /// `m1` is the squash of `topic`, which left from `m2`; `extra` commits came after it.
    /// `read` is how much of the base was read, `tip` one of `t1`, `t2` and `t3`, and `lower` a branch at `t1`.
    private func squashed(extra: Int = 0, read: Int = 200, tip: String = "t2", squash: String = "m1", lower: Bool = false) -> HistoryGraph {
        func commit(_ id: String, _ parent: String?, _ date: Int) -> HistoryCommit {
            HistoryCommit(id: id, shortHash: id, parents: parent.map { [$0] } ?? [], subject: id, author: "Ada", date: Date(timeIntervalSince1970: Double(date)))
        }
        var reading = HistoryReading()
        reading.signature = "\(extra) \(read) \(tip) \(squash) \(lower)"
        reading.base = HistoryBase(name: "origin/main", branch: Data("main".utf8), isHead: false)
        reading.mainLimit = 200
        reading.main = (0..<extra).map { commit("n\(extra - $0)", $0 == extra - 1 ? squash : "n\(extra - $0 - 1)", 2_000 - $0) }
            + [commit(squash, "m2", 1_000), commit("m2", nil, 900)]
        reading.main = Array(reading.main.prefix(read))
        reading.work = (tip == "t3" ? [commit("t3", "t2", 1_100)] : []) + (tip == "t1" ? [] : [commit("t2", "t1", 960)])
            + [commit("t1", "m2", 950)]
        reading.branches = [HistoryBranch(name: Data("topic".utf8), head: tip, hasUpstream: false)]
            + (lower ? [HistoryBranch(name: Data("lower".utf8), head: "t1", hasUpstream: false)] : [])
        reading.branchCount = reading.branches.count
        return HistoryGraph(reading)
    }

    private let topic = HistoryRowID.group(HistoryGraph.branchID(Data("topic".utf8)))
    private func isFolded(_ model: WorkspaceHistoryModel) -> Bool? { model.rows.first { $0.id == topic }?.isFolded }

    private func show(_ graph: HistoryGraph, in model: WorkspaceHistoryModel) async {
        let refresh = model.refresh(at: space("a"))
        await answer(graph)
        await refresh?.value
    }

    private func landedModel(_ patches: Patches) async -> WorkspaceHistoryModel {
        let model = WorkspaceHistoryModel(read: { [reads] in await reads.read($0, $1) }, readPatches: { await patches.read($1) })
        await show(squashed(), in: model)
        await patches.answer()
        await patches.answer()
        await model.searching?.value
        XCTAssertEqual(model.landed.count, 1)
        XCTAssertEqual(isFolded(model), true)
        return model
    }

    /// Nothing is asked about it again, also when the commit is further down than what is read of the base.
    func testAMarkStaysWhileTheBaseMovesOn() async {
        let patches = Patches()
        let model = await landedModel(patches)
        await show(squashed(extra: 1), in: model)
        await show(squashed(extra: 3, read: 3), in: model)
        XCTAssertFalse(model.graph?.reading.main.contains { $0.id == "m1" } ?? true)
        XCTAssertEqual(model.landed.values.map(\.commit), ["m1"])
        XCTAssertEqual(isFolded(model), true)
        XCTAssertNil(model.searching)
        XCTAssertEqual(patches.questions.count, 2)
    }

    func testAMarkGoesWhenTheBranchMoves() async {
        for tip in ["t3", "t1"] {
            let patches = Patches()
            let model = await landedModel(patches)
            await show(squashed(tip: tip), in: model)
            XCTAssertEqual(model.landed, [:], tip)
            XCTAssertEqual(isFolded(model), false, tip)
        }
    }

    /// The base was rewritten.
    func testAMarkGoesWhenItsCommitLeavesTheBase() async {
        let patches = Patches()
        let model = await landedModel(patches)
        await show(squashed(squash: "x1"), in: model)
        XCTAssertEqual(model.landed, [:])
        XCTAssertEqual(isFolded(model), false)
    }

    private func toggle(_ model: WorkspaceHistoryModel) throws {
        model.toggle(try XCTUnwrap(model.rows.first { $0.id == topic }))
    }

    /// Also when someone opened it and folded it again: the new commits must be seen.
    func testABranchFoldedByHandOpensWhenItsMarkGoes() async throws {
        for next in [squashed(tip: "t3"), squashed(squash: "x1")] {
            let patches = Patches()
            let model = await landedModel(patches)
            try toggle(model)
            try toggle(model)
            await show(squashed(extra: 1), in: model)
            XCTAssertEqual(isFolded(model), true, "It still has its mark")
            await show(next, in: model)
            XCTAssertEqual(model.landed, [:])
            XCTAssertEqual(isFolded(model), false)
        }
    }

    func testABranchThatNeverLandedStaysFoldedByHand() async throws {
        let model = WorkspaceHistoryModel(read: { [reads] in await reads.read($0, $1) }, readPatches: { _, _ in nil })
        await show(squashed(), in: model)
        try toggle(model)
        await show(squashed(tip: "t3"), in: model)
        XCTAssertEqual(isFolded(model), true)
    }

    /// Without the branch below it, its commits are more than those that landed.
    func testABranchThatShowsMoreCommitsIsLookedAtAgain() async throws {
        let patches = Patches()
        let model = WorkspaceHistoryModel(read: { [reads] in await reads.read($0, $1) }, readPatches: { await patches.read($1) })
        await show(squashed(lower: true), in: model)
        await patches.answer()
        await patches.answer()
        await model.searching?.value
        let topic = HistoryGraph.branchID(Data("topic".utf8))
        XCTAssertNotNil(model.landed[topic])
        await show(squashed(), in: model)
        XCTAssertNil(model.landed[topic])
        await waitForQuestion(3, patches)
        await patches.answer()
        await model.searching?.value
    }

    func testAMarkDoesNotFoldTheSelection() async {
        let patches = Patches()
        let model = WorkspaceHistoryModel(read: { [reads] in await reads.read($0, $1) }, readPatches: { await patches.read($1) })
        await show(squashed(), in: model)
        model.selection = .commit("t1")
        await patches.answer()
        await patches.answer()
        await model.searching?.value
        XCTAssertEqual(model.landed.count, 1)
        XCTAssertEqual(isFolded(model), false)
        XCTAssertEqual(model.selection, .commit("t1"))
    }

    /// On a busy repository over a slow line a new graph comes before each answer.
    func testTheSearchGoesOnWhenNewGraphsCome() async {
        let patches = Patches()
        let model = WorkspaceHistoryModel(read: { [reads] in await reads.read($0, $1) }, readPatches: { await patches.read($1) })
        await show(squashed(), in: model)
        await waitForQuestion(1, patches)
        await show(squashed(extra: 1), in: model)
        await patches.answer()
        await waitForQuestion(2, patches)
        XCTAssertEqual(patches.questions.last?.commits.map(\.id), ["n1"], "What the first answer said is not asked again")
        await patches.answer()
        await patches.answer()
        await model.searching?.value
        XCTAssertEqual(isFolded(model), true)
        XCTAssertEqual(patches.questions.count, 3)
    }

    private func waitForQuestion(_ count: Int, _ patches: Patches) async {
        for _ in 0..<10_000 { if patches.questions.count >= count { return }; await Task.yield() }
        XCTFail("Nothing was asked")
    }

    func testWithoutPatchesThereIsNoMark() async {
        let first = model.refresh(at: space("a"))
        await answer(graph("1"))
        await first?.value
        await model.searching?.value
        XCTAssertEqual(model.landed, [:])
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
