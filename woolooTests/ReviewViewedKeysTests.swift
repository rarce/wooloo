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

    func testPruneDropsMarksNoChangedFileMatchesAndEmptyRoots() {
        var store = ReviewViewedStore()
        store.mark(key("a")); store.mark(key("b")); store.mark(key("x", root: "/other"))
        store.prune(root: "/w", keeping: [key("a")])
        XCTAssertTrue(store.isViewed(key("a")))
        XCTAssertFalse(store.isViewed(key("b")))
        XCTAssertTrue(store.isViewed(key("x", root: "/other")), "Another worktree's marks are not touched")
        store.prune(root: "/w", keeping: [])
        XCTAssertNil(store.marks["/w"])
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
