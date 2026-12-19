import XCTest
@testable import wooloo

/// The review's action availability and discard plan: pure, no Git.
@MainActor private final class NoteBox { var targets: [DiffTarget] = [] }

final class ReviewActionsTests: XCTestCase {
    private func key(_ path: String) -> DiffFileKey { DiffFileKey(old: Data(path.utf8), new: Data(path.utf8)) }
    private func hunkID(_ path: String) -> DiffHunkID { DiffHunkID(file: key(path), hash: 1, occurrence: 0) }

    private func file(_ path: String = "a.txt", _ edit: (inout ReviewActionFile) -> Void = { _ in }) -> ReviewActionFile {
        var file = ReviewActionFile(path: path, kind: .text, isUntracked: false, isUnmerged: false, hasHunks: true, isLossless: true,
                                    patchWasCut: false, hasUnsavedTab: false, isStale: false)
        edit(&file)
        return file
    }

    private func actions(_ scope: ReviewScope, files: [ReviewActionFile] = [], _ edit: (inout ReviewActionContext) -> Void = { _ in }) -> ReviewActions {
        let table = Dictionary(uniqueKeysWithValues: (files.isEmpty ? [file()] : files).map { (key($0.path), $0) })
        var context = ReviewActionContext(scope: scope) { table[$0] }
        edit(&context)
        return ReviewActions(context: context)
    }

    private func line(_ path: String = "a.txt") -> DiffLineID { .hunkLine(hunkID(path), ordinal: 1) }

    private func reason(_ result: DiffActionAvailability) -> String? {
        if case .unavailable(let reason) = result { return reason }
        return nil
    }

    // MARK: Add Note (issue #393)

    @MainActor func testAddNoteIsAnsweredByTheNotesInEveryScopeAndNeverRunByTheStagingPath() async throws {
        let begun = NoteBox()
        for scope in ReviewScope.allCases {
            var actions = actions(scope)
            XCTAssertEqual(actions.availability(of: .addNote, for: .hunk(hunkID("a.txt"))), .unavailable(reason: nil), "no notes composed")
            actions.notes = ReviewNoteActions(options: DiffOptions()) { target in begun.targets.append(target) }
            XCTAssertTrue(actions.availability(of: .addNote, for: .hunk(hunkID("a.txt"))).isAvailable, "\(scope)")
            XCTAssertTrue(actions.availability(of: .addNote, for: .lines([line()])).isAvailable)
            XCTAssertEqual(actions.availability(of: .addNote, for: .file(key("a.txt"))), .unavailable(reason: nil))
            try await actions.perform(.addNote, on: .hunk(hunkID("a.txt")))
        }
        XCTAssertEqual(begun.targets.count, ReviewScope.allCases.count)
    }

    func testAddNoteIsOffWithTheWhitespaceReasonWhileWhitespaceIsIgnored() {
        var actions = actions(.unstaged)
        var options = DiffOptions()
        options.ignoresWhitespace = true
        actions.notes = ReviewNoteActions(options: options) { _ in }
        XCTAssertEqual(actions.availability(of: .addNote, for: .hunk(hunkID("a.txt"))), .unavailable(reason: DiffOptions.hunkActionsOffReason))
    }

    // MARK: The scope table

    func testUnstagedOffersStageAndDiscardAtEveryGranularityAndNoUnstage() {
        let actions = actions(.unstaged)
        for target in [DiffTarget.file(key("a.txt")), .hunk(hunkID("a.txt")), .lines([line()])] {
            XCTAssertTrue(actions.availability(of: .stage, for: target).isAvailable)
            XCTAssertTrue(actions.availability(of: .discard, for: target).isAvailable)
            XCTAssertEqual(actions.availability(of: .unstage, for: target), .unavailable(reason: nil))
        }
    }

    func testStagedOffersOnlyUnstageAndSaysWhereDiscardWorks() {
        let actions = actions(.staged)
        let target = DiffTarget.hunk(hunkID("a.txt"))
        XCTAssertTrue(actions.availability(of: .unstage, for: target).isAvailable)
        XCTAssertEqual(actions.availability(of: .stage, for: target), .unavailable(reason: nil))
        XCTAssertEqual(reason(actions.availability(of: .discard, for: target)), "Discard works on unstaged changes; switch to Unstaged")
    }

