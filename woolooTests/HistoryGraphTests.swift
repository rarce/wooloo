import XCTest
@testable import wooloo

/// The graph of Explorer > History: which branch owns each commit, where it leaves the base, and the lines of each row.
/// The rows are compared as drawings: `│` is a line that goes through, `●` a commit, `○` one that is not pushed, `◆` the
/// header of a folded branch or of one without commits, and `╯0` a line that ends in lane 0.
final class HistoryGraphTests: XCTestCase {
    // MARK: A small repository

    /// Commits by name, each newer than the ones before it, read as `WorkspaceFiles.history` reads them.
    private struct Repository {
        var parents: [String: [String]] = [:]
        var order: [String] = []
        var titles: [String: String] = [:]
        var unpushed: Set<String> = []
        var worktrees: [(path: String, head: String, branch: String?)] = []
        var branches: [(name: String, head: String)] = []
        var base = "origin/main"
        var baseHead = ""
        var upstreams: Set<String> = []

        /// "m3 m2 m1" adds m1, m2 and m3, each on the one before; `on` is the parent of the last.
        mutating func add(_ names: String, on parent: String? = nil, merging merged: [String: String] = [:]) {
            var parent = parent
            for name in names.split(separator: " ").map(String.init).reversed() {
                parents[name] = [parent, merged[name]].compactMap { $0 }
                order.append(name)
                parent = name
            }
        }

        private func date(_ name: String) -> Date { Date(timeIntervalSince1970: Double(order.firstIndex(of: name)! * 60)) }

        private func commit(_ name: String) -> HistoryCommit {
            HistoryCommit(id: name, shortHash: name, parents: parents[name]!, subject: titles[name] ?? name, author: "Ada", date: date(name))
        }

        func reading(limit: Int = 200, workLimit: Int = 200) -> HistoryReading {
            var reading = HistoryReading()
            reading.base = HistoryBase(name: base, branch: Data("main".utf8), isHead: false)
            reading.mainLimit = limit
            var next: String? = baseHead
            while let name = next, reading.main.count < limit { reading.main.append(commit(name)); next = parents[name]!.first }
            var inBase: Set<String> = [], pending = [baseHead]
            while let name = pending.popLast() {
                if inBase.insert(name).inserted { pending += parents[name]! }
            }
            let tips = worktrees.map(\.head) + branches.map(\.head)
            var work: Set<String> = []
            for tip in tips {
                var next: String? = tip, count = 0
                while let name = next, !inBase.contains(name) {
                    if count == workLimit { reading.cuts.insert(name); break }
                    work.insert(name)
                    count += 1
                    next = parents[name]!.first
                }
            }
            let shown = work.sorted { date($0) > date($1) }
            reading.work = shown.map(commit)
            for name in shown { if let parent = parents[name]!.first, !work.contains(parent), !reading.cuts.contains(parent) { reading.dates[parent] = date(parent) } }
            for tip in tips { reading.dates[tip] = date(tip) }
            reading.worktrees = worktrees.map { HistoryWorktree(path: $0.path, head: $0.head, branch: $0.branch.map { Data($0.utf8) }) }
            reading.checkout = "/repo"
            let open = branches.filter { !inBase.contains($0.head) }.sorted { date($0.head) > date($1.head) }
            reading.branches = open.map { HistoryBranch(name: Data($0.name.utf8), head: $0.head, hasUpstream: upstreams.contains($0.name)) }
            reading.branchCount = open.count
            reading.unpushed = unpushed
            return reading
        }

        func rows(limit: Int = 200, workLimit: Int = 200, folds: HistoryFolds = .init(), landed: [Data: HistoryLanding] = [:]) -> [HistoryRow] {
            HistoryGraph(reading(limit: limit, workLimit: workLimit)).rows(folds: folds, landed: landed)
        }
    }

