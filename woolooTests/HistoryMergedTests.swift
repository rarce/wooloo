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

    /// A squash of a change to line 10, and `more` on `main` after it.
    private func afterTheSquash(_ more: () throws -> Void) throws -> [String: HistoryMerge] {
        try git("git switch -q -c topic")
        try edit(10, "ten", "Ten")
        try squash("topic", "Ten (#8)")
        try git("git tag squash")
        try more()
        return try marks()
    }

    /// The context of the revert's patch is another one, so its id is too.
    func testARevertAfterALineBesideItChanged() throws {
        XCTAssertEqual(try afterTheSquash {
            try edit(12, "twelve", "Beside")
            try git("git revert --no-edit squash >/dev/null")
        }, [:])
    }

    func testARevertTogetherWithOtherWork() throws {
        XCTAssertEqual(try afterTheSquash {
            try git("git revert -n squash && echo more >> b.txt")
            try edit(20, "twenty", "Revert and go on")
        }, [:])
    }

    /// So close that Git can't tell the two changes apart.
    func testARevertTogetherWithWorkOnTheNextLine() throws {
        XCTAssertEqual(try afterTheSquash {
            try git("git revert -n squash")
            try edit(11, "eleven", "Revert and go on")
        }, [:])
    }

    func testARevertOfAPart() throws {
        try git("git switch -q -c topic && echo two > b.txt && git switch -q -c other")
        try edit(10, "ten", "Two files")
        try squash("other", "Two files (#8)")
        try git("git checkout -q HEAD~1 -- b.txt && git commit -qm 'Half back'")
        XCTAssertEqual(try marks(), [:])
    }

    /// Lines that only the squash brought, taken out while others came beside them.
    func testWhatWasOnlyAddedAndIsGone() throws {
        try git("git switch -q -c topic && sed -i.bak 's/^line 10$/line 10\\\nadded/' a.txt && rm a.txt.bak && git commit -qam Added")
        try squash("topic", "Added (#8)")
        XCTAssertEqual(try marks().keys.sorted(), ["topic"])
        try git("sed -i.bak 's/^added$/something else/' a.txt && rm a.txt.bak && git commit -qam 'Another way'")
        XCTAssertEqual(try marks(), [:])
    }

    /// Later work on the same lines doesn't undo it.
    func testWorkThatGoesOnFromTheSquash() throws {
        XCTAssertEqual(try afterTheSquash {
            try edit(11, "eleven", "The next line")
            try git("sed -i.bak 's/^ten$/ten and more/' a.txt && rm a.txt.bak && git commit -qam 'The same line'")
            try git("git mv a.txt c.txt && git commit -qm Moved && git mv c.txt a.txt && git commit -qm 'And back'")
        }["topic"]?.number, 8)
    }

    /// The same line added to another of several equal blocks.
    func testTheSameChangeInAnotherPlace() throws {
        let block = (1...8).map { "    step \($0)\n" }.joined()
        try sandbox.write(["blocks.txt": (1...4).map { "block \($0)\n" + block + "end\n\n\n\n" }.joined()], in: "repo")
        try git("git add . && git commit -qm Blocks && git switch -q -c topic")
        func add(_ block: Int) -> String {
            "awk '/^block/ { n = $2 } { print } n == \(block) && /step 4/ { print \"    extra\" }' blocks.txt > new && mv new blocks.txt"
        }
        try git(add(1) + " && git commit -qam 'Extra in one'")
        try git("git switch -q main && " + add(4) + " && git commit -qam 'Extra in four (#9)'")
        XCTAssertEqual(try marks(), [:])
        // Its own squash is found under the other.
        try git("git reset -q --hard HEAD~1")
        try squash("topic", "Extra in one (#8)")
        try git(add(4) + " && git commit -qam 'Extra in four (#9)'")
        XCTAssertEqual(try marks()["topic"]?.number, 8)
    }

    /// A clone without the contents of a commit can't tell whether that commit undid the squash.
    func testAPatchThatCannotBeReadIsNoProof() throws {
        XCTAssertEqual(try afterTheSquash {
            try edit(20, "twenty", "Apart")
            try git("git revert --no-edit squash >/dev/null")
            try edit(28, "end", "After it")
            // Only the revert has these contents.
            try git("object=$(git rev-parse HEAD~1:a.txt) && rm -f .git/objects/$(echo $object | cut -c 1-2)/$(echo $object | cut -c 3-)")
        }, [:])
        // The others are still read, one by one.
        let graph = HistoryGraph(try XCTUnwrap(WorkspaceFiles.history(at: sandbox.location("repo"))))
        let question = try XCTUnwrap(HistoryMerged(graph).question(HistoryPatches()))
        let answer = try WorkspaceFiles.historyPatches(question, at: sandbox.location("repo"))
        let patches = graph.reading.main.prefix(3).map { answer.commits[$0.id] }
        XCTAssertEqual(patches.map { $0 == .unread }, [true, true, false], "The commit and the one after it")
        XCTAssertFalse(patches.contains(nil))
    }

    /// Merging writes objects, which must not stay in the repository nor in the folder for temporary files.
    func testItLeavesNothingBehind() throws {
        try git("""
            echo '*.txt merge=mine' > .gitattributes && git add . && git commit -qm Attributes && git switch -q -c topic
            """)
        try edit(10, "ten", "Ten")
        try git("git switch -q main")
        try edit(20, "twenty", "Apart")
        try squash("topic", "Ten (#8)")
        try edit(28, "end", "After it")
        try git("git config merge.mine.driver 'touch \"$PWD/ran\"; false'")
        let before = try sandbox.sh("find .git -type f | sort | cksum; find . -name ran; ls \"${TMPDIR:-/tmp}\" | grep -c wooloo-history || true", in: "repo")
        _ = try marks()
        XCTAssertFalse(questions.allSatisfy { $0.pairs.isEmpty })
        let after = try sandbox.sh("find .git -type f | sort | cksum; find . -name ran; ls \"${TMPDIR:-/tmp}\" | grep -c wooloo-history || true", in: "repo")
        XCTAssertEqual(before, after)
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
        XCTAssertFalse(questions.allSatisfy { $0.pairs.isEmpty }, "At least one pair had to be compared")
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
        XCTAssertEqual(questions.map(\.commits.count), [50, 11, 0])
        XCTAssertEqual(questions.map(\.branches.count), [1, 0, 0])
        XCTAssertEqual(questions.map(\.pairs.count), [0, 0, 1])
        XCTAssertEqual(questions.map(\.landings.count), [0, 0, 1])
    }

    func testARepositoryWithAnOddPath() throws {
        let path = "a: \\ \"b\" $c'd"
        try git("git switch -q -c topic")
        try edit(3, "three", "One")
        try squash("topic", "Topic (#8)")
        try sandbox.sh("mv repo \(WorkspaceFiles.quote(path))")
        XCTAssertEqual(try marks(at: sandbox.location(path))["topic"]?.number, 8)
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
