import XCTest
@testable import wooloo

/// "Merged" on branches that were squashed into the base, against real repositories.
final class HistoryMergedTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var clock = 1_700_000_000
    private var questions: [HistoryMerged.Question] = []

    /// `repo` on `main`, whose `a.txt` has room for changes that don't touch each other.
    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        try sandbox.repository("repo", files: ["a.txt": (1...30).map { "line \($0)\n" }.joined(), "b.txt": "b\n"])
    }

    override func tearDown() { sandbox.tearDown() }

    private func git(_ script: String) throws {
        clock += 60
        try sandbox.sh("export GIT_AUTHOR_DATE='\(clock) +0000' GIT_COMMITTER_DATE='\(clock) +0000'\n" + script, in: "repo")
    }

    /// Changes a line of `a.txt` and commits it.
    private func edit(_ line: Int, _ text: String, _ title: String) throws {
        try git("sed -i.bak 's/^line \(line)$/\(text)/' a.txt && rm a.txt.bak && git commit -qam '\(title)'")
    }

    private func squash(_ branch: String, _ title: String) throws {
        try git("git switch -q main && git merge -q --squash \(branch) >/dev/null && git commit -qm '\(title)'")
    }

    /// The marks by the branch's name, and the questions it took.
    private func marks(at location: WorkspaceFileLocation? = nil) throws -> [String: HistoryMerge] {
        let location = location ?? sandbox.location("repo")
        let graph = HistoryGraph(try XCTUnwrap(WorkspaceFiles.history(at: location)))
        let search = HistoryMerged(graph)
        var patches = HistoryPatches()
        questions = []
        while let question = search.question(patches) {
            questions.append(question)
            patches.merge(try WorkspaceFiles.historyPatches(question, at: location))
            guard questions.count < 20 else { XCTFail("It asks for ever"); break }
        }
        return Dictionary(uniqueKeysWithValues: search.marks(patches).map { id, merge in
            (graph.groups.first { $0.id == id }!.name, merge)
        })
    }

    private var head: String {
        get throws { try XCTUnwrap(sandbox.shownCommits(at: sandbox.location("repo")).first { $0.subject.contains("(#") }).id }
    }

    func testASquashOfOneAndOfSeveralCommits() throws {
        try git("git switch -q -c one")
        try edit(3, "three", "One")
        try git("git switch -q -c several main")
        try edit(10, "ten", "First")
        try edit(20, "twenty", "Second")
        try git("git switch -q -c pending main")
        try edit(25, "twenty-five", "Pending")
        try git("git switch -q main")
        try edit(29, "main", "Main went on")
        try squash("one", "One (#7)")
        let one = try head
        try squash("several", "Several, without a number")
        let found = try marks()
        XCTAssertEqual(found.keys.sorted(), ["one", "several"])
        XCTAssertEqual(found["one"], HistoryMerge(commit: one, number: 7))
        XCTAssertEqual(found["several"]?.number, nil)
    }

    /// Pushed branches are updated by merging the base into them.
    func testABranchThatTookTheBaseFirst() throws {
        try git("git switch -q -c topic")
        try edit(3, "three", "One")
        try git("git switch -q main")
        try edit(29, "main", "Main went on")
        try git("git switch -q topic && git merge -q -m 'Merge main' main")
        try edit(10, "ten", "Two")
        try squash("topic", "Topic (#8)")
        XCTAssertEqual(try marks()["topic"]?.number, 8)
        // And one that takes the base after it was merged has nothing of its own in its patch.
        try git("git switch -q topic && git merge -q -m 'Merge main again' main && git switch -q main")
        XCTAssertEqual(try marks(), [:])
    }

    func testCommitsAfterTheMergeAreNotMerged() throws {
        try git("git switch -q -c topic")
        try edit(3, "three", "One")
        try squash("topic", "Topic (#8)")
        XCTAssertEqual(try marks().keys.sorted(), ["topic"])
        try git("git switch -q topic")
        try edit(10, "ten", "More")
        try git("git switch -q main")
        XCTAssertEqual(try marks(), [:])
    }

    func testARevertTakesTheMarkAwayAndLandingAgainBringsItBack() throws {
        try git("git switch -q -c topic")
        try edit(3, "three", "One")
        try squash("topic", "Topic (#8)")
        try git("git revert --no-edit HEAD >/dev/null")
        XCTAssertEqual(try marks(), [:])
        try squash("topic", "Topic again (#9)")
        XCTAssertEqual(try marks()["topic"]?.number, 9)
    }

    /// Also when it adds and removes files, whose headers a revert turns around.
    func testARevertOfFilesThatCameAndWent() throws {
        try git("git switch -q -c topic && git rm -q b.txt && echo new > new.txt && printf 'x\\0001' > file.bin && git add . && git commit -qm Files")
        try squash("topic", "Files (#4)")
        XCTAssertEqual(try marks()["topic"]?.number, 4)
        try git("git revert --no-edit HEAD >/dev/null")
        XCTAssertEqual(try marks(), [:])
    }

    /// A patch that was in the base before the branch started is not this branch's merge.
    func testAnOlderEqualPatchDoesNotCount() throws {
        try edit(3, "three", "Early (#5)")
        try git("git revert --no-edit HEAD >/dev/null && git switch -q -c topic")
        try edit(3, "three", "Again")
        try git("git switch -q main")
        try edit(29, "main", "Main went on")
        XCTAssertEqual(try marks(), [:])
    }

    /// `git patch-id` gives these pairs one id.
    func testWhiteSpaceAndBinaryFilesAreCompared() throws {
        try git("git switch -q -c space")
        try edit(3, "a b", "Spaced")
        try git("git switch -q -c binary main && printf 'x\\0001' > file.bin && git add . && git commit -qm Binary")
        try git("git switch -q main")
        try edit(3, "ab", "Together (#1)")
        try git("printf 'x\\0002' > file.bin && git add . && git commit -qm 'Other binary (#2)'")
        XCTAssertEqual(try marks(), [:])
        XCTAssertFalse(questions.allSatisfy { $0.exact.isEmpty }, "At least one pair had to be compared")
        try git("git switch -q -c image && printf 'y\\0003' > image.bin && git add . && git commit -qm Image")
        try squash("image", "Image (#3)")
        XCTAssertEqual(try marks()["image"]?.number, 3)
    }

    func testAStackIsComparedPieceByPiece() throws {
        try git("git switch -q -c lower")
        try edit(3, "three", "Lower")
        try git("git switch -q -c upper")
        try edit(20, "twenty", "Upper")
        try squash("lower", "Lower (#1)")
        XCTAssertEqual(try marks().keys.sorted(), ["lower"])
        try git("git diff lower upper | git apply --index && git commit -qm 'Upper (#2)'")
        XCTAssertEqual(try marks().mapValues(\.number), ["lower": 1, "upper": 2])
    }

    func testTheUsersDiffSettingsDoNotMatter() throws {
        try git("""
            git config diff.noprefix true; git config diff.external false; git config color.ui always; git config diff.context 0
            git switch -q -c topic
            """)
        try edit(3, "three", "One")
        try squash("topic", "Topic (#8)")
        XCTAssertEqual(try marks()["topic"]?.number, 8)
    }

    /// Commits are asked for in pieces, and never again.
    func testTheBaseIsReadInPieces() throws {
        try git("git switch -q -c topic")
        try edit(3, "three", "One")
        try squash("topic", "Topic (#8)")
        try git("for i in $(seq 1 60); do echo $i > n.txt; git add n.txt; git commit -qm \"Number $i\"; done")
        XCTAssertEqual(try marks()["topic"]?.number, 8)
        XCTAssertEqual(questions.map(\.forward.count), [50, 11, 0])
        XCTAssertEqual(questions.map(\.branches.count), [1, 0, 0])
        XCTAssertEqual(questions.last?.reverse.count, 60)
    }

    func testOverSSHEachQuestionIsOneRoundTrip() throws {
        try git("git switch -q -c topic")
        try edit(3, "three", "One")
        try squash("topic", "Topic (#8)")
        try sandbox.write(["bin/ssh": """
            #!/bin/sh
            echo call >> '\(sandbox.path("ssh.log"))'
            for command; do :; done
            cd '\(sandbox.base)'
            exec /bin/sh -c "$command"
            """], in: ".")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.path("bin/ssh"))
        WorkspaceFiles.sshExecutable = sandbox.path("bin/ssh")
        defer { WorkspaceFiles.sshExecutable = "/usr/bin/ssh" }
        let machine = HerdrMachineProfile(id: "dev", label: "Dev box", target: "dev@example.test", session: "default", enabled: true)
        let location = WorkspaceFileLocation(machine: machine, session: "default", workspaceID: "repo", workspaceLabel: "repo",
                                             root: sandbox.path("repo"))
        XCTAssertEqual(try marks(at: location)["topic"]?.number, 8)
        XCTAssertEqual(try sandbox.read("ssh.log", in: ".").split(separator: "\n").count, questions.count + 1)
    }
}
