import XCTest
@testable import wooloo

/// When the Git state is read (`SpaceGitPace`), with times given by hand.
final class SpaceGitPaceTests: XCTestCase {
    func testARepositoryChangeIsReadAtOnceAndFilesWaitForQuiet() {
        var pace = SpaceGitPace()
        XCTAssertNil(pace.deadline)
        pace.note(.files, at: 10)
        XCTAssertEqual(try XCTUnwrap(pace.deadline), 10.3, accuracy: 0.001)
        pace.note(.repository, at: 10.1)
        XCTAssertEqual(try XCTUnwrap(pace.deadline), 10.2, accuracy: 0.001)
        pace.note(.now, at: 10.1)
        XCTAssertEqual(try XCTUnwrap(pace.deadline), 10.12, accuracy: 0.001)
        pace.served()
        XCTAssertNil(pace.deadline)
    }

    func testFilesThatNeverStopChangingAreReadOnceEveryTwoSeconds() {
        var pace = SpaceGitPace()
        var reads = 0
        for tick in 0..<600 {
            let now = Double(tick) / 10
            pace.note(.files, at: now)
            if let deadline = pace.deadline, now >= deadline {
                pace.served()
                pace.didRead(until: now, cost: 0.1)
                reads += 1
            }
        }
        // Three times a second before #606, so 180.
        XCTAssertLessThanOrEqual(reads, 30)
        XCTAssertGreaterThanOrEqual(reads, 25)
    }

    func testReadsOfARepositoryThatNeverRestsLeaveRoom() {
        var pace = SpaceGitPace()
        pace.didRead(until: 10, cost: 0.1)
        pace.note(.repository, at: 10)
        XCTAssertEqual(try XCTUnwrap(pace.deadline), 10.5, accuracy: 0.001)
        pace.didRead(until: 10, cost: 4)
        XCTAssertEqual(try XCTUnwrap(pace.deadline), 11, accuracy: 0.001, "But never for long")
        pace.note(.now, at: 10)
        XCTAssertEqual(try XCTUnwrap(pace.deadline), 10.02, accuracy: 0.001, "Someone waits for it")
    }

    func testASlowMachineIsPolledLessOften() {
        var pace = SpaceGitPace()
        XCTAssertNil(pace.pollDeadline)
        pace.didRead(until: 100, cost: 0.1)
        XCTAssertEqual(pace.pollDeadline, 110)
        pace.didRead(until: 100, cost: 6)
        XCTAssertEqual(pace.pollDeadline, 118)
    }

    func testWhichEventsCallForARead() {
        func trigger(_ paths: String..., rescan: Bool = false) -> SpaceGitPace.Trigger? {
            WorkspaceEventFilter.gitTrigger(paths.map { .init(path: $0, requiresRescan: rescan) }, root: "/wt",
                                            gitPaths: ["/repo/.git/worktrees/wt", "/repo/.git"]) { $0.hasPrefix("build/") }
        }
        XCTAssertEqual(trigger("/repo/.git/worktrees/wt/HEAD"), .repository)
        XCTAssertEqual(trigger("/repo/.git/refs/heads/topic"), .repository)
        XCTAssertEqual(trigger("/repo/.git/FETCH_HEAD"), .repository)
        XCTAssertEqual(trigger("/repo/.git/packed-refs"), .repository)
        XCTAssertEqual(trigger("/repo/.git/config"), .repository)
        XCTAssertEqual(trigger("/repo/.git/worktrees/other/HEAD"), .repository, "The list of worktrees names its branch")
        XCTAssertEqual(trigger("/repo/.git/worktrees/other/index"), .files)
        XCTAssertEqual(trigger("/repo/.git/worktrees/wt/index"), .files)
        XCTAssertEqual(trigger("/wt/a.txt"), .files)
        XCTAssertEqual(trigger("/wt/a.txt", "/repo/.git/refs/heads/topic"), .repository)
        XCTAssertEqual(trigger("/wt/.git"), .repository, "A repository was made here")
        XCTAssertEqual(trigger("/wt", rescan: true), .repository)
        XCTAssertNil(trigger("/wt/build/out.o"))
        XCTAssertNil(trigger("/repo/.git/objects/ab/cdef", "/repo/.git/worktrees/wt/index.lock"))
        XCTAssertNil(trigger("/elsewhere/a.txt"))
    }
}

