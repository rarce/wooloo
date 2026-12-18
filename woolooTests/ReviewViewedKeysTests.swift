import XCTest
@testable import wooloo

final class ReviewViewedKeysTests: XCTestCase {
    private func key(_ path: String = "a.txt", head: String = "h1", content: String = "c1", root: String = "/w") -> ReviewViewedKey {
        ReviewViewedKey(root: root, path: path, headBlob: head, contentHash: content)
    }

    func testAMarkSurvivesAnythingThatLeavesHeadAndTheFileAlone() {
        var store = ReviewViewedStore()
        store.mark(key())
        // Staging a hunk changes neither the HEAD blob nor the working-tree bytes: the same key.
        XCTAssertTrue(store.isViewed(key()))
    }

    func testAnEditOrACommitResetsIt() {
        var store = ReviewViewedStore()
        store.mark(key())
        XCTAssertFalse(store.isViewed(key(content: "c2")), "The agent edited the file")
        XCTAssertFalse(store.isViewed(key(head: "h2")), "HEAD moved")
        XCTAssertFalse(store.isViewed(key(root: "/other")), "Another worktree")
    }

    func testAnEditThatComesBackToTheSameBytesIsViewedAgain() {
        var store = ReviewViewedStore()
        store.mark(key())
        XCTAssertFalse(store.isViewed(key(content: "c2")))
        XCTAssertTrue(store.isViewed(key(content: "c1")))
    }

    func testToggleAndCounter() {
        var store = ReviewViewedStore()
        let keys = (1...3).map { key("f\($0)") }
        XCTAssertTrue(store.toggle(keys[0]))
        XCTAssertTrue(store.toggle(keys[1]))
        XCTAssertFalse(store.toggle(keys[1]))
        XCTAssertEqual(store.viewedCount(in: keys), 1)
    }

    func testPruneDropsOnlyWhatAReadShowedStale() {
        var store = ReviewViewedStore()
        store.mark(key("a")); store.mark(key("b")); store.mark(key("c")); store.mark(key("x", root: "/other"))
        // This read computed a new key for a (edited), the same for b, and none for c (a failed hash batch).
        store.prune(root: "/w", computed: [key("a", content: "c2"), key("b")])
        XCTAssertFalse(store.isViewed(key("a")), "An edited file is not viewed")
        XCTAssertTrue(store.isViewed(key("b")))
        XCTAssertTrue(store.isViewed(key("c")), "A key that could not be computed forgets nothing")
        XCTAssertTrue(store.isViewed(key("x", root: "/other")), "Another worktree's marks are not touched")
    }

    func testASwitchOfScopeKeepsTheMarksOfFilesTheScopeDoesNotList() {
        var store = ReviewViewedStore()
        store.mark(key("a")); store.mark(key("b"))
        store.prune(root: "/w", computed: [key("a")])   // the new scope lists only a
        XCTAssertTrue(store.isViewed(key("a")))
        XCTAssertTrue(store.isViewed(key("b")))
    }

    func testAPathNoLongerChangedAnywhereLosesItsMarkWhenTheReadSaysSo() {
        var store = ReviewViewedStore()
        store.mark(key("a")); store.mark(key("gone"))
        store.prune(root: "/w", computed: [key("a")], absent: { $0 == "gone" })
        XCTAssertTrue(store.isViewed(key("a")))
        XCTAssertFalse(store.isViewed(key("gone")))
        XCTAssertNil(store.marks["/w"]?.first { ReviewViewedStore.path(of: $0) == "gone" })
        store.prune(root: "/w", computed: [key("a", content: "c9")], absent: { _ in true })
        XCTAssertNil(store.marks["/w"], "The root goes with its last mark")
    }