    func testReadOnlyScopesNameTheScopeThatAllowsTheAction() {
        for scope in [ReviewScope.all, .branch] {
            let actions = actions(scope)
            let target = DiffTarget.file(key("a.txt"))
            XCTAssertEqual(reason(actions.availability(of: .stage, for: target)), "This view only reads; switch to Unstaged")
            XCTAssertEqual(reason(actions.availability(of: .discard, for: target)), "This view only reads; switch to Unstaged")
            XCTAssertEqual(reason(actions.availability(of: .unstage, for: target)), "This view only reads; switch to Staged")
        }
    }

    func testOtherActionsAreNotThisViewsToOffer() {
        XCTAssertEqual(actions(.unstaged).availability(of: .addNote, for: .file(key("a.txt"))), .unavailable(reason: nil))
    }

    // MARK: The matrix (5.2)

    /// Every scope x action x target kind on a plain file, then each condition that turns a cell off.
    func testTheWholeMatrixOfScopeActionAndTarget() {
        let targets: [(String, DiffTarget)] = [("file", .file(key("a.txt"))), ("hunk", .hunk(hunkID("a.txt"))), ("lines", .lines([line()]))]
        let on: [ReviewScope: Set<DiffAction>] = [.unstaged: [.stage, .discard], .staged: [.unstage], .all: [], .branch: []]
        for scope in ReviewScope.allCases {
            let actions = actions(scope)
            for action in [DiffAction.stage, .unstage, .discard] {
                for (name, target) in targets {
                    XCTAssertEqual(actions.availability(of: action, for: target).isAvailable, on[scope]?.contains(action) == true,
                                   "\(scope) \(action) \(name)")
                }
            }
        }
    }

    func testEachConditionTurnsOffTheCellsItShouldAndOnlyThose() {
        let kinds: [(String, (inout ReviewActionFile) -> Void, Set<String>)] = [
            ("stale", { $0.isStale = true }, ["file", "hunk", "lines"]),
            ("dirty tab", { $0.hasUnsavedTab = true }, ["discard"]),
            ("untracked", { $0.isUntracked = true }, ["hunk", "lines"]),
            ("binary", { $0.kind = .binary }, ["hunk", "lines"]),
        ]
        for (name, edit, off) in kinds {
            let actions = actions(.unstaged, files: [file(edit: edit)])
            for (targetName, target) in [("file", DiffTarget.file(key("a.txt"))), ("hunk", .hunk(hunkID("a.txt"))), ("lines", .lines([line()]))] {
                let stage = actions.availability(of: .stage, for: target).isAvailable
                let discard = actions.availability(of: .discard, for: target).isAvailable
                if name == "dirty tab" {
                    XCTAssertTrue(stage, "stage is not affected by a dirty tab: \(targetName)")
                    XCTAssertFalse(discard, "discard is refused: \(targetName)")
                } else {
                    XCTAssertEqual(stage, !off.contains(targetName), "\(name) stage \(targetName)")
                    XCTAssertEqual(discard, !off.contains(targetName), "\(name) discard \(targetName)")
                }
            }
        }
        let busy = actions(.unstaged) { $0.isBusy = true }
        for action in [DiffAction.stage, .discard] { XCTAssertEqual(reason(busy.availability(of: action, for: .file(key("a.txt")))), ReviewActions.working) }
    }

    private func file(edit: (inout ReviewActionFile) -> Void) -> ReviewActionFile { file("a.txt", edit) }

    // MARK: Files and selections

    func testAnUntrackedFileOffersTheWholeFileOnly() {
        let actions = actions(.unstaged, files: [file { $0.isUntracked = true }])
        XCTAssertTrue(actions.availability(of: .stage, for: .file(key("a.txt"))).isAvailable)
        XCTAssertTrue(actions.availability(of: .discard, for: .file(key("a.txt"))).isAvailable)
        XCTAssertEqual(reason(actions.availability(of: .stage, for: .hunk(hunkID("a.txt")))), "Stage the whole file first")
        XCTAssertEqual(reason(actions.availability(of: .discard, for: .lines([line()]))), "Discard the whole file instead")
    }