/// `SpaceGitStore` with reads that the tests answer.
@MainActor
final class SpaceGitStoreTests: XCTestCase {
    @MainActor
    private final class Reads {
        private(set) var folders: [String] = []
        private(set) var reused: [Bool] = []
        private var waiting: [CheckedContinuation<SpaceGitReading, Never>] = []

        func read(_ location: WorkspaceFileLocation, _ reusingRecent: Bool) async -> SpaceGitReading {
            folders.append(location.root)
            reused.append(reusingRecent)
            return await withCheckedContinuation { waiting.append($0) }
        }

        var running: Int { waiting.count }

        func answer(_ reading: SpaceGitReading) async {
            for _ in 0..<400 where waiting.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
            guard !waiting.isEmpty else { return XCTFail("Nothing was read") }
            waiting.removeFirst().resume(returning: reading)
            for _ in 0..<20 { await Task.yield() }
        }
    }

    private struct Failure: LocalizedError { var errorDescription: String? { "The line is down" } }

    private let reads = Reads()
    private let center = NotificationCenter()
    private lazy var store = SpaceGitStore(read: { [reads] in await reads.read($0, $1) }, patience: 0.3, notifications: center)

    private func space(_ root: String, id: String = "w1", machine: String? = nil) -> WorkspaceFileLocation {
        WorkspaceFileLocation(machine: machine.map { HerdrMachineProfile(id: $0, label: $0, target: $0, session: "default", enabled: true) },
                              session: "test", workspaceID: id, workspaceLabel: id, root: root)
    }

    private func state(_ branch: String, root: String = "/repo", ahead: Int = 0) -> SpaceGitReading {
        SpaceGitReading(status: .success(WorkspaceBranchStatus(branch: branch, shortHead: "1234567", upstream: "origin/" + branch,
                                                               ahead: ahead, behind: 0, remotes: ["origin"])),
                        repository: .success(WorkspaceRepositoryListing(branches: [], worktrees: [], root: root)))
    }

    private let failed = SpaceGitReading(status: .failure(Failure()), repository: .failure(Failure()))

    /// Long enough for anything that was due to have started.
    private func settle(_ seconds: Double = 0.15) async { try? await Task.sleep(for: .seconds(seconds)) }

    func testRefreshesDuringAReadGiveOneMoreAndDropNothing() async {
        let lease = store.lease(space("/repo"))
        await reads.answer(state("one"))
        XCTAssertEqual(lease.value?.status?.branch, "one")
        store.changed(at: space("/repo"), .now)
        await settle()
        XCTAssertEqual(reads.running, 1)
        for _ in 0..<5 { store.changed(at: space("/repo"), .now) }
        await settle()
        XCTAssertEqual(reads.running, 1, "One read at a time")
        await reads.answer(state("two"))
        XCTAssertEqual(lease.value?.status?.branch, "two", "Its answer counts, although another read was asked for")
        await reads.answer(state("three"))
        XCTAssertEqual(lease.value?.status?.branch, "three")
        await settle()
        XCTAssertEqual(reads.folders.count, 3)
    }

    func testTwoWindowsAndTwoSpacesOfOneFolderShareOneRead() async {
        let first = store.lease(space("/repo", id: "w1"))
        let second = store.lease(space("/repo", id: "w2"))
        await reads.answer(state("main"))
        XCTAssertEqual(first.value, second.value)
        XCTAssertEqual(second.value?.status?.branch, "main")
        await settle()
        XCTAssertEqual(reads.folders, ["/repo"])
    }

    func testTheSamePathOnTwoMachinesIsTwoStates() async {
        let here = store.lease(space("/repo"))
        await reads.answer(state("main"))
        let there = store.lease(space("/repo", machine: "dev@box"))
        XCTAssertNil(there.value)
        await reads.answer(state("other"))
        XCTAssertEqual(here.value?.status?.branch, "main")
        XCTAssertEqual(there.value?.status?.branch, "other")
        let spelled = store.lease(space("/repo", machine: "ssh://dev@BOX:22"))
        XCTAssertEqual(spelled.value?.status?.branch, "other", "Another spelling of one machine")
    }

