import XCTest
@testable import wooloo

/// Keep Mine (#451): what the status bar says, and what the store remembers and asks.
final class EditorKeepMineTextTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_000)
    private let time: (Date) -> String = { _ in "12:03" }

    func testTheMessageSaysWhenAndNamesNobody() {
        XCTAssertEqual(EditorKeepMine.text(changedAt: at, time: time), "Unsaved · will overwrite the disk version from 12:03")
        XCTAssertEqual(EditorKeepMine.shortText(changedAt: at, time: time), "Overwrites disk · 12:03")
        XCTAssertTrue(EditorKeepMine.accessibilityLabel(changedAt: at, time: time).contains("12:03"))
    }

    func testItShowsWhileTheTabKeepsEditsOverAVersionAndStillHasThem() {
        let kept = EditorKeptEdits(overVersion: "v2", keptAt: at, changedAt: at)
        XCTAssertTrue(EditorKeepMine.shows(kept: kept, isDirty: true))
        XCTAssertFalse(EditorKeepMine.shows(kept: kept, isDirty: false), "nothing left to lose")
        XCTAssertFalse(EditorKeepMine.shows(kept: nil, isDirty: true))
    }

    func testItHoldsOnlyOverTheVersionItWasKeptOver() {
        let kept = EditorKeptEdits(overVersion: "v2", keptAt: at, changedAt: at)
        XCTAssertTrue(EditorKeepMine.holds(kept, diskVersion: "v2"))
        XCTAssertFalse(EditorKeepMine.holds(kept, diskVersion: "v3"), "the file changed again")
        XCTAssertFalse(EditorKeepMine.holds(kept, diskVersion: nil), "current or deleted")
    }
}

