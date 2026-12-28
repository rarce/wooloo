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

    // What is undone and has work beside it is a conflict, which must not count as "still there".

    func testARevertInAFileThatMovedWithWorkBesideIt() throws {
        XCTAssertEqual(try afterTheSquash {
            try git("mkdir src && git mv a.txt src/a.txt && git commit -qm Moved")
            try git("git revert --no-edit squash >/dev/null && git diff --quiet squash~1:a.txt HEAD:src/a.txt")
            XCTAssertEqual(try marks(), [:])
            try git("sed -i.bak 's/^line 11$/eleven/' src/a.txt && rm src/a.txt.bak && git commit -qam Beside")
        }, [:])
    }

    /// Of what the squash brought only a call, an import or nothing is left.
    func testAPartTakenOutWithWorkBesideTheRest() throws {
        for (file, rest) in [("call.txt", "call(helper)"), ("import.txt", "import helper")] {
            try sandbox.write([file: "top\nplain()\nmiddle\n" + (1...12).map { "row \($0)\n" }.joined()], in: "repo")
            try git("git add . && git commit -qm 'Add \(file)' && git switch -q -c \(file)-topic")
            let isCall = file == "call.txt"
            try git("""
                awk '$0 == "plain()" { print "\(rest)"; \(isCall ? "next" : "") } { print } END { print "func helper()"; print "  body" }' \(file) > new
                mv new \(file) && git commit -qam Helper
                """)
            try squash("\(file)-topic", "Helper (#8)")
            XCTAssertEqual(try marks()["\(file)-topic"]?.number, 8)
            try git("sed -i.bak '/func helper/d; /  body/d' \(file) && rm \(file).bak && git commit -qam 'No helper'")
            XCTAssertNil(try marks()["\(file)-topic"])
            try git("sed -i.bak 's/^middle$/centre/; s/^top$/first/' \(file) && rm \(file).bak && git commit -qam Beside")
            XCTAssertNil(try marks()["\(file)-topic"], file)
        }
    }

    func testAModeThatIsUndoneWithWorkBesideTheChange() throws {
        try git("git switch -q -c topic && chmod +x a.txt")
        try edit(10, "ten", "Ten")
        try squash("topic", "Ten (#8)")
        XCTAssertEqual(try marks().keys.sorted(), ["topic"])
        try git("chmod -x a.txt && git commit -qam 'Not to run'")
        XCTAssertEqual(try marks(), [:])
        try edit(11, "eleven", "Beside")
        XCTAssertEqual(try marks(), [:])
    }

    func testTheOldLineBackInOtherWords() throws {
        for line in ["  line 10", "line  10", "line 10 // as before"] {
            try git("git switch -q main; git branch -q -D topic 2>/dev/null || true; git switch -q -c topic")
            try git("sed -i.bak 's/^.*line *10.*$/ten/' a.txt && rm a.txt.bak && git commit -qam Ten")
            try squash("topic", "Ten (#8)")
            try git("sed -i.bak 's|^ten$|\(line)|' a.txt && rm a.txt.bak && git commit -qam 'Old line'")
            XCTAssertEqual(try marks(), [:], line)
        }
    }

    /// A merge that follows renames finds the change in the copy, and one that doesn't finds the file gone, as wanted.
    func testRenamesDoNotHideARevert() throws {
        XCTAssertEqual(try afterTheSquash {
            try git("cp a.txt copy.txt && git add . && git commit -qm Copied && git revert --no-edit squash >/dev/null")
            try git("""
                git mv a.txt moved.txt
                awk 'NR > 14 { $0 = "other " NR } { print }' moved.txt > new && mv new moved.txt && git commit -qam 'Moved and changed'
                """)
        }, [:])
        try git("git switch -q -c gone && git rm -q b.txt && git commit -qm Gone")
        try squash("gone", "Gone (#9)")
        XCTAssertEqual(try marks()["gone"]?.number, 9)
        try git("git revert --no-edit HEAD >/dev/null && mkdir kept && git mv b.txt kept/b.txt && git commit -qm Kept")
        XCTAssertNil(try marks()["gone"])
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

    // MARK: Time

    /// The script for `commits` with a stand-in for Git that writes its process id to `pids` and sleeps when `slow` matches its
    /// arguments, in a temporary folder of its own.
    private func start(_ commits: [String], slow: String, seconds: Int, output: Pipe = Pipe()) throws -> Process {
        try sandbox.write(["tmp/keep": "", "slow-git": """
            #!/bin/sh
            input=
            case "$*" in *--stdin*) input=$(cat) ;; esac
            case "$* $input" in *\(slow)*) echo $$ >> '\(sandbox.path("pids"))'; exec sleep 30 ;; esac
            [ -z "$input" ] || { printf '%s\\n' "$input" | git "$@"; exit; }
            exec git "$@"
            """], in: ".")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.path("slow-git"))
        var question = HistoryMerged.Question()
        question.commits = commits.map { .init(id: $0, parent: "") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "git() { '\(sandbox.path("slow-git"))' \"$@\"; }\n" + WorkspaceFiles.historyPatchScript(question, seconds: seconds)]
        process.currentDirectoryURL = URL(fileURLWithPath: sandbox.path("repo"))
        process.environment = ProcessInfo.processInfo.environment.merging(["TMPDIR": sandbox.path("tmp")]) { $1 }
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    private func folders() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: sandbox.path("tmp")).filter { $0.hasPrefix("wooloo-history") }.sorted()
    }

    private func assertStopped(_ message: String) throws {
        XCTAssertEqual(try folders(), [], message)
        for pid in try sandbox.read("pids", in: ".").split(separator: "\n") {
            // Its parent was stopped too, so nobody may have collected it yet: a "Z".
            var state = ""
            for _ in 0..<50 {
                state = try sandbox.sh("ps -o stat= -p \(pid) || true", in: ".").trimmingCharacters(in: .whitespacesAndNewlines)
                if state.isEmpty || state.hasPrefix("Z") { break }
                usleep(20_000)
            }
            XCTAssertTrue(state.isEmpty || state.hasPrefix("Z"), "\(message): \(state)")
        }
    }

    /// The app stops a command with SIGTERM, and with SIGKILL two seconds later.
    func testStoppingItStopsGitAndRemovesItsFolder() throws {
        for slow in ["diff-tree", "--git-path"] {
            let process = try start([try head(of: "main")], slow: slow, seconds: 60)
            for _ in 0..<500 where !FileManager.default.fileExists(atPath: sandbox.path("pids")) { usleep(20_000) }
            XCTAssertEqual(try folders().count, 1, slow)
            let start = Date()
            process.terminate()
            process.waitUntilExit()
            XCTAssertLessThan(Date().timeIntervalSince(start), 1.8, slow)
            try assertStopped(slow)
            try sandbox.sh("rm pids", in: ".")
        }
    }

    /// A thread that a dispatch queue started may block all signals, and what it starts gets that from it.
    func testATimeoutReachesACommandWhereverItStarts() {
        var all = sigset_t()
        var old = sigset_t()
        sigfillset(&all)
        pthread_sigmask(SIG_SETMASK, &all, &old)
        defer { pthread_sigmask(SIG_SETMASK, &old, nil) }
        let start = Date()
        let script = "sleep 20 >/dev/null 2>&1 & job=$!; trap 'kill $job; exit 7' TERM; wait"
        XCTAssertThrowsError(try WorkspaceFiles.run("/bin/sh", ["-c", script], limit: 100, timeout: 0.2))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.8)
    }

    /// Over SSH nothing stops it, so it does so itself, and says that there was no time.
    func testItEndsByItselfWhenGitIsSlow() throws {
        let output = Pipe()
        let process = try start([try head(of: "main")], slow: "diff-tree", seconds: 1, output: output)
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(text.split(separator: "\n"), ["late", "end"])
        try assertStopped("late")
    }

    /// Only a script that was killed itself leaves its folder.
    func testItRemovesOnlyFoldersNobodyUses() throws {
        try sandbox.sh("""
            mkdir -p tmp && cd tmp
            sh -c 'echo $$' > ended
            mkdir "wooloo-history.$(cat ended).aaaaaa" "wooloo-history.$(cat ended).recent" wooloo-history.\(getpid()).bbbbbb wooloo-history.other
            touch -t 202001010000 "wooloo-history.$(cat ended).aaaaaa" wooloo-history.\(getpid()).bbbbbb wooloo-history.other
            """, in: ".")
        let process = try start([], slow: "nothing", seconds: 10)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let left = try folders()
        XCTAssertEqual(left.filter { !$0.hasSuffix(".recent") }, ["wooloo-history.\(getpid()).bbbbbb", "wooloo-history.other"])
        XCTAssertEqual(left.count, 3)
    }

    private func head(of branch: String) throws -> String {
        try sandbox.sh("git rev-parse \(branch)", in: "repo").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `topic`, whose squash is under `newer` commits of the base.
    private func search(newer: Int) -> HistoryMerged {
        func commit(_ id: String, _ parent: String?) -> HistoryCommit {
            HistoryCommit(id: id, shortHash: id, parents: parent.map { [$0] } ?? [], subject: "Title (#8)", author: "Ada", date: Date())
        }
        var reading = HistoryReading()
        reading.base = HistoryBase(name: "main", branch: Data("main".utf8), isHead: false)
        reading.mainLimit = 200
        reading.main = (0..<newer).map { commit("n\(newer - $0)", $0 == newer - 1 ? "m1" : "n\(newer - $0 - 1)") } + [commit("m1", "m2"), commit("m2", nil)]
        reading.work = [commit("t1", "m2")]
        reading.branches = [HistoryBranch(name: Data("topic".utf8), head: "t1", hasUpstream: false)]
        reading.branchCount = 1
        return HistoryMerged(HistoryGraph(reading))
    }

    private func answer(_ question: HistoryMerged.Question) -> HistoryPatches {
        var patches = HistoryPatches()
        for commit in question.commits { patches.commits[commit.id] = commit.id == "m1" ? .id("same") : HistoryPatches.Patch.none }
        for branch in question.branches.map(\.branch) {
            patches.starts[branch] = "m2"
            patches.spans[.init(start: "m2", tip: branch.tip)] = .id("same")
        }
        for pair in question.pairs { patches.pairs[pair] = .yes }
        for landing in question.landings { patches.landings[landing] = .yes }
        return patches
    }

    /// Asks until there is nothing left; what `isSlow` names has no answer in time.
    private func ask(_ search: HistoryMerged, _ patches: inout HistoryPatches, isSlow: (HistoryMerged.Question) -> Bool) -> (late: Int, count: Int) {
        var late = 0, count = 0
        while let question = search.question(patches) {
            count += 1
            guard count < 60 else { XCTFail("It asks for ever"); break }
            var given = answer(question)
            if isSlow(question) {
                late += 1
                given = HistoryPatches()
                given.isLate = true
            }
            // Without any answer it is the same.
            patches.take(late % 2 == 1 && given.isLate ? nil : given, to: question)
        }
        return (late, count)
    }

    /// One slow commit is found in a few questions, and the others get their answers.
    func testOneSlowCommitIsAskedForAlone() {
        let search = search(newer: 60)
        for slow in ["n60", "n40", "n11"] {
            var patches = HistoryPatches()
            let asked = ask(search, &patches) { $0.commits.contains { $0.id == slow } }
            XCTAssertLessThan(asked.late, 6, slow)
            XCTAssertLessThan(asked.count, 25, slow)
            XCTAssertEqual(patches.commits[slow], .unread)
            XCTAssertEqual(search.marks(patches).values.map(\.number), [8])
        }
    }

    /// What is slow for a branch is not asked for again when the base moves on.
    func testASlowBranchIsGivenUp() {
        for kind in [\HistoryMerged.Question.branches.count, \.pairs.count, \.landings.count] {
            var patches = HistoryPatches()
            let first = ask(search(newer: 0), &patches) { $0[keyPath: kind] > 0 }
            XCTAssertTrue(1...4 ~= first.late, "\(first)")
            XCTAssertEqual(search(newer: 0).marks(patches), [:])
            XCTAssertEqual(ask(search(newer: 1), &patches) { $0[keyPath: kind] > 0 }.late, 0)
            patches.forgetUnread()
            XCTAssertNotNil(search(newer: 1).question(patches))
        }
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