    private func draw(_ rows: [HistoryRow]) -> String {
        rows.map { row in
            var mark = "◆", text: String
            switch row.content {
            case .base: text = "= base"
            case .group(let group, let isFolded):
                text = "> " + group.name + (group.behind.map { " -\($0)" } ?? "") + (group.stackedOn.map { " on \($0)" } ?? "")
                    + (isFolded ? " folded" : "")
            case .commit(let commit, let group):
                mark = group != nil && commit.author == "unpushed" ? "○" : "●"
                text = commit.subject
            case .run(let count, let isOpen): (mark, text) = ("┊", "\(count) commits" + (isOpen ? " open" : ""))
            case .cut: (mark, text) = ("┊", "older commits")
            case .more: (mark, text) = ("┊", "more")
            case .older(let count): text = count.map { "older than \($0)" } ?? "no common history"
            case .branches(let count): text = "\(count) more branches"
            }
            let lanes = (0..<row.lanes.width).map { lane -> String in
                if lane == row.lanes.lane { return mark }
                return row.lanes.through.contains(lane) ? "│" : " "
            }.joined()
            return lanes + (row.lanes.joins.map { "╯\($0)" } ?? "") + " " + text
        }.joined(separator: "\n")
    }

    private func assertDraws(_ rows: [HistoryRow], _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let drawn = draw(rows)
        XCTAssertEqual(drawn, expected, "\n" + drawn + "\n", file: file, line: line)
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "Every row needs an id of its own", file: file, line: line)
    }

    private func base(_ commits: String = "m3 m2 m1") -> Repository {
        var repo = Repository()
        repo.add(commits)
        repo.baseHead = commits.split(separator: " ").map(String.init)[0]
        repo.worktrees = [("/repo", repo.baseHead, "main")]
        return repo
    }

    private func id(_ branch: String) -> Data { HistoryGraph.branchID(Data(branch.utf8)) }

    // MARK: Lanes

    func testWithoutOtherWorkItIsTheListWithOneLine() {
        assertDraws(base().rows(), """
              = base
            ● m3
            ● m2
            ● m1
            """)
    }

    func testABranchSitsAboveTheCommitItLeft() {
        var repo = base()
        repo.add("a2 a1", on: "m2")
        repo.worktrees.append(("/work/a", "a2", "topic"))
        assertDraws(repo.rows(), """
              = base
            ● m3
            │ > topic -1
            │● a2
            │●╯0 a1
            ● m2
            ● m1
            """)
    }

    /// However many there are, they share the second lane.
    func testIndependentBranchesNeverNeedAThirdLane() {
        var repo = base("m4 m3 m2 m1")
        for (name, fork) in [("a", "m4"), ("b", "m4"), ("c", "m4"), ("d", "m2"), ("e", "m2")] {
            repo.add("\(name)2 \(name)1", on: fork)
            repo.branches.append((name, name + "2"))
        }
        let rows = repo.rows()
        assertDraws(rows, """
              > c -0
             ● c2
             ●╯0 c1
            │ > b -0
            │● b2
            │●╯0 b1
            │ > a -0
            │● a2
            │●╯0 a1
            │ = base
            ● m4
            ● m3
            │ > e -2
            │● e2
            │●╯0 e1
            │ > d -2
            │● d2
            │●╯0 d1
            ● m2
            ● m1
            """)
        XCTAssertEqual(rows.map(\.lanes.width).max(), 2)
    }

    /// A branch on the tip of another goes on in its lane; one on an older commit of it takes the third.
    func testAStackedBranchLeavesFromTheOther() {
        var repo = base()
        repo.add("a3 a2 a1", on: "m3")
        repo.add("b1", on: "a3")
        repo.add("c1", on: "a1")
        // Both a and c reach a1. The one in a worktree goes before.
        repo.worktrees.append(("/work/a", "a3", "a"))
        repo.branches = [("a", "a3"), ("b", "b1"), ("c", "c1")]
        assertDraws(repo.rows(), """
              > b on a
             ● b1
             │ > a -0
             ● a3
             ● a2
             │ > c on a
             │●╯1 c1
             ●╯0 a1
            │ = base
            ● m3
            ● m2
            ● m1
            """)
    }

    /// The accent follows the Space's own branch down to where it leaves the base, past the rows of others.
    func testTheLineOfTheSpacesBranchIsKnownInEveryRow() {
        var repo = base()
        repo.add("a2 a1", on: "m2")
        repo.add("b1", on: "a1")
        repo.worktrees = [("/repo", "a2", "a")]
        repo.branches = [("b", "b1")]
        let rows = repo.rows()
        assertDraws(rows, """
              = base
            ● m3
            │ > a -1
            │● a2
            ││ > b on a
            ││●╯1 b1
            │●╯0 a1
            ● m2
            ● m1
            """)
        XCTAssertEqual(rows.map(\.lanes.current), [nil, nil, nil, nil, 1, 1, 1, nil, nil])
    }

    func testMoreThanFourLanesAreAllKept() {
        var repo = base("m1")
        var last = "m1"
        // Each branch leaves from the older commit of the one before, so all their lines are open at once.
        for name in ["a", "b", "c", "d", "e"] {
            repo.add("\(name)2 \(name)1", on: last)
            repo.worktrees.append(("/work/" + name, name + "2", name))
            last = name + "1"
        }
        let rows = repo.rows()
        XCTAssertEqual(rows.map(\.lanes.width).max(), 6)
        assertEveryLineArrives(rows)
    }

    func testAMergeOfTheBaseIsOneRowAndMovesTheForkUp() {
        var repo = base("m4 m3 m2 m1")
        repo.add("a3 a2 a1", on: "m1", merging: ["a2": "m3"])
        repo.branches = [("a", "a3")]
        assertDraws(repo.rows(), """
              = base
            ● m4
            │ > a -1
            │● a3
            │● a2
            │●╯0 a1
            ● m3
            ● m2
            ● m1
            """)
    }

    func testADetachedHeadIsAGroupOfItsOwnUnlessABranchHasItsCommits() {
        var repo = base()
        repo.add("d1", on: "m3")
        repo.add("a2 a1", on: "m2")
        repo.worktrees += [("/work/alone", "d1", nil), ("/work/review", "a1", nil), ("/work/tip", "a2", nil)]
        repo.branches = [("a", "a2")]
        assertDraws(repo.rows(), """
              > alone (detached) -0
             ●╯0 d1
            │ = base
            ● m3
            │◆ > tip (detached) on a
            ││ > a -1
            │● a2
            ││◆╯1 > review (detached) on a
            │●╯0 a1
            ● m2
            ● m1
            """)
    }

    func testUnrelatedHistoriesAreApart() {
        var repo = base()
        repo.add("x2 x1")
        repo.branches = [("pages", "x2")]
        assertDraws(repo.rows(), """
              = base
            ● m3
            ● m2
            ● m1
              no common history
              > pages
             ● x2
             ● x1
            """)
    }

    // MARK: Which branches

    /// A checkout without commits yet is where an agent starts; its header shows where.
    func testAWorktreeWithoutCommitsHasAHeader() {
        var repo = base()
        repo.worktrees.append(("/work/new", "m2", "new"))
        assertDraws(repo.rows(), """
              = base
            ● m3
            │◆╯0 > new -1
            ● m2
            ● m1
            """)
    }

    func testALocalBaseWithCommitsOfItsOwnIsOneMoreBranch() {
        var repo = base()
        repo.add("l2 l1", on: "m3")
        repo.worktrees = [("/repo", "l2", "main")]
        repo.branches = [("main", "l2")]
        repo.unpushed = ["l2", "l1"]
        repo.upstreams = ["main"]
        let graph = HistoryGraph(repo.reading())
        XCTAssertEqual(graph.groups.map(\.name), ["main"])
        XCTAssertEqual(graph.current?.unpushed, 2)
        XCTAssertEqual(graph.current?.isUnpublished, false)
    }

    func testTheSpacesOwnBranchGoesFirstThenTheMostRecent() {
        var repo = base()
        for name in ["old", "own", "new"] { repo.add(name, on: "m3") }
        repo.branches = [("a", "old"), ("c", "new")]
        repo.worktrees = [("/work/x", "m3", "x"), ("/repo", "own", "b")]
        XCTAssertEqual(repo.rows().compactMap { row -> String? in
            guard case .group(let group, _) = row.content else { return nil }
            return group.name
        }, ["b", "c", "a", "x"])
    }

    func testBranchesBeyondTheLimitAreCounted() {
        var repo = base()
        for index in 0..<33 {
            repo.add("c\(index)", on: "m3")
            repo.branches.append(("b\(index)", "c\(index)"))
        }
        let rows = repo.rows()
        XCTAssertEqual(rows.last?.content, .branches(3))
        XCTAssertEqual(HistoryGraph(repo.reading()).groups.count, 30)
    }

    /// A worktree where nothing was done yet doesn't take the place of a branch with work, unless it is the Space's own.
    func testWorktreesWithoutWorkGiveWay() {
        var repo = base()
        repo.worktrees = [("/repo", "m3", "own")] + (0..<32).map { ("/w\($0)", "m2", "w\($0)") }
        repo.add("a", on: "m3")
        repo.branches = [("a", "a")]
        let graph = HistoryGraph(repo.reading())
        XCTAssertEqual(graph.groups.count, 30)
        XCTAssertEqual(graph.groups.first?.name, "own")
        XCTAssertEqual(graph.groups.last?.name, "a")
        XCTAssertEqual(graph.hiddenBranches, 4)
    }

    /// Names that Swift would call equal are two branches to Git.
    func testBranchesAreToldApartByTheirBytes() {
        var repo = base()
        repo.add("a", on: "m3")
        repo.add("b", on: "m3")
        repo.branches = [("caf\u{E9}", "a"), ("cafe\u{301}", "b")]
        let rows = repo.rows()
        XCTAssertEqual(HistoryGraph(repo.reading()).groups.count, 2)
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
    }

    func testARepositoryWithoutABaseIsAPlainList() {
        var reading = base().reading()
        reading.base = HistoryBase(name: "trunk", branch: Data("trunk".utf8), isHead: true)
        assertDraws(HistoryGraph(reading).rows(), "  = base\n● m3\n● m2\n● m1")
        XCTAssertEqual(HistoryGraph(HistoryReading()).rows(), [])
    }

    // MARK: Folds

    func testCommitsBetweenForksFoldIntoOneRow() {
        var repo = base("m9 m8 m7 m6 m5 m4 m3 m2 m1")
        repo.add("a", on: "m8")
        repo.add("b", on: "m3")
        repo.branches = [("a", "a"), ("b", "b")]
        assertDraws(repo.rows(), """
              = base
            ● m9
            │ > a -1
            │●╯0 a
            ● m8
            ┊ 4 commits
            │ > b -6
            │●╯0 b
            ● m3
            ● m2
            ● m1
            """)
        assertDraws(repo.rows(folds: HistoryFolds(runs: ["m3"])), """
              = base
            ● m9
            │ > a -1
            │●╯0 a
            ● m8
            │ 4 commits open
            ● m7
            ● m6
            ● m5
            ● m4
            │ > b -6
            │●╯0 b
            ● m3
            ● m2
            ● m1
            """)
    }

    func testABranchThatLandedIsFoldedAndKeepsWhatIsStackedOnIt() {
        var repo = base()
        repo.add("a2 a1", on: "m2")
        repo.add("b1", on: "a2")
        repo.add("c1", on: "a1")
        repo.worktrees.append(("/work/a", "a2", "a"))
        repo.branches = [("a", "a2"), ("b", "b1"), ("c", "c1")]
        let landed = [id("a"): HistoryLanding(repo.reading().main[0])]
        assertDraws(repo.rows(landed: landed), """
              = base
            ● m3
            │ > b on a
            │● b1
            ││ > c on a
            ││●╯1 c1
            │◆╯0 > a -1 folded
            ● m2
            ● m1
            """)
        // Opened by hand it stays open.
        let opened = repo.rows(folds: HistoryFolds(groups: [id("a"): false]), landed: landed)
        XCTAssertTrue(opened.contains { $0.id == .commit("a1") })
    }

    // MARK: Forks that are not on the line

    /// The branch left from a commit that a merge brought into the base: it goes where the merge is.
    func testAForkInsideAMergeOfTheBase() {
        var repo = Repository()
        repo.add("m1")
        repo.add("f2 f1", on: "m1")
        repo.add("m3 m2", on: "m1", merging: ["m2": "f2"])
        repo.baseHead = "m3"
        repo.add("a1", on: "f2")
        repo.add("b1", on: "f1")
        repo.branches = [("a", "a1"), ("b", "b1")]
        // f2 is the merged tip; f1 has only its date, which is before the merge and after m1. How far behind they are isn't known.
        assertDraws(repo.rows(), """
              = base
            ● m3
            │ > a
            │●╯0 a1
            ● m2
            │ > b
            │●╯0 b1
            ● m1
            """)
    }

    /// Another branch that was merged into it may have had newer commits of the base.
    func testABranchThatMergedAnotherSaysNoNumber() {
        var repo = base("m6 m5 m4 m3 m2 m1")
        repo.add("o1", on: "m5")
        repo.add("a2 a1", on: "m1", merging: ["a2": "o1"])
        repo.add("b2 b1", on: "m1", merging: ["b2": "m4"])
        repo.add("s3 s2 s1", on: "a2", merging: ["s3": "m4", "s2": "o1"])
        repo.branches = [("a", "a2"), ("b", "b2"), ("s", "s3")]
        let graph = HistoryGraph(repo.reading())
        XCTAssertEqual(graph.groups.map(\.name).sorted(), ["a", "b", "s"])
        XCTAssertEqual(graph.groups.filter { $0.behind != nil }.map(\.name), ["b"])
        XCTAssertEqual(graph.groups.first { $0.name == "b" }?.behind, 2)
    }

    func testABranchOlderThanThePageGoesLast() {
        var repo = base("m6 m5 m4 m3 m2 m1")
        repo.add("a", on: "m1")
        repo.branches = [("a", "a")]
        assertDraws(repo.rows(limit: 3), """
              = base
            ● m6
            ● m5
            ● m4
            ┊ more
              older than 3
              > a
             ● a
            """)
    }

    func testABranchWithMoreCommitsThanWereReadSaysSo() {
        var repo = base()
        repo.add("a5 a4 a3 a2 a1", on: "m3")
        repo.branches = [("a", "a5")]
        assertDraws(repo.rows(workLimit: 2), """
              = base
            ● m3
            ● m2
            ● m1
              older than 3
              > a
             ● a5
             ● a4
             ┊ older commits
            """)
    }

    // MARK: Pages

    /// The rows above the end of a page never move when the next one comes.
    func testPagesOnlyAddRows() {
        var repo = Repository()
        repo.add((1...500).reversed().map { "m\($0)" }.joined(separator: " "))
        repo.baseHead = "m500"
        for fork in [499, 490, 310, 250, 120, 3] {
            repo.add("x\(fork) y\(fork)", on: "m\(fork)")
            repo.branches.append(("b\(fork)", "x\(fork)"))
        }
        assertPagesOnlyAddRows(repo, limits: [200, 201, 260, 400, 499, 500])
    }

    /// Branches that leave from inside merges of the base, and that merged commits of it older than the page.
    func testPagesOnlyAddRowsOverABaseWithMerges() {
        var random = SeededGenerator(seed: 11)
        for round in 0..<12 {
            var repo = Repository()
            repo.add("m0")
            var main = ["m0"], sides: [String] = []
            for index in 1...450 {
                let name = "m\(index)"
                if index % 6 == 0 {
                    // Its line is made of commits that only the merge brings.
                    let side = (0..<Int.random(in: 1...3, using: &random)).map { "s\(index)x\($0)" }
                    repo.add(side.joined(separator: " "), on: main[max(0, main.count - Int.random(in: 1...40, using: &random))])
                    sides += side
                    repo.add(name, on: main.last!, merging: [name: side[0]])
                } else {
                    repo.add(name, on: main.last!)
                }
                main.append(name)
            }
            repo.baseHead = main.last!
            for index in 0..<8 {
                let fork = (Bool.random(using: &random) ? sides : main).randomElement(using: &random)!
                let old = Bool.random(using: &random) ? ["b\(index)": main.randomElement(using: &random)!] : [:]
                repo.add("b\(index) c\(index)", on: fork, merging: old)
                repo.branches.append(("b\(index)", "b\(index)"))
            }
            assertPagesOnlyAddRows(repo, limits: [200, 300, 400, 451], "round \(round)")
        }
    }

    private func assertPagesOnlyAddRows(_ repo: Repository, limits: [Int], _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let whole = repo.rows(limit: 1_000)
        for limit in limits {
            let page = repo.rows(limit: limit)
            let same = page.prefix { $0.id != .more }
            func ids(_ rows: some Sequence<HistoryRow>) -> [HistoryRowID] { rows.map(\.id) }
            XCTAssertEqual(ids(whole.prefix(same.count)), ids(same), "\(message) limit \(limit)", file: file, line: line)
            XCTAssertEqual(whole.prefix(same.count).map(\.lanes), same.map(\.lanes), "\(message) limit \(limit)", file: file, line: line)
            XCTAssertGreaterThan(same.count, 20, file: file, line: line)
            assertEveryLineArrives(page, file: file, line: line)
        }
    }

    /// Random graphs: every commit is there once, and each line that leaves a row is taken up by the next one.
    func testRandomGraphsAreWhole() {
        var random = SeededGenerator(seed: 7)
        for round in 0..<200 {
            var repo = Repository()
            repo.add("m0")
            var main = ["m0"], all = ["m0"]
            for index in 1..<Int.random(in: 5...60, using: &random) {
                let name = "c\(index)"
                if Bool.random(using: &random) {
                    let merges = Int.random(in: 0..<4, using: &random) == 0 ? [name: all.randomElement(using: &random)!] : [:]
                    repo.add(name, on: main.last!, merging: merges)
                    main.append(name)
                } else {
                    repo.add(name, on: all.randomElement(using: &random)!)
                }
                all.append(name)
            }
            repo.baseHead = main.last!
            for index in 0..<Int.random(in: 0..<8, using: &random) { repo.branches.append(("b\(index)", all.randomElement(using: &random)!)) }
            repo.worktrees = [("/repo", all.randomElement(using: &random)!, "own"), ("/w", all.randomElement(using: &random)!, nil)]
            let rows = repo.rows()
            XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "round \(round)")
            let shown = Set(rows.compactMap { row -> String? in if case .commit(let commit, _) = row.content { commit.id } else { nil } })
            let reading = repo.reading()
            let folded = rows.reduce(0) { if case .run(let count, false) = $1.content { $0 + count } else { $0 } }
            XCTAssertEqual(shown.count + folded, reading.main.count + reading.work.count, "round \(round)")
            assertEveryLineArrives(rows)
        }
    }

    /// Each lane that leaves the bottom of a row is at the top of the next, and the other way round.
    private func assertEveryLineArrives(_ rows: [HistoryRow], file: StaticString = #filePath, line: UInt = #line) {
        var open: Set<Int> = []
        for row in rows {
            var top = Set(row.lanes.through)
            if row.lanes.comesFromAbove, let lane = row.lanes.lane { top.insert(lane) }
            XCTAssertEqual(top, open, "\(row.id)\n" + draw(rows), file: file, line: line)
            guard top == open else { return }
            open = Set(row.lanes.through)
            if row.lanes.goesDown, let lane = row.lanes.lane { open.insert(lane) }
            if let joined = row.lanes.joins { open.insert(joined) }
        }
        XCTAssertEqual(open, [], file: file, line: line)
    }

    func testThePullRequestIsTheNumberAtTheEndOfTheTitle() {
        func number(_ subject: String) -> Int? {
            HistoryCommit(id: "a", shortHash: "a", parents: [], subject: subject, author: "", date: .distantPast).pullRequest
        }
        XCTAssertEqual(number("Docs (#588)"), 588)
        XCTAssertEqual(number("Terminal (#561, part 4 of 4) (#599)"), 599)
        XCTAssertNil(number("Docs (#588) again"))
        XCTAssertNil(number("Docs (#)"))
        XCTAssertNil(number("Docs (#+5)"))
        XCTAssertNil(number("Docs (#99999999999999999999)"))
    }
}

/// The same numbers in every run.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}