    func testASubfolderAndASymbolicLinkJoinTheirWorktree() async {
        let top = store.lease(space("/repo", id: "w1"))
        await reads.answer(state("main"))
        let folder = store.lease(space("/repo/docs", id: "w2"))
        await reads.answer(state("main", ahead: 1))
        XCTAssertEqual(top.value?.status?.ahead, 1, "The read of one is the other's too")
        let link = store.lease(space("/link", id: "w3"))
        await reads.answer(state("main", ahead: 2))
        XCTAssertEqual([top, folder, link].map { $0.value?.status?.ahead }, [2, 2, 2])
        let before = reads.folders.count
        store.changed(at: space("/repo"), .now)
        store.changed(at: space("/repo/docs"), .now)
        await settle()
        await reads.answer(state("topic"))
        XCTAssertEqual([top, folder, link].map { $0.value?.status?.branch }, ["topic", "topic", "topic"])
        await settle()
        XCTAssertEqual(reads.folders.count, before + 1)
    }

    func testAFolderThatIsNoLongerOfTheWorktreeLeavesIt() async {
        let top = store.lease(space("/repo", id: "w1"))
        await reads.answer(state("main"))
        let folder = store.lease(space("/repo/docs", id: "w2"))
        await reads.answer(state("main"))
        // It became a repository of its own.
        folder.askAgain()
        await reads.answer(state("docs", root: "/repo/docs"))
        XCTAssertEqual(folder.value?.status?.branch, "docs")
        XCTAssertEqual(top.value?.status?.branch, "main")
        await reads.answer(state("main", ahead: 3))
        XCTAssertEqual(top.value?.status?.ahead, 3, "The others are read again")
        XCTAssertEqual(folder.value?.status?.ahead, 0)
    }

    func testAFolderThatWasDeletedDoesNotFailForTheOthers() async {
        let top = store.lease(space("/repo", id: "w1"))
        await reads.answer(state("main"))
        let folder = store.lease(space("/repo/docs", id: "w2"))
        await reads.answer(state("main"))
        folder.askAgain()
        await reads.answer(failed)
        XCTAssertFalse(folder.isConfirmed)
        XCTAssertTrue(top.isConfirmed)
        XCTAssertEqual(top.freshness, .current)
    }

    /// A line that drops fails for the subfolder's Space as for the others: it keeps its branch, and joins them again after.
    func testAFailureInASubfolderKeepsItsStateToo() async {
        let row = store.lease(space("/repo", id: "w1"), onlyWatches: true)
        let bar = store.lease(space("/repo/docs", id: "w2"))
        await reads.answer(state("main", ahead: 1))
        XCTAssertEqual(row.liveStatus?.ahead, 1)
        bar.askAgain()
        await reads.answer(failed)
        XCTAssertEqual(bar.value?.status?.branch, "main")
        XCTAssertEqual(bar.value?.repository?.root, "/repo")
        guard case .failed("The line is down", since: .some) = bar.freshness else { return XCTFail("\(bar.freshness)") }
        XCTAssertFalse(bar.isConfirmed)
        bar.askAgain()
        await reads.answer(state("topic"))
        XCTAssertEqual(bar.freshness, .current)
        XCTAssertTrue(bar.isConfirmed)
        XCTAssertEqual(row.liveStatus?.branch, "topic")
    }

    func testAFailureKeepsTheStateAndSaysWhenItWasRead() async throws {
        let lease = store.lease(space("/repo"))
        XCTAssertFalse(lease.isConfirmed, "Nothing may be changed before a read")
        await reads.answer(state("main"))
        XCTAssertTrue(lease.isConfirmed)
        lease.askAgain()
        await reads.answer(failed)
        XCTAssertEqual(lease.value?.status?.branch, "main")
        guard case .failed("The line is down", since: let date?) = lease.freshness else { return XCTFail("\(lease.freshness)") }
        XCTAssertLessThan(abs(date.timeIntervalSinceNow), 5)
        XCTAssertNotNil(lease.repositoryError)
        XCTAssertFalse(lease.isConfirmed)
        XCTAssertNil(lease.liveStatus, "The list goes back to Herdr's")
        lease.askAgain()
        await reads.answer(state("topic"))
        XCTAssertEqual(lease.freshness, .current)
        XCTAssertNil(lease.repositoryError)
        XCTAssertTrue(lease.isConfirmed)
    }