    func testTheFileKeepsOtherWorktreesMarksWhenOneIsSaved() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("review-viewed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json"))
        var first = ReviewViewedStore(); first.mark(key("a"))
        var second = ReviewViewedStore(); second.mark(key("x", root: "/other"))
        file.save(root: "/w", from: first)
        file.save(root: "/other", from: second)
        let loaded = file.load()
        XCTAssertTrue(loaded.isViewed(key("a")))
        XCTAssertTrue(loaded.isViewed(key("x", root: "/other")))
        let attributes = try FileManager.default.attributesOfItem(atPath: file.url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        first.unmark(key("a"))
        file.save(root: "/w", from: first)
        XCTAssertNil(file.load().marks["/w"])
        XCTAssertNotNil(file.load().marks["/other"])
    }

    private final class Reports: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: String) { lock.lock(); stored.append(line); lock.unlock() }
        var lines: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    private func scratchFile() -> (file: ReviewViewedFile, directory: URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("review-viewed-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json")), directory)
    }

    func testOnlyAMissingFileCountsAsEmpty() {
        let (file, directory) = scratchFile()
        defer { try? FileManager.default.removeItem(at: directory) }
        guard case .missing = file.readResult() else { return XCTFail("a file that is not there is missing") }
        var store = ReviewViewedStore(); store.mark(key("a"))
        file.save(root: "/w", from: store)
        XCTAssertTrue(file.load().isViewed(key("a")))
    }

    func testAFileThatCannotBeReadIsNotReplacedByAnEmptyOne() throws {
        let (file, directory) = scratchFile()
        defer { try? FileManager.default.removeItem(at: directory) }
        var other = ReviewViewedStore(); other.mark(key("x", root: "/other"))
        file.save(root: "/other", from: other)
        let original = try Data(contentsOf: file.url)
        try XCTSkipIf(getuid() == 0, "root reads a file whatever its mode")
        // A read that fails for any reason but "not there": no permission to read the file.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.url.path) }
        let reports = Reports()
        let saved = ReviewViewedFile.report
        ReviewViewedFile.report = { reports.add($0) }
        defer { ReviewViewedFile.report = saved }
        var mine = ReviewViewedStore(); mine.mark(key("a"))
        file.save(root: "/w", from: mine)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.url.path)
        XCTAssertEqual(try Data(contentsOf: file.url), original, "the other worktree's marks are untouched")
        XCTAssertEqual(reports.lines.count, 1, "and the skipped save is said")
    }

    func testAFileThatIsNotOursIsSetAsideAndThenMarksSave() throws {
        let (file, directory) = scratchFile()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not json".utf8).write(to: file.url)
        let reports = Reports()
        let saved = ReviewViewedFile.report
        ReviewViewedFile.report = { reports.add($0) }
        defer { ReviewViewedFile.report = saved }
        var mine = ReviewViewedStore(); mine.mark(key("a"))
        file.save(root: "/w", from: mine)
        XCTAssertTrue(file.load().isViewed(key("a")))
        XCTAssertEqual(try Data(contentsOf: file.url.appendingPathExtension("unreadable")), Data("not json".utf8),
                       "what was there is kept")
        XCTAssertEqual(reports.lines.count, 1)
    }

    func testADirectoryWhereTheFileShouldBeIsLeftAloneAndSaysSo() throws {
        let (file, directory) = scratchFile()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: false)
        let reports = Reports()
        let saved = ReviewViewedFile.report
        ReviewViewedFile.report = { reports.add($0) }
        defer { ReviewViewedFile.report = saved }
        var mine = ReviewViewedStore(); mine.mark(key("a"))
        file.save(root: "/w", from: mine)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue, "nothing replaced it")
        XCTAssertEqual(reports.lines.count, 1)
    }

    func testMergeKeepsWhatWasMarkedAndWhatTheFileHeld() {
        var mine = ReviewViewedStore(); mine.mark(key("a"))
        var theirs = ReviewViewedStore(); theirs.mark(key("b")); theirs.mark(key("x", root: "/other"))
        mine.merge(root: "/w", from: theirs)
        XCTAssertTrue(mine.isViewed(key("a")) && mine.isViewed(key("b")))
        XCTAssertNil(mine.marks["/other"], "another worktree's marks are the file's to keep")
        var empty = ReviewViewedStore()
        empty.merge(root: "/w", from: ReviewViewedStore())
        XCTAssertNil(empty.marks["/w"])
    }

    /// m2 of #394: a window whose load failed marks files, the file can be read again, and nothing is lost.
    func testAWindowWhoseLoadFailedSavesNothingUntilTheFileReadsAgainAndThenKeepsAllMarks() throws {
        let (file, directory) = scratchFile()
        defer { try? FileManager.default.removeItem(at: directory) }
        let reports = Reports()
        let saved = ReviewViewedFile.report
        ReviewViewedFile.report = { reports.add($0) }
        defer { ReviewViewedFile.report = saved }
        // Something that is not "not there" and cannot be read, in the file's place (works as root too).
        try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: false)
        guard case .unreadable = file.loadResult() else { return XCTFail("a directory cannot be read as the file") }
        var mine = ReviewViewedStore(); mine.mark(key("a"))
        XCTAssertFalse(file.recover(root: "/w", into: &mine), "still unreadable: no save")
        XCTAssertEqual(reports.lines.count, 1)
        XCTAssertTrue(mine.isViewed(key("a")), "the mark stays in memory")

        // The file comes back, with this worktree's earlier marks and another's.
        try FileManager.default.removeItem(at: file.url)
        var earlier = ReviewViewedStore(); earlier.mark(key("b"))
        file.save(root: "/w", from: earlier)
        var other = ReviewViewedStore(); other.mark(key("x", root: "/other"))
        file.save(root: "/other", from: other)

        XCTAssertTrue(file.recover(root: "/w", into: &mine))
        file.saveLater(root: "/w", from: mine)
        ReviewViewedFile.flush()
        let onDisk = file.load()
        XCTAssertTrue(onDisk.isViewed(key("a")) && onDisk.isViewed(key("b")), "the new mark and the old one")
        XCTAssertTrue(onDisk.isViewed(key("x", root: "/other")), "and the other worktree's")
    }

    func testQueuedSavesAreCoalescedAndNeverEraseAnotherRoot() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("review-viewed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json"))
        var store = ReviewViewedStore()
        for index in 0..<50 {
            store.mark(key("f\(index)"))
            file.saveLater(root: "/w", from: store)
        }
        var otherMarks = ReviewViewedStore()
        otherMarks.mark(key("x", root: "/other"))
        let other = otherMarks
        DispatchQueue.concurrentPerform(iterations: 8) { _ in file.saveLater(root: "/other", from: other) }
        ReviewViewedFile.flush()
        let loaded = file.load()
        XCTAssertEqual(loaded.marks["/w"]?.count, 50, "The last value of the worktree is the one written")
        XCTAssertEqual(loaded.marks["/other"]?.count, 1)
    }

    func testTheStoreRoundTripsThroughJSON() throws {
        var store = ReviewViewedStore()
        store.mark(key("dir/with space.txt"))
        let decoded = try JSONDecoder().decode(ReviewViewedStore.self, from: JSONEncoder().encode(store))
        XCTAssertEqual(decoded, store)
        XCTAssertTrue(decoded.isViewed(key("dir/with space.txt")))
    }

    func testTheCacheIsValidWhileTheEntryIsTheSame() {
        var cache = ReviewHashCache()
        cache.store("h", for: "a", signature: "M|1/1")
        XCTAssertEqual(cache.hash(for: "a", signature: "M|1/1"), "h")
        XCTAssertNil(cache.hash(for: "a", signature: "M|2/1"))
    }

    func testAnEditThatKeepsCountsAndSizeIsRehashedWhenTheFingerprintOrAnEventSaysSo() {
        var cache = ReviewHashCache()
        cache.store("h", for: "a", signature: "s"); cache.store("h2", for: "b", signature: "s")
        let signatures = ["a": "s", "b": "s"]
        XCTAssertEqual(cache.missing(signatures), [])
        cache.invalidate(["a"])                       // a local event named a
        XCTAssertEqual(cache.missing(signatures), ["a"])
        cache.invalidateAll()                         // an SSH fingerprint changed
        XCTAssertEqual(cache.missing(signatures), ["a", "b"])
    }
}