    func testAnIntentToAddFileNeedsTheTrashToo() {
        let actions = actions(.unstaged, files: [file { $0.isIntentToAdd = true }]) { $0.isLocal = false }
        XCTAssertEqual(reason(actions.availability(of: .discard, for: .file(key("a.txt")))), "The Trash is only available on this Mac")
        XCTAssertTrue(actions.availability(of: .stage, for: .file(key("a.txt"))).isAvailable)
    }

    func testTheTrashIsLocalOnly() {
        let actions = actions(.unstaged, files: [file { $0.isUntracked = true }]) { $0.isLocal = false }
        XCTAssertEqual(reason(actions.availability(of: .discard, for: .file(key("a.txt")))), "The Trash is only available on this Mac")
        XCTAssertTrue(actions.availability(of: .stage, for: .file(key("a.txt"))).isAvailable)
    }

    func testFilesTheCoreRefusesAtHunkLevelKeepTheirFileActions() {
        let cases: [(ReviewActionFile, String)] = [
            (file { $0.kind = .binary }, "Binary file"), (file { $0.kind = .lfsPointer }, "Stored with Git LFS"),
            (file { $0.kind = .symlink }, "Symlinks change as a whole"), (file { $0.kind = .tooLarge }, "Too large for line actions"),
            (file { $0.isLossless = false }, DiffFile.notUTF8Note), (file { $0.patchWasCut = true }, "The diff is too large to change by hand"),
            (file { $0.hasHunks = false }, "Only the whole file can change"),
        ]
        for (facts, expected) in cases {
            let actions = actions(.unstaged, files: [facts])
            XCTAssertEqual(reason(actions.availability(of: .stage, for: .hunk(hunkID("a.txt")))), expected)
            XCTAssertEqual(reason(actions.availability(of: .stage, for: .lines([line()]))), expected)
            XCTAssertTrue(actions.availability(of: .stage, for: .file(key("a.txt"))).isAvailable, "the file-level action stays: \(expected)")
        }
    }

    func testAConflictAndASubmoduleOfferNothing() {
        let conflicted = actions(.unstaged, files: [file { $0.isUnmerged = true }])
        XCTAssertEqual(reason(conflicted.availability(of: .stage, for: .file(key("a.txt")))), "Resolve the conflict first")
        let module = actions(.unstaged, files: [file { $0.kind = .submodule }])
        XCTAssertEqual(reason(module.availability(of: .discard, for: .file(key("a.txt")))), "Submodules change as a whole: use Git in a terminal")
    }

    func testADirtyTabRefusesDiscardAtEveryGranularityButNotStage() {
        let actions = actions(.unstaged, files: [file { $0.hasUnsavedTab = true }])
        for target in [DiffTarget.file(key("a.txt")), .hunk(hunkID("a.txt")), .lines([line()])] {
            XCTAssertEqual(reason(actions.availability(of: .discard, for: target)), "Save or close the editor tab first")
            XCTAssertTrue(actions.availability(of: .stage, for: target).isAvailable, "stage acts on the disk content that was reviewed")
        }
    }

    func testABusyWorktreeAndAStaleFileAreEarlyRefusals() {
        XCTAssertEqual(reason(actions(.unstaged) { $0.isBusy = true }.availability(of: .stage, for: .file(key("a.txt")))), ReviewActions.working)
        let stale = actions(.unstaged, files: [file { $0.isStale = true }])
        XCTAssertEqual(reason(stale.availability(of: .stage, for: .file(key("a.txt")))), "The file changed; reading its new version")
    }