    func testAnAnswerThatTakesLongSaysHowOldTheStateIs() async {
        let lease = store.lease(space("/repo"))
        await reads.answer(state("main"))
        lease.askAgain()
        await settle(0.1)
        XCTAssertEqual(lease.freshness, .current)
        await settle(0.4)
        guard case .late = lease.freshness else { return XCTFail("\(lease.freshness)") }
        XCTAssertTrue(lease.isConfirmed, "A slow repository can still be used")
        await reads.answer(state("main"))
        XCTAssertEqual(lease.freshness, .current)
        // As over SSH, where the listing's batch brings it.
        store.expectsAnswer(at: space("/repo"))
        await settle(0.5)
        guard case .late = lease.freshness else { return XCTFail("\(lease.freshness)") }
        XCTAssertEqual(reads.running, 0)
    }

    func testAWindowThatCannotBeSeenReadsNothingAndReadsOnceWhenItIs() async {
        let lease = store.lease(space("/repo"))
        await reads.answer(state("main"))
        lease.isVisible = false
        let before = reads.folders.count
        for _ in 0..<3 { store.changed(at: space("/repo"), .now) }
        await settle()
        XCTAssertEqual(reads.folders.count, before)
        XCTAssertEqual(lease.freshness, .current, "Nobody waits")
        lease.isVisible = true
        await reads.answer(state("topic"))
        await settle()
        XCTAssertEqual(reads.folders.count, before + 1)
        XCTAssertEqual(lease.value?.status?.branch, "topic")
    }

    func testAnOperationWaitsForAReadThatStartedAfterItAlsoWhenHidden() async {
        let lease = store.lease(space("/repo"))
        await reads.answer(state("main"))
        lease.askAgain()
        await settle()
        lease.isVisible = false
        var refreshed = false
        let waiting = Task {
            await lease.refresh()
            refreshed = true
        }
        await settle()
        await reads.answer(state("before"))
        XCTAssertFalse(refreshed, "That read started before")
        await reads.answer(state("after"))
        await waiting.value
        XCTAssertEqual(lease.value?.status?.branch, "after")
    }

    func testSomeoneWhoWaitsIsAnsweredAfterTheLastLeaseWent() async {
        let lease = store.lease(space("/repo"))
        await reads.answer(state("main"))
        let waiting = Task { await lease.refresh() }
        await settle()
        lease.release()
        await reads.answer(state("main"))
        await waiting.value
    }

    func testGitOperationsAreReadEverywhereAndTheIndexOfOneSpaceIsNot() async {
        let one = store.lease(space("/one"))
        await reads.answer(state("main", root: "/one"))
        let two = store.lease(space("/two"))
        await reads.answer(state("main", root: "/two"))
        center.post(name: WorkspaceFiles.repositoryDidChange, object: "a Space")
        await settle()
        XCTAssertEqual(reads.folders.count, 2)
        center.post(name: WorkspaceFiles.repositoryDidChange, object: nil)
        await settle()
        XCTAssertEqual(Set(reads.folders.suffix(2)), ["/one", "/two"])
        XCTAssertEqual(reads.running, 2)
        withExtendedLifetime((one, two)) {}
    }

    func testTheListWatchesAndNeverReads() async {
        var changes = 0
        let row = store.lease(space("/repo"), onlyWatches: true) { changes += 1 }
        store.changed(at: space("/repo"), .now)
        await settle()
        XCTAssertEqual(reads.folders, [])
        XCTAssertNil(row.liveStatus)
        let bar = store.lease(space("/repo"))
        await reads.answer(state("main", ahead: 2))
        XCTAssertEqual(row.liveStatus?.ahead, 2)
        let before = changes
        bar.askAgain()
        await reads.answer(state("main", ahead: 2))
        XCTAssertEqual(changes, before, "An equal answer redraws nothing")
        bar.isVisible = false
        XCTAssertNil(row.liveStatus, "Nobody keeps it up to date")
        XCTAssertGreaterThan(changes, before)
    }