#if os(macOS)
@MainActor
final class EditorKeepMineStoreTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var store: WorkspaceDocumentStore!
    private var now = Date(timeIntervalSince1970: 7_000)

    override func setUp() async throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\ntwo\nthree\n"])
        store = WorkspaceDocumentStore()
        store.clock = { [unowned self] in now }
    }

    override func tearDown() async throws {
        store = nil
        sandbox.tearDown()
    }

    private func wait(_ message: String, until condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), message)
    }

    private var document: WorkspaceDocument { store.documents.first { $0.path == "a.txt" }! }
    private var index: Int { store.documents.firstIndex { $0.path == "a.txt" }! }

    /// The tab is open with edits and the file is written on disk: the check marks it changed.
    private func openWithEditsOverAChange(disk: String = "agent\n") async throws {
        store.open(.file, path: "a.txt", at: repo)
        await wait("read") { self.store.documents.first { $0.path == "a.txt" }?.version != nil }
        store.documents[index].text = "mine\n"
        now = now.addingTimeInterval(1)
        try sandbox.write(["a.txt": disk], in: "repo")
        await store.checkDisk(at: repo.identity).value
        await wait("marked changed") { self.document.diskState.changedVersion != nil }
    }

    func testChangedAtIsWhenTheChangeWasDetectedAndDoesNotMoveWhileTheSameVersionIsOnDisk() async throws {
        try await openWithEditsOverAChange()
        let detected = document.diskChangedAt
        XCTAssertEqual(detected, now)
        now = now.addingTimeInterval(30)
        await store.checkDisk(at: repo.identity).value
        XCTAssertEqual(document.diskChangedAt, detected, "the same version is still on disk")
    }

    func testKeepMineHidesTheBannerButLeavesTheTabChangedAndRemembersTheVersion() async throws {
        try await openWithEditsOverAChange()
        let version = try XCTUnwrap(document.diskState.changedVersion)
        let detected = try XCTUnwrap(document.diskChangedAt)
        now = now.addingTimeInterval(5)
        store.keepEdits(document.id)
        let kept = try XCTUnwrap(document.kept)
        XCTAssertEqual(kept.overVersion, version)
        XCTAssertEqual(kept.keptAt, now)
        XCTAssertEqual(kept.changedAt, detected)
        XCTAssertEqual(document.diskState, .changed(version: version), "the tab does not believe the disk is what it read")
        XCTAssertNotEqual(document.version, version)
        XCTAssertEqual(document.text, "mine\n", "the edits stay")
    }

    func testKeepMineThenSaveAsksBeforeOverwritingAndWritesNothing() async throws {
        try await openWithEditsOverAChange()
        store.keepEdits(document.id)
        store.save(document.id)
        XCTAssertTrue(document.asksToOverwrite, "the existing question")
        XCTAssertEqual(document.overwriteVersion, document.diskState.changedVersion)
        XCTAssertEqual(try String(contentsOfFile: sandbox.path("repo/a.txt"), encoding: .utf8), "agent\n", "nothing written yet")
        store.overwrite(document.id)
        await wait("saved") { self.document.savedText == "mine\n" && !self.document.isSaving }
        XCTAssertEqual(try String(contentsOfFile: sandbox.path("repo/a.txt"), encoding: .utf8), "mine\n")
        XCTAssertNil(document.kept, "a save forgets it")
        XCTAssertEqual(document.diskState, .current)
    }

    func testKeepMineThenAnotherWriteBringsTheBannerBackAndTheSaveAsksAboutTheNewerVersion() async throws {
        try await openWithEditsOverAChange()
        store.keepEdits(document.id)
        let first = try XCTUnwrap(document.diskState.changedVersion)
        now = now.addingTimeInterval(60)
        try sandbox.write(["a.txt": "agent again\n"], in: "repo")
        await store.checkDisk(at: repo.identity).value
        await wait("newer version") { self.document.diskState.changedVersion != first }
        XCTAssertNil(document.kept, "kept over a version that is no longer the disk's: the banner is back")
        XCTAssertEqual(document.diskChangedAt, now, "the time of the newer change")
        store.save(document.id)
        XCTAssertTrue(document.asksToOverwrite)
        XCTAssertEqual(document.overwriteVersion, document.diskState.changedVersion)
    }

    func testOverwriteWritesOnlyTheVersionItAskedAbout() async throws {
        try await openWithEditsOverAChange()
        store.keepEdits(document.id)
        store.save(document.id)
        let asked = try XCTUnwrap(document.overwriteVersion)
        try sandbox.write(["a.txt": "agent again\n"], in: "repo")
        await store.checkDisk(at: repo.identity).value
        await wait("newer version") { self.document.diskState.changedVersion != asked }
        store.overwrite(document.id)
        XCTAssertEqual(try String(contentsOfFile: sandbox.path("repo/a.txt"), encoding: .utf8), "agent again\n", "not overwritten")
        XCTAssertEqual(document.errorSource, .changedAgain)
    }

    func testKeepMineThenUndoingAllTheEditsReloadsAndForgetsIt() async throws {
        try await openWithEditsOverAChange()
        store.keepEdits(document.id)
        store.documents[index].text = document.savedText   // every edit undone
        await store.checkDisk(at: repo.identity).value
        await wait("reloaded") { self.document.savedText == "agent\n" }
        XCTAssertNil(document.kept)
        XCTAssertEqual(document.diskState, .current)
        XCTAssertEqual(document.text, "agent\n")
    }

    func testKeepMineWithoutEditsReloads() async throws {
        store.open(.file, path: "a.txt", at: repo)
        await wait("read") { self.store.documents.first { $0.path == "a.txt" }?.version != nil }
        store.documents[index].diskState = .changed(version: "x")   // a reload that failed leaves a clean tab marked
        store.keepEdits(document.id)
        await wait("reloaded") { self.document.diskState == .current }
        XCTAssertNil(document.kept)
    }

    func testAReloadForgetsIt() async throws {
        try await openWithEditsOverAChange()
        store.keepEdits(document.id)
        store.revert(document.id)
        await wait("reloaded") { self.document.savedText == "agent\n" }
        XCTAssertNil(document.kept)
    }
}
#endif