    func testReadOnlyScopesOfferNoStagingButtonsButStillSayWhy() {
        for scope in [ReviewScope.all, .branch] {
            let actions = actions(scope, files: [file()])
            for action in [DiffAction.stage, .unstage, .discard] {
                XCTAssertFalse(actions.offersButton(action, for: .hunk(hunkID("a.txt"))), "\(scope) \(action): no disabled button")
                XCTAssertNotNil(reason(actions.availability(of: action, for: .hunk(hunkID("a.txt")))), "the menu and key still say why")
            }
            XCTAssertTrue(actions.offersButton(.addNote, for: .hunk(hunkID("a.txt"))))
        }
        for scope in [ReviewScope.unstaged, .staged] {
            XCTAssertTrue(actions(scope, files: [file()]).offersButton(.stage, for: .file(key("a.txt"))))
        }
    }

    func testABusyReviewDoesNotOfferAnActionItsScopeHasNot() {
        let busy = actions(.unstaged, files: [file()]) { $0.isBusy = true }
        XCTAssertEqual(busy.availability(of: .unstage, for: .hunk(hunkID("a.txt"))), .unavailable(reason: nil), "no Unstage in Unstaged")
        XCTAssertEqual(reason(busy.availability(of: .stage, for: .hunk(hunkID("a.txt")))), ReviewActions.working)
    }

    func testIgnoringWhitespaceSaysWhyWithTheOptionsOwnReason() {
        let actions = actions(.unstaged) { $0.ignoresWhitespace = true }
        XCTAssertEqual(reason(actions.availability(of: .stage, for: .hunk(hunkID("a.txt")))), DiffOptions.hunkActionsOffReason)
        XCTAssertEqual(reason(actions.availability(of: .discard, for: .lines([line()]))), "Hunk and line actions are off while whitespace is ignored")
        for action in [DiffAction.stage, .discard] { XCTAssertTrue(actions.availability(of: action, for: .file(key("a.txt"))).isAvailable) }
        let staged = self.actions(.staged) { $0.ignoresWhitespace = true }
        XCTAssertEqual(reason(staged.availability(of: .unstage, for: .lines([line()]))), DiffOptions.hunkActionsOffReason)
        XCTAssertTrue(staged.availability(of: .unstage, for: .file(key("a.txt"))).isAvailable)
    }

    func testIgnoringWhitespaceTurnsOffHunkAndLineTargetsButNotFileOnes() {
        let actions = actions(.unstaged) { $0.ignoresWhitespace = true; $0.whitespaceReason = "why" }
        XCTAssertEqual(reason(actions.availability(of: .stage, for: .hunk(hunkID("a.txt")))), "why")
        XCTAssertEqual(reason(actions.availability(of: .discard, for: .lines([line()]))), "why")
        XCTAssertTrue(actions.availability(of: .stage, for: .file(key("a.txt"))).isAvailable)
        XCTAssertTrue(actions.availability(of: .discard, for: .file(key("a.txt"))).isAvailable)
    }

    func testLinesOfTwoFilesOrNoLinesAreNotATarget() {
        let two = actions(.unstaged, files: [file("a.txt"), file("b.txt")])
        XCTAssertEqual(reason(two.availability(of: .stage, for: .lines([line("a.txt"), line("b.txt")]))), "Select lines in one file")
        XCTAssertEqual(two.availability(of: .stage, for: .lines([])), .unavailable(reason: nil))
    }

    // MARK: Discard plan

    func testAHunkOrLinesInOneFileDoNotAsk() {
        let plan = ReviewDiscardPlan(items: [.init(path: "a.txt", wholeFile: false, toTrash: false, size: 900_000)])
        XCTAssertFalse(plan.asks); XCTAssertTrue(plan.undoable)
    }

    func testAWholeFileOrSeveralFilesAskAndCanBeUndone() {
        XCTAssertTrue(ReviewDiscardPlan(items: [.init(path: "a", wholeFile: true, toTrash: false, size: 10)]).asks)
        let several = ReviewDiscardPlan(items: [.init(path: "a", wholeFile: false, toTrash: false, size: 10), .init(path: "b", wholeFile: false, toTrash: false, size: 10)])
        XCTAssertTrue(several.asks); XCTAssertTrue(several.undoable)
        XCTAssertEqual(several.title, "Discard changes in 2 files?")
        XCTAssertTrue(several.detail.contains("You can undo this."))
    }