    func testAKeptStateShowsAtOnceAndIsConfirmedByARead() async {
        var lease: SpaceGitLease? = store.lease(space("/repo"))
        await reads.answer(state("main"))
        lease?.release()
        lease = store.lease(space("/repo"))
        XCTAssertEqual(lease?.value?.status?.branch, "main")
        XCTAssertEqual(lease?.isConfirmed, false)
        await reads.answer(state("main"))
        XCTAssertEqual(lease?.isConfirmed, true)
    }

    func testOnlyTheLastStatesAreKept() async {
        for index in 0...SpaceGitStore.kept {
            let lease = store.lease(space("/r\(index)"))
            await reads.answer(state("main", root: "/r\(index)"))
            lease.release()
        }
        XCTAssertNil(store.lease(space("/r0"), onlyWatches: true).value)
        XCTAssertNotNil(store.lease(space("/r1"), onlyWatches: true).value)
    }

    func testADroppedLeaseEndsByItself() async {
        var lease: SpaceGitLease? = store.lease(space("/repo"))
        await reads.answer(state("main"))
        XCTAssertNotNil(lease)
        lease = nil
        await settle()
        store.changed(at: space("/repo"), .now)
        await settle()
        XCTAssertEqual(reads.folders.count, 1)
    }

    func testTheListingsBatchIsReusedAndWhatChangedHereIsNot() async {
        let remote = space("/repo", machine: "box")
        let lease = store.lease(remote)
        await reads.answer(state("main"))
        store.changed(at: remote, .now, reusingRecent: true)
        await reads.answer(state("main"))
        store.changed(at: remote, .now, reusingRecent: true)
        store.changed(at: remote, .repository)
        await reads.answer(state("main"))
        XCTAssertEqual(reads.reused, [true, true, false])
        withExtendedLifetime(lease) {}
    }

    /// A subfolder can become a repository of its own, which only a read of it tells.
    func testEverySubfolderThatAskedIsRead() async {
        let top = store.lease(space("/repo", id: "w1"))
        await reads.answer(state("main"))
        let docs = store.lease(space("/repo/docs", id: "w2")), web = store.lease(space("/repo/web", id: "w3"))
        await reads.answer(state("main"))
        await reads.answer(state("main"))
        await settle(0.6)
        while reads.running > 0 { await reads.answer(state("main")) }
        let before = reads.folders.count
        // The top one asks last, and is served by the read of any other.
        for folder in ["/repo/docs", "/repo/web", "/repo"] { store.changed(at: space(folder), .repository) }
        await reads.answer(state("main"))
        await reads.answer(state("main"))
        await settle(0.7)
        XCTAssertEqual(reads.folders.dropFirst(before).sorted(), ["/repo/docs", "/repo/web"])
        // Files alone don't make another repository: one read is enough.
        for folder in ["/repo/docs", "/repo/web", "/repo"] { store.changed(at: space(folder), .files) }
        await reads.answer(state("main"))
        await settle(0.7)
        XCTAssertEqual(reads.folders.count, before + 3)
        withExtendedLifetime((top, docs, web)) {}
    }

    /// Where a folder belonged when it was last shown may no longer be so.
    func testASubfolderShownAgainIsReadBeforeItIsTrusted() async {
        let top = store.lease(space("/repo", id: "w1"))
        await reads.answer(state("main"))
        var docs = store.lease(space("/repo/docs", id: "w2"))
        await reads.answer(state("main"))
        XCTAssertTrue(docs.isConfirmed)
        docs.release()
        var changes = 0
        docs = store.lease(space("/repo/docs", id: "w2")) { changes += 1 }
        XCTAssertEqual(docs.value?.status?.branch, "main")
        XCTAssertFalse(docs.isConfirmed)
        XCTAssertTrue(top.isConfirmed)
        // The end of the lease before is told too.
        await settle()
        changes = 0
        await reads.answer(state("main"))
        XCTAssertEqual(reads.folders.last, "/repo/docs")
        XCTAssertTrue(docs.isConfirmed)
        XCTAssertEqual(changes, 1, "An equal answer still turns the operations on")
        docs.release()
        docs = store.lease(space("/repo/docs", id: "w2"))
        await reads.answer(state("nested", root: "/repo/docs"))
        XCTAssertEqual(docs.value?.status?.branch, "nested")
        XCTAssertEqual(top.value?.status?.branch, "main")
    }

    /// What was read before the window was hidden may be of another branch.
    func testAWindowSeenAgainConfirmsNothingUntilItIsRead() async {
        let row = store.lease(space("/repo"), onlyWatches: true)
        let bar = store.lease(space("/repo"))
        await reads.answer(state("main"))
        bar.isVisible = false
        bar.isVisible = true
        XCTAssertEqual(bar.value?.status?.branch, "main")
        XCTAssertFalse(bar.isConfirmed)
        XCTAssertNil(row.liveStatus)
        await reads.answer(state("topic"))
        XCTAssertTrue(bar.isConfirmed)
        XCTAssertEqual(row.liveStatus?.branch, "topic")
        // Another window kept it up to date.
        let other = store.lease(space("/repo"))
        bar.isVisible = false
        bar.isVisible = true
        XCTAssertTrue(bar.isConfirmed)
        withExtendedLifetime(other) {}
    }

    func testASubfolderOverSSHIsAskedAgainAfterAFailure() async {
        store = SpaceGitStore(read: { [reads] in await reads.read($0, $1) }, pollInterval: 0.2, notifications: center)
        let row = store.lease(space("/repo", id: "w1", machine: "box"), onlyWatches: true)
        let bar = store.lease(space("/repo/docs", id: "w2", machine: "box"))
        await reads.answer(state("main"))
        await reads.answer(failed)
        XCTAssertFalse(bar.isConfirmed)
        await reads.answer(state("topic"))
        XCTAssertEqual(bar.value?.status?.branch, "topic")
        XCTAssertTrue(bar.isConfirmed)
        withExtendedLifetime(row) {}
    }

    /// On a slow machine the listing's batch takes longer than the time between polls.
    func testNothingIsAskedWhileABatchRunsAndItsCostCounts() async {
        store = SpaceGitStore(read: { [reads] in await reads.read($0, $1) }, pollInterval: 0.2, notifications: center)
        let remote = space("/repo", machine: "box")
        let bar = store.lease(remote)
        await reads.answer(state("main"))
        store.expectsAnswer(at: remote)
        await settle(0.6)
        XCTAssertEqual(reads.folders.count, 1)
        store.changed(at: remote, .now, reusingRecent: true)
        await reads.answer(state("main"))
        await settle(0.6)
        XCTAssertEqual(reads.reused, [true, true], "The next one is due after three times what the batch took")
        await reads.answer(state("main"))
        XCTAssertEqual(reads.reused.last, false)
        withExtendedLifetime(bar) {}
    }

    /// Git can hang for good on a volume that stopped answering.
    func testReadsThatHangOnThisMacDoNotHoldTheOthers() async {
        let hung = [store.lease(space("/r1")), store.lease(space("/r2"))]
        await settle()
        XCTAssertEqual(reads.running, 2)
        let healthy = store.lease(space("/r3"))
        await settle()
        XCTAssertEqual(reads.running, 3)
        for _ in 0..<3 { await reads.answer(failed) }
        withExtendedLifetime((hung, healthy)) {}
    }

    func testOneMachineIsAskedAboutTwoWorktreesAtATime() async {
        let leases = (0..<4).map { store.lease(space("/r\($0)", machine: "box")) }
        let here = store.lease(space("/r0"))
        await settle()
        XCTAssertEqual(reads.running, SpaceGitStore.readsPerMachine + 1, "This Mac doesn't wait for the other")
        for _ in 0..<5 { await reads.answer(failed) }
        XCTAssertEqual(reads.folders.count, 5)
        withExtendedLifetime((leases, here)) {}
    }

    func testADamagedIndexDoesNotHideTheBranches() async {
        let lease = store.lease(space("/repo"))
        await reads.answer(SpaceGitReading(status: .failure(Failure()), repository: state("main").repository))
        XCTAssertNil(lease.value?.status)
        XCTAssertNotNil(lease.value?.repository)
        XCTAssertNil(lease.repositoryError)
        XCTAssertEqual(lease.freshness, .failed("The line is down", since: nil))
    }
}