    func testContentOverTheCapAsksAndCannotBeUndoneEvenForOneHunk() {
        let big = ReviewDiscardPlan(items: [.init(path: "a", wholeFile: false, toTrash: false, size: 1_000_001)])
        XCTAssertTrue(big.asks); XCTAssertFalse(big.undoable)
        XCTAssertTrue(big.detail.contains("cannot be undone"))
    }

    func testBothStringsOfEveryFileCountTowardsTheEntryCap() {
        XCTAssertTrue(ReviewUndoLimits.canUndoDiscard(sizes: [1_000_000, 1_000_000]), "2 MB + 2 MB")
        XCTAssertFalse(ReviewUndoLimits.canUndoDiscard(sizes: [1_000_000, 1_000_000, 1]), "a third byte is over 4 MB")
        let plan = ReviewDiscardPlan(items: (0..<3).map { .init(path: "f\($0)", wholeFile: false, toTrash: false, size: 900_000) })
        XCTAssertFalse(plan.undoable, "3 x 1.8 MB")
    }

    func testTrashItemsNeedNoKeptBytesAndSayTheyMove() {
        let plan = ReviewDiscardPlan(items: [.init(path: "new.txt", wholeFile: true, toTrash: true, size: 50_000_000)])
        XCTAssertTrue(plan.undoable); XCTAssertTrue(plan.asks); XCTAssertTrue(plan.movesToTrash)
        XCTAssertTrue(plan.detail.contains("Trash"))
    }
}

/// Which tabs are the review's files, and which paths a read has not caught up with.
final class ReviewTabPathsTests: XCTestCase {
    /// `/link` is `/work/tree`: only folders are resolved.
    private func resolve(_ path: String) -> String { path.hasPrefix("/link") ? "/work/tree" + path.dropFirst(5) : path }

    func testATabOpenedThroughALinkedRootIsTheSameFileAsTheWorktreesOwn() {
        let tabs: [(machine: String?, absolute: String)] = [("m", "/link/src/a.txt"), (nil, "/link/src/b.txt"), (nil, "/work/tree/src/c.txt"), (nil, "/elsewhere/d.txt")]
        XCTAssertEqual(ReviewTabPaths.paths(in: "/work/tree", machine: nil, tabs: tabs, resolve: resolve), ["src/b.txt", "src/c.txt"])
        XCTAssertEqual(ReviewTabPaths.paths(in: "/link", machine: "m", tabs: tabs, resolve: resolve), ["src/a.txt"], "the machine counts, and the root resolves too")
    }

    func testTheSameFileComparesByCanonicalKey() {
        XCTAssertTrue(ReviewTabPaths.isSameFile(tab: (nil, "/link/x/a.txt"), root: "/work/tree", machine: nil, path: "x/a.txt", resolve: resolve))
        XCTAssertFalse(ReviewTabPaths.isSameFile(tab: (nil, "/link/x/a.txt"), root: "/work/tree", machine: nil, path: "x/b.txt", resolve: resolve))
        XCTAssertFalse(ReviewTabPaths.isSameFile(tab: ("m", "/link/x/a.txt"), root: "/work/tree", machine: nil, path: "x/a.txt", resolve: resolve))
    }

    func testStalenessNamesPathsUntilARead() {
        var stale = ReviewStaleness()
        XCTAssertTrue(stale.isEmpty)
        XCTAssertTrue(stale.add(["a"])); XCTAssertFalse(stale.add(["a"]))
        XCTAssertTrue(stale.contains("a")); XCTAssertFalse(stale.contains("b"))
        XCTAssertTrue(stale.add(nil)); XCTAssertTrue(stale.contains("anything"))
        XCTAssertFalse(stale.add(["c"]), "all is stale already")
        var other = ReviewStaleness(); other.add(["z"])
        var merged = ReviewStaleness(); merged.formUnion(other)
        XCTAssertTrue(merged.contains("z"))
    }
}
