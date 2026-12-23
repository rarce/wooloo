import XCTest
import Combine
import CodeEditTextView
import SwiftUI
@testable import wooloo

/// Open document tabs against a disposable repository: preview tabs, loading, saving and closing.
@MainActor
final class WorkspaceDocumentStoreTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var store: WorkspaceDocumentStore!

    override func setUp() async throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "bee\n", "c.txt": "sea\n"])
        store = WorkspaceDocumentStore()
    }

    override func tearDown() async throws {
        store = nil
        sandbox.tearDown()
    }

    func testOpenCoreConnectionLoadsAndSavesItsDocuments() async throws {
        let destinations = HerdrDestinations()
        destinations.configureInitialSession(repo.session, backend: .core)
        let space = WoolooSpace(id: repo.workspaceID, label: repo.workspaceLabel, state: nil,
                                activeTabID: nil, worktreePath: repo.root)
        let model = WoolooSession(backend: .init(kind: .core, context: repo.session),
                                 capabilities: CoreSessionBackend.capabilities,
                                 spaces: [space], tabs: [], panes: [], agents: [], layouts: [],
                                 focusedSpaceID: space.id, focusedTabID: nil, focusedPaneID: nil)
        let location = try XCTUnwrap(WorkspaceFiles.location(in: model, spaceID: space.id,
                                                             session: repo.session, machine: nil))
        store.permitsBackgroundAccess = { destinations.canAccessFiles(at: $0) }
        XCTAssertFalse(destinations.canAccessFiles(at: repo))
        XCTAssertNotEqual(location.identity, repo.identity)

        store.showSpace(model.spaceKey(space.id))
        store.open(.file, path: "a.txt", at: location)
        await settle()
        let document = try XCTUnwrap(store.documents.first)
        XCTAssertEqual(document.text, "one\n")
        edit("a.txt", "saved by Core\n")
        store.save(document.id)
        await settle()
        XCTAssertEqual(try WorkspaceFiles.read("a.txt", at: repo).text, "saved by Core\n")

        destinations.configureInitialSession(repo.session)
        XCTAssertFalse(destinations.canAccessFiles(at: location))
        XCTAssertTrue(destinations.canAccessFiles(at: repo))
    }

    func testRestoredCoreDocumentRecoversBackendFromItsOriginalSpaceKey() throws {
        let space = "core:\(repo.session)|\(repo.workspaceID)"
        var oldDocument = WorkspaceDocument(space: space, location: repo, path: "a.txt", kind: .file)
        oldDocument.text = "unsaved draft"
        let oldSnapshot = try JSONEncoder().encode(WorkspaceDocumentSnapshot(oldDocument))
        let restored = try JSONDecoder().decode(WorkspaceDocumentSnapshot.self, from: oldSnapshot).document()
        XCTAssertEqual(restored.location.connectionContextID, "core:\(repo.session)")
        XCTAssertNotEqual(restored.location.identity, repo.identity)
        XCTAssertEqual(restored.text, oldDocument.text)
        XCTAssertEqual(restored.backupID, oldDocument.backupID)
    }

    func testClosedConnectionKeepsDirtyTextWithoutDiskChecksSavesOrReloads() async throws {
        let opened = await open("a.txt")
        let document = try XCTUnwrap(opened)
        edit("a.txt", "preserved draft")
        store.permitsBackgroundAccess = { _ in false }
        store.connectionAccessChanged()
        try sandbox.write(["a.txt": "changed while closed"], in: "repo")
        await store.checkDisk().value
        store.load(document.id)
        store.save(document.id)
        store.compareWithDisk(document.id)
        XCTAssertEqual(store.document(document.id)?.text, "preserved draft")
        XCTAssertEqual(store.document(document.id)?.savedText, "one\n")
        XCTAssertNil(store.diskComparison)
        XCTAssertFalse(store.document(document.id)?.isSaving ?? true)
        XCTAssertEqual(try WorkspaceFiles.read("a.txt", at: repo).text, "changed while closed")
        store.permitsBackgroundAccess = { _ in true }
        await store.checkDisk().value
        guard case .changed = store.document(document.id)?.diskState else { return XCTFail("Reopening resumes disk comparisons") }
    }

    func testClosingConnectionRevokesASaveQueuedForAWorkerSlot() async throws {
        let opened = await open("a.txt")
        let document = try XCTUnwrap(opened)
        edit("a.txt", "must not be sent after closing")
        for _ in 0..<BlockingWork.limit { try await BlockingWork.slots.acquire() }
        var holding = true
        defer { if holding { for _ in 0..<BlockingWork.limit { BlockingWork.slots.release() } } }
        store.save(document.id)
        await Task.yield()
        store.permitsBackgroundAccess = { _ in false }
        store.connectionAccessChanged()
        for _ in 0..<BlockingWork.limit { BlockingWork.slots.release() }
        holding = false
        await settle()
        XCTAssertEqual(try WorkspaceFiles.read("a.txt", at: repo).text, "one\n")
        XCTAssertEqual(store.document(document.id)?.text, "must not be sent after closing")
        XCTAssertTrue(store.document(document.id)?.isDirty == true)
    }

    func testReopeningResumesInitialReadBeforeOrAfterCancellationCompletes() async throws {
        for reopensBeforeCompletion in [false, true] {
            store = WorkspaceDocumentStore()
            for _ in 0..<BlockingWork.limit { try await BlockingWork.slots.acquire() }
            var holding = true
            defer { if holding { for _ in 0..<BlockingWork.limit { BlockingWork.slots.release() } } }
            store.open(.file, path: "a.txt", at: repo)
            let document = try XCTUnwrap(store.documents.first)
            await waitUntil("Initial read waits for a worker") { BlockingWork.slots.waiting > 0 }
            store.permitsBackgroundAccess = { _ in false }
            store.connectionAccessChanged()
            if reopensBeforeCompletion {
                store.permitsBackgroundAccess = { _ in true }
                store.connectionAccessChanged()
            }
            for _ in 0..<BlockingWork.limit { BlockingWork.slots.release() }
            holding = false
            await settle()
            if !reopensBeforeCompletion {
                XCTAssertNil(store.document(document.id)?.version)
                store.permitsBackgroundAccess = { _ in true }
                store.connectionAccessChanged()
                await settle()
            }
            let loaded = try XCTUnwrap(store.document(document.id))
            XCTAssertEqual(loaded.text, "one\n")
            XCTAssertEqual(loaded.version, WorkspaceFiles.gitBlobHash(Data("one\n".utf8)))
            XCTAssertNil(loaded.error)
            XCTAssertEqual(loaded.backupID, document.backupID)
            XCTAssertEqual(store.documents.count, 1)
        }
    }

    func testReopeningResumesCleanRestorationDeferredWhileConnectionWasClosed() async throws {
        let persistence = WorkspaceSessionPersistence(root: URL(fileURLWithPath: sandbox.path("deferred-restoration")))
        let space = "closed-connection|space"
        var clean = WorkspaceDocument(space: space, location: repo, path: "a.txt", kind: .file)
        clean.text = "old disk contents"
        clean.savedText = clean.text
        try await persistence.save(WorkspaceSessionSnapshot(space: space, documents: [WorkspaceDocumentSnapshot(clean)]))
        store = WorkspaceDocumentStore(persistence: persistence, backupDelay: 60_000_000_000, watchesOpenFiles: false)
        store.permitsBackgroundAccess = { _ in false }
        store.showSpace(space)
        await store.waitForRestoration()
        XCTAssertNil(store.documents.first?.version)
        store.permitsBackgroundAccess = { _ in true }
        store.connectionAccessChanged()
        await settle()
        XCTAssertEqual(store.documents.first?.text, "one\n")
        XCTAssertNotNil(store.documents.first?.version)
        XCTAssertNil(store.documents.first?.error)
    }

    func testResumingCancelledInitialReadPreservesEditsTypedWhileWaiting() async throws {
        for _ in 0..<BlockingWork.limit { try await BlockingWork.slots.acquire() }
        var holding = true
        defer { if holding { for _ in 0..<BlockingWork.limit { BlockingWork.slots.release() } } }
        store.open(.file, path: "a.txt", at: repo)
        let id = try XCTUnwrap(store.documents.first?.id)
        await waitUntil("Initial read waits for a worker") { BlockingWork.slots.waiting > 0 }
        edit("a.txt", "typed before closing")
        store.permitsBackgroundAccess = { _ in false }
        store.connectionAccessChanged()
        for _ in 0..<BlockingWork.limit { BlockingWork.slots.release() }
        holding = false
        await settle()
        store.permitsBackgroundAccess = { _ in true }
        store.connectionAccessChanged()
        await settle()
        XCTAssertEqual(store.document(id)?.text, "typed before closing")
        XCTAssertEqual(store.document(id)?.savedText, "one\n")
        XCTAssertNotNil(store.document(id)?.version)
        XCTAssertTrue(store.document(id)?.isDirty == true)
        store.save(id)
        await settle()
        XCTAssertEqual(try WorkspaceFiles.read("a.txt", at: repo).text, "typed before closing")
    }

    func testPreservedTextDraftsExcludeDeletedBinaryPreviewsButKeepTextAndUntitledBuffers() async throws {
        try ImageFixtures.data().write(to: URL(fileURLWithPath: repo.absolutePath("image.png")))
        try PDFFixtures.data().write(to: URL(fileURLWithPath: repo.absolutePath("document.pdf")))
        _ = await open("image.png")
        _ = await open("document.pdf")
        let openedDirty = await open("a.txt")
        let dirty = try XCTUnwrap(openedDirty)
        edit("a.txt", "dirty text")
        let openedDeleted = await open("b.txt")
        let deleted = try XCTUnwrap(openedDeleted)
        _ = await open("c.txt")
        let untitled = store.newUntitled(at: repo)
        for path in ["image.png", "document.pdf", "b.txt"] {
            try FileManager.default.removeItem(atPath: repo.absolutePath(path))
        }
        await store.checkDisk().value
        XCTAssertTrue(store.documents.first { $0.isImage }?.isDeletedOnDisk == true)
        XCTAssertTrue(store.documents.first { $0.isPDF }?.isDeletedOnDisk == true)
        XCTAssertNotNil(store.documents.first { $0.isImage }?.image)
        XCTAssertNotNil(store.documents.first { $0.isPDF }?.pdf)
        XCTAssertEqual(Set(store.preservedTextDrafts.map(\.id)), [dirty.id, deleted.id, untitled])
        XCTAssertEqual(store.preservedTextDrafts.first { $0.id == deleted.id }?.text, "bee\n")
    }

    func testReopeningDoesNotRestoreCancelledTabOverItsReplacement() async throws {
        for _ in 0..<BlockingWork.limit { try await BlockingWork.slots.acquire() }
        var holding = true
        defer { if holding { for _ in 0..<BlockingWork.limit { BlockingWork.slots.release() } } }
        store.open(.file, path: "a.txt", at: repo)
        let original = try XCTUnwrap(store.documents.first)
        await waitUntil("Original read waits for a worker") { BlockingWork.slots.waiting > 0 }
        store.permitsBackgroundAccess = { _ in false }
        store.connectionAccessChanged()
        XCTAssertTrue(store.close(original.id))
        store.open(.file, path: "a.txt", at: repo)
        let replacement = try XCTUnwrap(store.documents.first)
        XCTAssertNotEqual(replacement.backupID, original.backupID)
        store.permitsBackgroundAccess = { _ in true }
        store.connectionAccessChanged()
        for _ in 0..<BlockingWork.limit { BlockingWork.slots.release() }
        holding = false
        await settle()
        XCTAssertEqual(store.documents.count, 1)
        XCTAssertEqual(store.documents.first?.backupID, replacement.backupID)
        XCTAssertEqual(store.documents.first?.text, "one\n")
        XCTAssertNil(store.documents.first?.error)
    }

    func testConnectionAccessChangesDoNotAutomaticallyRetryOrdinaryReadErrors() async throws {
        let opened = await open("missing.txt")
        let missing = try XCTUnwrap(opened)
        XCTAssertNotNil(missing.error)
        try sandbox.write(["missing.txt": "now exists"], in: "repo")
        store.permitsBackgroundAccess = { _ in false }
        store.connectionAccessChanged()
        store.permitsBackgroundAccess = { _ in true }
        store.connectionAccessChanged()
        await settle()
        XCTAssertNotNil(store.document(missing.id)?.error)
        XCTAssertNil(store.document(missing.id)?.version)
        store.load(missing.id)
        await waitUntil("An explicit reload still succeeds") { store.document(missing.id)?.version != nil }
        XCTAssertEqual(store.document(missing.id)?.text, "now exists")
    }

    func testClosedConnectionDraftsRecoverWithoutReadingCleanFilesOrTheirHost() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/wooloo-draft-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = WorkspaceSessionPersistence(root: root)
        let space = "retired-profile|space"
        var dirty = WorkspaceDocument(space: space, location: repo, path: "a.txt", kind: .file)
        dirty.text = "unreachable host draft"
        dirty.savedText = "old"
        dirty.version = "old-version"
        var clean = WorkspaceDocument(space: space, location: repo, path: "b.txt", kind: .file)
        clean.text = "clean"
        clean.savedText = "clean"
        try await persistence.save(WorkspaceSessionSnapshot(space: space, documents: [WorkspaceDocumentSnapshot(dirty), WorkspaceDocumentSnapshot(clean)]))
        let recovery = WorkspaceDocumentStore(persistence: persistence, watchesOpenFiles: false)
        recovery.permitsBackgroundAccess = { _ in false }
        await recovery.recoverConnectionDrafts(in: [space])
        XCTAssertEqual(recovery.documents.map(\.text), ["unreachable host draft"])
        XCTAssertFalse(recovery.documents[0].isLoading)
        await recovery.recoverConnectionDrafts(in: [space])
        XCTAssertEqual(recovery.documents.count, 1)
        try await recovery.flushPersistence()
        let retained = try await persistence.restore(space)
        XCTAssertEqual(retained.session.documents.count, 2, "Recovery must not rewrite or discard the original clean tab inventory")
    }

    func testClosedConnectionRecoversIndependentFileBuffersWithUniqueIdentitiesAfterReopening() async throws {
        let root = URL(fileURLWithPath: sandbox.path("draft-recovery"))
        let persistence = WorkspaceSessionPersistence(root: root)
        let space = "retired-profile|space"
        var first = WorkspaceDocument(space: space, location: repo, path: "a.txt", kind: .file)
        first.text = "first window edit"
        first.savedText = "one\n"
        var second = first
        second.backupID = UUID()
        second.text = "second window edit"
        try await persistence.save(WorkspaceSessionSnapshot(space: space,
            documents: [WorkspaceDocumentSnapshot(first), WorkspaceDocumentSnapshot(second)]))
        let recovery = WorkspaceDocumentStore(persistence: persistence, backupDelay: 60_000_000_000, watchesOpenFiles: false)
        recovery.permitsBackgroundAccess = { _ in false }
        await recovery.recoverConnectionDrafts(in: [space])
        XCTAssertEqual(recovery.documents.count, 2)
        XCTAssertEqual(Set(recovery.documents.map(\.id)).count, 2)
        let draft = try XCTUnwrap(recovery.documents.first { $0.isUntitled })
        XCTAssertEqual(draft.originalPath, "a.txt")
        XCTAssertEqual(draft.backupID, second.backupID)
        XCTAssertEqual(recovery.document(draft.id)?.text, second.text)

        await recovery.recoverConnectionDrafts(in: [space])
        recovery.showSpace(space)
        await recovery.waitForRestoration()
        XCTAssertEqual(recovery.documents.count, 2, "Opening the connection must not recover the same backup again")
        XCTAssertEqual(Set(recovery.documents.map(\.id)).count, 2)
        XCTAssertEqual(Set(recovery.documents.map(\.backupID)), [first.backupID, second.backupID])
        XCTAssertEqual(Set(recovery.documents.map(\.text)), [first.text, second.text])
        try await recovery.flushPersistence()
        let restarted = WorkspaceDocumentStore(persistence: WorkspaceSessionPersistence(root: root),
            backupDelay: 60_000_000_000, watchesOpenFiles: false)
        restarted.showSpace(space)
        await restarted.waitForRestoration()
        XCTAssertEqual(restarted.documents.count, 2)
        XCTAssertEqual(Set(restarted.documents.map(\.id)).count, 2)
        XCTAssertEqual(Set(restarted.documents.map(\.text)), [first.text, second.text])
    }

    func testClosedConnectionContinuesRecoveringAfterInvalidDraftAndRetainsWarnings() async throws {
        let persistence = WorkspaceSessionPersistence(root: URL(fileURLWithPath: sandbox.path("draft-recovery")))
        let space = "retired-profile|space"
        var valid = WorkspaceDocument(space: space, location: repo, path: "a.txt", kind: .file)
        valid.text = "healthy dirty buffer"
        var invalid = WorkspaceDocumentSnapshot(valid)
        invalid.backupID = UUID()
        invalid.path = "../invalid.txt"
        try await persistence.save(WorkspaceSessionSnapshot(space: space,
            documents: [invalid, WorkspaceDocumentSnapshot(valid)]))
        let laterSpace = "another-retired-profile|space"
        var later = valid
        later.space = laterSpace
        later.backupID = UUID()
        later.text = "another healthy buffer"
        var anotherInvalid = invalid
        anotherInvalid.space = laterSpace
        anotherInvalid.backupID = UUID()
        anotherInvalid.location = WorkspaceFileLocation(machine: nil, session: "default", workspaceID: "w1",
                                                        workspaceLabel: "project", root: "relative-root")
        try await persistence.save(WorkspaceSessionSnapshot(space: laterSpace,
            documents: [anotherInvalid, WorkspaceDocumentSnapshot(later)]))
        let recovery = WorkspaceDocumentStore(persistence: persistence, watchesOpenFiles: false)
        recovery.permitsBackgroundAccess = { _ in false }
        await recovery.recoverConnectionDrafts(in: [space, laterSpace])
        XCTAssertEqual(Set(recovery.documents.map(\.text)), [valid.text, later.text])
        let warnings = try XCTUnwrap(recovery.persistenceError)
        XCTAssertTrue(warnings.contains("Invalid session root"))
        XCTAssertEqual(warnings.components(separatedBy: "\n").count, 2, "Report failures from both Spaces")
        XCTAssertTrue(recovery.documents.allSatisfy { !$0.isLoading })
        let retained = try await persistence.restore(space)
        XCTAssertEqual(retained.session.documents.count, 2, "The invalid backup remains available for recovery")
    }

    func testTabTitlesDistinguishHomonymousFilesWithTheirDiffs() {
        let documents = ["a/Config.swift", "b/Config.swift"].flatMap { path in
            [WorkspaceDocumentKind.file, .change].map { WorkspaceDocument(location: repo, path: path, kind: $0) }
        }
        let titles = documents.map { $0.tabTitle(among: documents) }
        XCTAssertEqual(Set(titles).count, 4)
        XCTAssertTrue(titles[0].contains("a"))
        XCTAssertTrue(titles[2].contains("b"))
        XCTAssertEqual(documents[0].tabTitle(among: [documents[0]]), "Config.swift")
    }

    /// Waits until no document is loading or saving.
    private func settle() async {
        await waitUntil("no document is loading or saving") { !store.documents.contains(where: { $0.isLoading || $0.isSaving }) }
        XCTAssertFalse(store.documents.contains { $0.isLoading || $0.isSaving }, "Documents did not settle")
    }

    private func open(_ path: String, _ kind: WorkspaceDocumentKind = .file, preview: Bool = false) async -> WorkspaceDocument? {
        store.open(kind, path: path, at: repo, preview: preview)
        await settle()
        return store.documents.first { $0.path == path && $0.kind == kind }
    }

    // MARK: The binding by id (#492)

    /// Three tabs, the first closed: the binding of the third, built before, still reads and writes the third.
    func testTheBindingByIdFollowsItsTabWhenAnEarlierTabIsClosed() async throws {
        let first = try await openTab("a.txt")
        let second = try await openTab("b.txt")
        let third = try await openTab("c.txt")
        XCTAssertEqual(store.documents.map(\.path), ["a.txt", "b.txt", "c.txt"])
        let binding = store.binding(for: third.id, backupID: third.backupID, hint: 2, fallback: third)
        XCTAssertTrue(store.close(first.id))
        XCTAssertEqual(store.documents.map(\.path), ["b.txt", "c.txt"], "the third is at index 1 now")
        XCTAssertEqual(binding.wrappedValue.path, "c.txt")
        binding.wrappedValue.findNoticeAt = Date(timeIntervalSince1970: 7)
        XCTAssertEqual(store.document(third.id)?.findNoticeAt, Date(timeIntervalSince1970: 7))
        XCTAssertNil(store.document(second.id)?.findNoticeAt, "the neighbour at the old index is not written")
    }

    /// A hint that points at another tab is not trusted: the tab is found by its `backupID`.
    func testTheBindingByIdIgnoresAHintThatPointsAtAnotherTab() async throws {
        let first = try await openTab("a.txt")
        _ = try await openTab("b.txt")
        let third = try await openTab("c.txt")
        let binding = store.binding(for: third.id, backupID: third.backupID, hint: 0, fallback: third)
        XCTAssertEqual(binding.wrappedValue.path, "c.txt", "the hint is the first tab, which is not it")
        binding.wrappedValue.findNoticeAt = Date(timeIntervalSince1970: 5)
        XCTAssertEqual(store.document(third.id)?.findNoticeAt, Date(timeIntervalSince1970: 5))
        XCTAssertNil(store.document(first.id)?.findNoticeAt)
        let outOfRange = store.binding(for: third.id, backupID: third.backupID, hint: 99, fallback: third)
        XCTAssertEqual(outOfRange.wrappedValue.path, "c.txt")
        let other = store.binding(for: third.id, backupID: UUID(), hint: 2, fallback: third)
        XCTAssertEqual(other.wrappedValue.findNoticeAt, nil, "a backupID no tab has gives the fallback")
        XCTAssertEqual(store.position(ofBackupID: third.backupID, hint: 0), 2)
    }

    /// The tab itself closed: a read gives the value known when the binding was made, with no crash.
    func testTheBindingByIdReadsItsFallbackAfterItsTabIsClosed() async throws {
        let only = try await openTab("a.txt")
        let binding = store.binding(for: only.id, backupID: only.backupID, hint: 0, fallback: only)
        XCTAssertTrue(store.close(only.id))
        XCTAssertTrue(store.documents.isEmpty)
        XCTAssertEqual(binding.wrappedValue.id, only.id)
        XCTAssertEqual(binding.wrappedValue.path, "a.txt")
    }

    /// A write to a closed tab changes nothing, in particular not the tab that took its place in the array.
    func testAWriteThroughTheBindingOfAClosedTabIsDropped() async throws {
        let first = try await openTab("a.txt")
        let second = try await openTab("b.txt")
        let binding = store.binding(for: first.id, backupID: first.backupID, hint: 0, fallback: first)
        XCTAssertTrue(store.close(first.id))
        let before = try XCTUnwrap(store.document(second.id))
        binding.wrappedValue.findNoticeAt = Date(timeIntervalSince1970: 9)
        binding.wrappedValue = first
        XCTAssertEqual(store.documents.count, 1)
        XCTAssertEqual(store.document(second.id)?.findNoticeAt, before.findNoticeAt)
        XCTAssertEqual(store.document(second.id)?.path, "b.txt")
        XCTAssertFalse(store.replace(first), "replace says that nothing was written")
    }

    /// `open`, unwrapped; the `await` stays outside `XCTUnwrap`'s autoclosure, which does not support concurrency.
    private func openTab(_ path: String) async throws -> WorkspaceDocument {
        let opened = await open(path)
        return try XCTUnwrap(opened)
    }

    private func edit(_ path: String, _ text: String) {
        guard let index = store.documents.firstIndex(where: { $0.path == path && $0.kind == .file }) else {
            return XCTFail("\(path) is not open")
        }
        store.documents[index].text = text
    }

    /// An editor's scroll reports name its document: closing a tab before it moves its index.
    func testScrollPositionsAreRecordedByDocumentNotByIndex() async throws {
        let openedA = await open("a.txt")
        let a = try XCTUnwrap(openedA)
        let openedB = await open("b.txt")
        let b = try XCTUnwrap(openedB)
        let openedC = await open("c.txt")
        let c = try XCTUnwrap(openedC)
        XCTAssertTrue(store.close(a.id))
        var changes = 0
        let watch = store.objectWillChange.sink { changes += 1 }
        let anchor = EditorScrollAnchor(offset: 2, dy: 1.5)
        store.recordScroll(c.id, position: CGPoint(x: 0, y: 40), anchor: anchor)
        XCTAssertEqual(changes, 1, "one change for both")
        store.recordScroll(c.id, position: CGPoint(x: 0, y: 40), anchor: anchor)
        XCTAssertEqual(changes, 1, "none when it did not move")
        store.recordScroll(a.id, position: CGPoint(x: 0, y: 80), anchor: nil)
        watch.cancel()
        XCTAssertEqual(store.document(c.id)?.scrollPosition, CGPoint(x: 0, y: 40))
        XCTAssertEqual(store.document(c.id)?.scrollAnchor, anchor)
        XCTAssertEqual(store.document(b.id)?.scrollPosition, .zero)
        XCTAssertNil(store.document(b.id)?.scrollAnchor)
    }

    private func settleComparison() async {
        await waitUntil("the comparison is read") { store.diskComparison?.isLoading != true }
        XCTAssertFalse(store.diskComparison?.isLoading == true)
    }

    func testComparisonCapturesBothSidesWithoutChangingSaveProtection() async throws {
        let opened = await open("a.txt")
        let document = try XCTUnwrap(opened)
        edit("a.txt", "my buffer\n")
        try sandbox.write(["a.txt": "external disk\n"], in: "repo")
        store.compareWithDisk(document.id)
        await settleComparison()
        let comparison = try XCTUnwrap(store.diskComparison)
        XCTAssertNil(comparison.error)
        XCTAssertEqual(comparison.disk, "external disk\n")
        XCTAssertEqual(comparison.buffer, "my buffer\n")
        XCTAssertTrue(comparison.patch.contains("-external disk"))
        XCTAssertTrue(comparison.patch.contains("+my buffer"))
        XCTAssertEqual(store.document(document.id)?.version, document.version)
        XCTAssertEqual(store.document(document.id)?.savedText, "one\n")
        XCTAssertEqual(store.document(document.id)?.text, "my buffer\n")
        try sandbox.write(["a.txt": "changed again\n"], in: "repo")
        edit("a.txt", "newer edits\n")
        XCTAssertEqual(comparison.source.snapshots?.old, "external disk\n")
        XCTAssertEqual(comparison.source.snapshots?.new, "my buffer\n")
        store.save(document.id)
        await settle()
        XCTAssertTrue(store.document(document.id)?.asksToOverwrite == true, "Compare cannot authorize an overwrite")
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "changed again\n")
        store.compareWithDisk(document.id)
        await settleComparison()
        XCTAssertEqual(store.diskComparison?.disk, "changed again\n")
        XCTAssertEqual(store.diskComparison?.buffer, "newer edits\n")
    }

    func testDismissedOrReplacedComparisonIgnoresLateResults() async throws {
        let opened = await open("a.txt")
        let document = try XCTUnwrap(opened)
        store.compareWithDisk(document.id)
        store.diskComparison = nil
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(store.diskComparison)
        store.compareWithDisk(document.id)
        edit("a.txt", "latest\n")
        store.compareWithDisk(document.id)
        await settleComparison()
        XCTAssertEqual(store.diskComparison?.buffer, "latest\n")
        XCTAssertTrue(store.close(document.id, force: true))
        XCTAssertNil(store.diskComparison)
    }

    func testComparisonFailureKeepsBufferAndUnsavedVersion() async throws {
        let opened = await open("a.txt")
        let document = try XCTUnwrap(opened)
        edit("a.txt", "my buffer\n")
        try sandbox.sh("rm a.txt", in: "repo")
        store.compareWithDisk(document.id)
        await settleComparison()
        XCTAssertNotNil(store.diskComparison?.error)
        XCTAssertEqual(store.document(document.id)?.text, "my buffer\n")
        XCTAssertEqual(store.document(document.id)?.version, document.version)
        let untitled = store.newUntitled(at: repo)
        store.diskComparison = nil
        store.compareWithDisk(untitled)
        XCTAssertNil(store.diskComparison)
    }

    func testComparisonPatchHandlesUnicodeNewlinesAndCleansTemporaryFiles() throws {
        let temp = URL(fileURLWithPath: sandbox.path("compare-tmp"))
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let patch = try WorkspaceFiles.comparisonPatch(disk: "é\r\nold", buffer: "é\r\nnew\n", path: "weird ' name.swift", temporaryRoot: temp)
        XCTAssertTrue(patch.contains("-old"))
        XCTAssertTrue(patch.contains("+new"))
        XCTAssertTrue(patch.contains("No newline at end of file"))
        XCTAssertEqual(try WorkspaceFiles.comparisonPatch(disk: "same", buffer: "same", path: "a.txt", temporaryRoot: temp), "")
        XCTAssertThrowsError(try WorkspaceFiles.comparisonPatch(disk: "a", buffer: "b", path: "../", temporaryRoot: temp))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temp.path), [])
    }

    func testOpeningLoadsTheFileAndActivatesIt() async throws {
        let documentOpened = await open("a.txt")
        let document = try XCTUnwrap(documentOpened)
        XCTAssertEqual(document.text, "one\n")
        XCTAssertEqual(document.savedText, "one\n")
        XCTAssertNotNil(document.version)
        XCTAssertFalse(document.isDirty)
        XCTAssertEqual(store.activeID, document.id)

        store.activeID = nil
        let reveal = WorkspaceDocumentReveal(line: 1, range: nil)
        store.open(.file, path: "a.txt", at: repo, reveal: reveal)
        XCTAssertEqual(store.documents.count, 1, "An open document is activated, not opened twice")
        XCTAssertEqual(store.activeID, document.id)
        XCTAssertEqual(store.documents[0].reveal, reveal)
    }

    /// A diff over the read limit is the typed outcome, and the tab opens on the review's placeholder, not an error
    /// banner (issue #395); any other failure keeps the banner.
    func testAChangeOverTheReadLimitOpensOnThePlaceholderAndNotAnError() async throws {
        try sandbox.write(["a.txt": String(repeating: "0123456789abcdef\n", count: 130_000)], in: "repo")
        let opened = await open("a.txt", .change)
        let change = try XCTUnwrap(opened)
        XCTAssertEqual(change.diffPlaceholder, "Too large to show (2 MB)")
        XCTAssertNil(change.error)
        XCTAssertFalse(change.isLoading)
    }

    func testChangesAndCommitsOpenAsDiffs() async throws {
        try sandbox.write(["a.txt": "two\n"], in: "repo")
        let changeOpened = await open("a.txt", .change)
        let change = try XCTUnwrap(changeOpened)
        XCTAssertTrue(change.patch.contains("+two"), change.patch)
        XCTAssertEqual(change.diffScope, .all)

        let head = try sandbox.sh("git rev-parse HEAD", in: "repo").trimmingCharacters(in: .newlines)
        store.open(.commit, path: "b.txt", at: repo, commit: head)
        await settle()
        let commit = try XCTUnwrap(store.documents.first { $0.kind == .commit })
        XCTAssertTrue(commit.text.contains("+bee"), commit.text)
        XCTAssertEqual(store.documents.count, 2)
    }

    func testMissingFilesShowAnError() async throws {
        let documentOpened = await open("missing.txt")
        let document = try XCTUnwrap(documentOpened)
        XCTAssertNotNil(document.error)
        XCTAssertFalse(document.isLoading)
    }

    /// Only one preview tab exists: a new preview replaces it until it is kept or edited.
    func testPreviewsReplaceEachOtherUntilKeptOrEdited() async throws {
        _ = await open("a.txt", preview: true)
        _ = await open("b.txt", preview: true)
        XCTAssertEqual(store.documents.map(\.path), ["b.txt"])
        XCTAssertEqual(store.documents[0].text, "bee\n")

        store.keepOpen(store.documents[0].id)
        _ = await open("c.txt", preview: true)
        XCTAssertEqual(store.documents.map(\.path), ["b.txt", "c.txt"])
        XCTAssertEqual(store.documents.map(\.isPreview), [false, true])

        edit("c.txt", "edited\n")
        store.keepEditedPreviewsOpen()
        _ = await open("a.txt", preview: true)
        XCTAssertEqual(store.documents.map(\.path), ["b.txt", "c.txt", "a.txt"])
        XCTAssertEqual(store.documents.map(\.isPreview), [false, false, true])

        store.open(.file, path: "a.txt", at: repo)
        XCTAssertEqual(store.documents.map(\.isPreview), [false, false, false], "Opening a preview for real keeps it")
    }

    /// A preview with unsaved edits is never replaced, even before it was marked kept.
    func testEditedPreviewIsNotReplaced() async throws {
        _ = await open("a.txt", preview: true)
        edit("a.txt", "edited\n")
        _ = await open("b.txt", preview: true)
        XCTAssertEqual(store.documents.map(\.path), ["a.txt", "b.txt"])
        XCTAssertEqual(store.documents[0].text, "edited\n")
    }

    /// Each Space shows only the tabs opened in it, with its own preview.
    func testDocumentsStayInTheirSpace() async throws {
        _ = await open("a.txt")
        store.showSpace("one")
        XCTAssertEqual(store.visibleDocuments.map(\.path), ["a.txt"], "Tabs opened before a Space join the first one")
        let first = try XCTUnwrap(store.activeID)
        _ = await open("b.txt", preview: true)

        store.showSpace("two")
        XCTAssertTrue(store.visibleDocuments.isEmpty)
        XCTAssertNil(store.activeID, "Another Space's document is not left active")
        _ = await open("c.txt", preview: true)
        _ = await open("a.txt")
        XCTAssertEqual(store.visibleDocuments.map(\.path), ["c.txt", "a.txt"])

        store.showSpace("one")
        XCTAssertEqual(store.visibleDocuments.map(\.path), ["a.txt", "b.txt"], "A Space's preview is not replaced from another")
        XCTAssertEqual(store.visibleDocuments.map(\.isPreview), [false, true])
        XCTAssertTrue(store.close(first))
        store.showSpace("two")
        XCTAssertEqual(store.visibleDocuments.map(\.path), ["c.txt", "a.txt"])
    }

    /// Coming back to a Space shows the tab it was left on: a document, or the terminal.
    func testASpaceReturnsToItsActiveDocument() async throws {
        store.showSpace("one")
        _ = await open("a.txt")
        _ = await open("b.txt")
        let second = try XCTUnwrap(store.activeID)
        store.activeID = try XCTUnwrap(store.visibleDocuments.first { $0.path == "a.txt" }?.id)
        let first = try XCTUnwrap(store.activeID)
        XCTAssertNotEqual(first, second)

        store.showSpace("two")
        XCTAssertNil(store.activeID)
        store.showSpace("one")
        XCTAssertEqual(store.activeID, first, "Not the last opened, and not the terminal")

        store.activeID = nil
        store.showSpace("two")
        store.showSpace("one")
        XCTAssertNil(store.activeID, "A Space left on its terminal comes back to it")
    }

    /// Search belongs to no Space and has no backup ID, so each Space remembers it apart,
    /// until it is closed.
    func testASpaceReturnsToTheSearchTabItWasLeftOn() {
        store.showSpace("one")
        store.activeID = WorkspaceSearchModel.tabID
        store.showSpace("two")
        XCTAssertNil(store.activeID, "Another Space does not start on Search")
        store.showSpace("one")
        XCTAssertEqual(store.activeID, WorkspaceSearchModel.tabID)

        store.activeID = nil
        store.showSpace("two")
        store.showSpace("one")
        XCTAssertNil(store.activeID, "Leaving Search for the terminal is remembered too")

        store.activeID = WorkspaceSearchModel.tabID
        store.showSpace("two")
        store.forgetSearchTab()
        store.showSpace("one")
        XCTAssertNil(store.activeID, "A closed Search tab is not brought back")
    }

    func testDirtyDocumentsSurviveSwitchingHostsWithTheSameSpaceID() async throws {
        // The process-wide registry identifies documents by their session and Space.
        let session = UUID().uuidString
        let localSpace = "\(session)|w1"
        let remoteSpace = "ssh:remote|\(session)|w1"
        store.showSpace(localSpace)
        _ = await open("a.txt")
        edit("a.txt", "unsaved local\n")
        let localID = store.activeID
        store.showSpace(nil) // The newly selected host has not connected yet.
        store.showSpace(remoteSpace)
        XCTAssertTrue(store.visibleDocuments.isEmpty)
        _ = await open("b.txt")
        edit("b.txt", "unsaved remote\n")
        let remoteID = store.activeID
        store.showSpace(nil)
        store.showSpace(localSpace)
        XCTAssertEqual(store.activeID, localID)
        XCTAssertEqual(store.visibleDocuments.map(\.text), ["unsaved local\n"])
        XCTAssertTrue(store.visibleDocuments.allSatisfy(\.isDirty))
        store.showSpace(remoteSpace)
        XCTAssertEqual(store.activeID, remoteID)
        XCTAssertEqual(store.visibleDocuments.map(\.text), ["unsaved remote\n"])
        XCTAssertTrue(store.visibleDocuments.allSatisfy(\.isDirty))
    }

    func testLegacyRemoteDocumentsMigrateOnlyToTheirOriginalSSHTarget() {
        let machine = HerdrMachineProfile(id: "same-profile", label: "Devbox", target: "host-one", session: "agents", enabled: true)
        let other = HerdrMachineProfile(id: machine.id, label: machine.label, target: "host-two", session: machine.session, enabled: true)
        let location = WorkspaceFileLocation(machine: machine, session: "agents", workspaceID: "w1", workspaceLabel: "project", root: "/project")
        let legacy = "ssh:same-profile|agents|w1"
        var document = WorkspaceDocument(space: legacy, location: location, path: "a.txt", kind: .file)
        document.text = "unsaved"
        document.savedText = "original"
        store.documents = [document]
        store.showSpace("target-two|w1", legacySpace: legacy, machine: other)
        XCTAssertTrue(store.visibleDocuments.isEmpty)
        XCTAssertEqual(store.documents.first?.text, "unsaved")
        store.showSpace("target-one|w1", legacySpace: legacy, machine: machine)
        XCTAssertEqual(store.visibleDocuments.map(\.text), ["unsaved"])
        XCTAssertTrue(store.visibleDocuments[0].isDirty)
        XCTAssertEqual(store.visibleDocuments[0].backupID, document.backupID)
    }

    func testSaveWritesTheFileAndReportsIt() async throws {
        _ = await open("a.txt")
        edit("a.txt", "changed\n")
        var saved = 0
        store.save(store.documents[0].id) { saved += 1 }
        await settle()
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "changed\n")
        XCTAssertFalse(store.documents[0].isDirty)
        XCTAssertNil(store.documents[0].error)
        XCTAssertEqual(saved, 1)

        store.save(store.documents[0].id) { saved += 1 }
        await settle()
        XCTAssertEqual(saved, 1, "A document without edits is not saved")
    }

    /// A file changed on disk since it was read is not overwritten.
    func testSaveRefusesAFileChangedOnDisk() async throws {
        _ = await open("a.txt")
        try sandbox.write(["a.txt": "from elsewhere\n"], in: "repo")
        edit("a.txt", "mine\n")
        var saved = false
        store.save(store.documents[0].id) { saved = true }
        await settle()
        XCTAssertFalse(saved)
        XCTAssertTrue(store.documents[0].asksToOverwrite, "Saving asks before overwriting")
        XCTAssertTrue(store.documents[0].isDirty)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "from elsewhere\n")
    }

    // MARK: Changes on disk

    private func checkDisk() async {
        await store.checkDisk(at: repo.identity).value
        await settle()
    }

    /// A preview tab without edits reloads silently when its file changes on disk, and tells a
    /// shown editor to take the new text; nothing changes while the file stays the same.
    func testCleanPreviewReloadsWhenItsFileChangesOnDisk() async throws {
        let opened = await open("a.txt", preview: true)
        let document = try XCTUnwrap(opened)
        var changes = 0
        let watch = store.objectWillChange.sink { changes += 1 }
        await checkDisk()
        XCTAssertEqual(changes, 0, "An unchanged file publishes nothing")
        watch.cancel()

        try sandbox.write(["a.txt": "from elsewhere\n"], in: "repo")
        await checkDisk()
        await waitUntil("The preview reloads") { store.documents.first?.text == "from elsewhere\n" }
        let reloaded = try XCTUnwrap(store.document(document.id))
        XCTAssertTrue(reloaded.isPreview, "Reloading keeps it a preview")
        XCTAssertFalse(reloaded.isDirty)
        XCTAssertEqual(reloaded.diskState, .current)
        XCTAssertEqual(reloaded.version, WorkspaceFiles.gitBlobHash(Data("from elsewhere\n".utf8)))
        XCTAssertNotNil(reloaded.diskReload)
    }

    /// The editor shown for a tab, as ContentView shows it: a clean tab's new text from disk
    /// replaces the editor's, and an edited tab keeps the edits in the editor under the banner.
    func testAShownEditorTakesTheTextFromDiskOnlyWhenClean() async throws {
        struct Shown: View {
            @ObservedObject var store: WorkspaceDocumentStore
            var body: some View { WorkspaceDocumentView(document: $store.documents[0]) }
        }
        let opened = await open("a.txt")
        XCTAssertNotNil(opened)
        let host = NSHostingView(rootView: Shown(store: store))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 300)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func editor() -> TextView? {
            func find(_ view: NSView) -> TextView? { (view as? TextView) ?? view.subviews.lazy.compactMap(find).first }
            return find(host)
        }
        await waitUntil("The editor shows") { editor() != nil }
        let shown = try XCTUnwrap(editor())

        try sandbox.write(["a.txt": "from elsewhere\n"], in: "repo")
        await checkDisk()
        await waitUntil("The editor takes the new text") { shown.string == "from elsewhere\n" }
        XCTAssertFalse(store.documents[0].isDirty)

        shown.replaceCharacters(in: NSRange(location: 0, length: 0), with: "mine ")
        await waitUntil("The edit reaches the tab") { store.documents[0].isDirty }
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        await checkDisk()
        await waitUntil("The tab is marked changed") { store.documents[0].diskState != .current }
        XCTAssertEqual(shown.string, "mine from elsewhere\n", "Edits stay in the editor")
        XCTAssertEqual(store.documents[0].text, "mine from elsewhere\n")
    }

    /// The editor's commands apply in a file just opened, with no tab switch: the view is up while the file is
    /// still loading, so what it registers with the window must read the document as it is when asked (0.6.0 Mac
    /// checks, 2.5 and 2.6). Revert Change follows the caret.
    func testTheEditorCommandsApplyInAFileJustOpenedAndRevertFollowsTheCaret() async throws {
        // As the window does it: the menu's answers are read inside a parent's body, which runs again when the
        // window model says that what applies may have changed.
        struct Shown: View {
            let model: ContentWindowModel
            @ObservedObject var window: ContentWindowModel
            @ObservedObject var store: WorkspaceDocumentStore
            let id: String, backupID: UUID, fallback: WorkspaceDocument
            let menu: Menu
            var body: some View {
                _ = window.reviewRevision
                menu.enabled = Set([EditorCommand.toggleLineComment, .indentLines, .outdentLines, .revertChange]
                    .filter(window.editor.isAvailable))
                menu.addNote = window.review.isAvailable(.addNote)
                var actions = EditorHostActions()
                actions.liveDocument = { [store] in
                    store.binding(for: id, backupID: backupID, hint: 0, fallback: fallback)
                }
                return WorkspaceDocumentView(
                    document: store.binding(for: id, backupID: backupID, hint: 0, fallback: fallback), actions: actions,
                    commandTarget: window.editor, reviewTarget: window.review)
            }
        }
        final class Menu {
            var enabled: Set<EditorCommand> = []
            var addNote = false
        }
        let original = (1...20).map { "let value\($0) = \($0)\n" }.joined()
        try sandbox.write(["values.swift": original], in: "repo")
        _ = try sandbox.sh("git add values.swift && git commit -qm values", in: "repo")
        try sandbox.write(["values.swift": original.replacingOccurrences(of: "value10 = 10", with: "value10 = 0")],
                          in: "repo")

        store.open(.file, path: "values.swift", at: repo)
        let loading = try XCTUnwrap(store.documents.first)
        XCTAssertTrue(loading.isLoading, "The view goes up before the file is read")
        let model = ContentWindowModel(defaults: UserDefaults(suiteName: "editor-commands-\(UUID().uuidString)")!)
        let menu = Menu()
        let host = NSHostingView(rootView: Shown(model: model, window: model, store: store, id: loading.id,
                                                 backupID: loading.backupID, fallback: loading, menu: menu))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 400)
        let window = NSWindow(contentRect: host.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func editor() -> TextView? {
            func find(_ view: NSView) -> TextView? { (view as? TextView) ?? view.subviews.lazy.compactMap(find).first }
            return find(host)
        }
        await waitUntil("The editor shows") { editor() != nil }
        let shown = try XCTUnwrap(editor())
        XCTAssertTrue(window.makeFirstResponder(shown))

        await waitUntil("The text commands apply") {
            menu.enabled.isSuperset(of: [.toggleLineComment, .indentLines, .outdentLines]) && menu.addNote
        }
        XCTAssertFalse(menu.enabled.contains(.revertChange), "The caret is on an unchanged line")
        let changed = (shown.string as NSString).range(of: "value10 = 0").location
        // The changes are read after the text: the gutter has them before the caret goes there.
        try await Task.sleep(for: .seconds(1))
        shown.selectionManager.setSelectedRange(NSRange(location: changed, length: 0))
        await waitUntil("Revert Change applies in the change") { menu.enabled.contains(.revertChange) }

        shown.selectionManager.setSelectedRange(NSRange(location: 0, length: 0))
        await waitUntil("Leaving the change says so") { !menu.enabled.contains(.revertChange) }
    }

    /// This Mac's open files are watched one by one, so a change is followed without waiting for
    /// the explorer's file events: written in place, replaced through a rename, deleted and back.
    func testOpenLocalFilesFollowTheDiskWithoutADiskCheck() async throws {
        store = WorkspaceDocumentStore(watchesOpenFiles: true)
        _ = await open("a.txt")
        try sandbox.write(["a.txt": "in place\n"], in: "repo")
        await waitUntil("A write reloads the tab") { store.documents[0].text == "in place\n" }
        _ = try sandbox.sh("printf 'renamed\\n' > a.tmp && mv a.tmp a.txt", in: "repo")
        await waitUntil("A file replaced through a rename reloads the tab") { store.documents[0].text == "renamed\n" }
        _ = try sandbox.sh("rm a.txt", in: "repo")
        await waitUntil("A deleted file is marked") { store.documents[0].diskState == .deleted }
        try sandbox.write(["a.txt": "renamed\n"], in: "repo")
        await waitUntil("The file coming back is followed again") { store.documents[0].diskState == .current }
        edit("a.txt", "mine\n")
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        await waitUntil("Unsaved edits are kept and marked") {
            store.documents[0].diskState == .changed(version: WorkspaceFiles.gitBlobHash(Data("theirs\n".utf8)))
        }
        XCTAssertEqual(store.documents[0].text, "mine\n")
    }

    /// Unsaved edits are kept when the file changes on disk; the tab is marked until the user
    /// reloads or keeps them, and saving asks before overwriting the newer file.
    func testEditedDocumentKeepsItsEditsAndAsksBeforeOverwriting() async throws {
        _ = await open("a.txt")
        edit("a.txt", "mine\n")
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        await checkDisk()
        let theirs = WorkspaceFiles.gitBlobHash(Data("theirs\n".utf8))
        XCTAssertEqual(store.documents[0].text, "mine\n")
        XCTAssertEqual(store.documents[0].diskState, .changed(version: theirs))

        var saved = 0
        store.save(store.documents[0].id) { saved += 1 }
        await settle()
        XCTAssertTrue(store.documents[0].asksToOverwrite, "Saving asks first")
        XCTAssertEqual(saved, 0)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "theirs\n")

        store.overwrite(store.documents[0].id) { saved += 1 }
        await settle()
        XCTAssertEqual(saved, 1)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "mine\n")
        XCTAssertEqual(store.documents[0].diskState, .current)
        XCTAssertFalse(store.documents[0].asksToOverwrite)
        XCTAssertFalse(store.documents[0].isDirty)
    }

    /// Keep Mine keeps the edits and leaves the tab marked as changed on disk, so the next save still asks (#451).
    func testKeepingEditsAsksBeforeTheNextSaveOverwrites() async throws {
        _ = await open("a.txt")
        edit("a.txt", "mine\n")
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        await checkDisk()
        let theirs = try XCTUnwrap(store.documents[0].diskState.changedVersion)
        store.keepEdits(store.documents[0].id)
        XCTAssertEqual(store.documents[0].diskState, .changed(version: theirs), "it is still the changed version")
        await checkDisk()
        XCTAssertEqual(store.documents[0].diskState, .changed(version: theirs), "the kept version is not taken for the disk's")
        store.save(store.documents[0].id)
        await settle()
        XCTAssertTrue(store.documents[0].asksToOverwrite)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "theirs\n", "nothing is written before the answer")
        store.overwrite(store.documents[0].id)
        await settle()
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "mine\n")
    }

    /// Reload discards the edits and reads the newer file.
    func testRevertingReadsTheNewerFile() async throws {
        _ = await open("a.txt")
        edit("a.txt", "mine\n")
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        await checkDisk()
        store.revert(store.documents[0].id)
        await waitUntil("The file is read again") { store.documents[0].text == "theirs\n" }
        XCTAssertEqual(store.documents[0].diskState, .current)
        XCTAssertFalse(store.documents[0].isDirty)
    }

    /// Undoing the edits of a marked tab reloads it, as Zed does.
    func testUndoingEditsOfAChangedFileReloadsIt() async throws {
        _ = await open("a.txt")
        edit("a.txt", "mine\n")
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        await checkDisk()
        edit("a.txt", "one\n")
        await checkDisk()
        await waitUntil("The file is read again") { store.documents[0].text == "theirs\n" }
        XCTAssertEqual(store.documents[0].diskState, .current)
    }

    /// A file deleted on disk keeps its tab and buffer; Save creates it again.
    func testDeletedFileKeepsItsTabAndSaveRecreatesIt() async throws {
        _ = await open("a.txt")
        _ = try sandbox.sh("rm a.txt", in: "repo")
        await checkDisk()
        XCTAssertEqual(store.documents.count, 1)
        XCTAssertEqual(store.documents[0].diskState, .deleted)
        XCTAssertEqual(store.documents[0].text, "one\n")
        XCTAssertTrue(store.documents[0].canSave, "A clean buffer can be saved to recreate the file")

        var saved = false
        store.save(store.documents[0].id) { saved = true }
        await settle()
        XCTAssertTrue(saved)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "one\n")
        XCTAssertEqual(store.documents[0].diskState, .current)
        XCTAssertFalse(store.documents[0].canSave)
        await checkDisk()
        XCTAssertEqual(store.documents[0].diskState, .current)
    }

    /// The same file coming back after a deletion is followed again.
    func testDeletedFileThatComesBackIsFollowedAgain() async throws {
        _ = await open("a.txt")
        _ = try sandbox.sh("rm a.txt", in: "repo")
        await checkDisk()
        try sandbox.write(["a.txt": "one\n"], in: "repo")
        await checkDisk()
        XCTAssertEqual(store.documents[0].diskState, .current)
        XCTAssertFalse(store.documents[0].isDirty)
    }

    /// Saving a file deleted under unsaved edits recreates it, and one changed under them asks.
    func testSavingFindsWhatHappenedOnDisk() async throws {
        _ = await open("a.txt")
        edit("a.txt", "mine\n")
        _ = try sandbox.sh("rm a.txt", in: "repo")
        store.save(store.documents[0].id)
        await settle()
        XCTAssertEqual(store.documents[0].diskState, .deleted, "The failed save finds the file gone")
        store.save(store.documents[0].id)
        await settle()
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "mine\n")

        edit("a.txt", "mine again\n")
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        store.save(store.documents[0].id)
        await settle()
        XCTAssertTrue(store.documents[0].asksToOverwrite)
        XCTAssertEqual(store.documents[0].diskState, .changed(version: WorkspaceFiles.gitBlobHash(Data("theirs\n".utf8))))
        XCTAssertNil(store.documents[0].error)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "theirs\n")
    }

    /// Typing while a reload reads the file keeps the version the edits started from, so saving
    /// asks instead of overwriting the newer file.
    func testTypingDuringAReloadKeepsTheConflict() async throws {
        _ = await open("a.txt")
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        store.load(store.documents[0].id)
        edit("a.txt", "typed\n")
        let theirs = WorkspaceFiles.gitBlobHash(Data("theirs\n".utf8))
        await waitUntil("The read finishes") { store.documents[0].diskState == .changed(version: theirs) }
        XCTAssertEqual(store.documents[0].text, "typed\n")
        XCTAssertEqual(store.documents[0].version, WorkspaceFiles.gitBlobHash(Data("one\n".utf8)))
        store.save(store.documents[0].id)
        await settle()
        XCTAssertTrue(store.documents[0].asksToOverwrite)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "theirs\n")
    }

    /// Overwrite writes the buffer of a deleted tab without edits whose file came back.
    func testOverwritingADeletedTabWhoseFileCameBackWritesItsBuffer() async throws {
        _ = await open("a.txt")
        _ = try sandbox.sh("rm a.txt", in: "repo")
        await checkDisk()
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        store.save(store.documents[0].id)
        await settle()
        XCTAssertTrue(store.documents[0].asksToOverwrite)
        await checkDisk()
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(store.documents[0].text, "one\n", "No reload while the save asks")
        XCTAssertTrue(store.documents[0].asksToOverwrite)
        var saved = false
        store.overwrite(store.documents[0].id) { saved = true }
        await settle()
        XCTAssertTrue(saved)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "one\n")
        XCTAssertEqual(store.documents[0].text, "one\n")
    }

    /// A deleted file too large to save is not recreated empty.
    func testRecreatingTooLargeAFileLeavesNothingBehind() async throws {
        _ = await open("a.txt")
        _ = try sandbox.sh("rm a.txt", in: "repo")
        await checkDisk()
        edit("a.txt", String(repeating: "x", count: WorkspaceFiles.maximumFileBytes + 1))
        store.save(store.documents[0].id)
        await settle()
        XCTAssertEqual(store.documents[0].error, "File is too large")
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.absolutePath("a.txt")))
        XCTAssertEqual(store.documents[0].diskState, .deleted)
        XCTAssertFalse(store.documents[0].asksToOverwrite)
    }

    /// Another file appearing at a deleted file's path does not replace the tab's text, the only
    /// copy left of the deleted file: the tab now has unsaved edits.
    func testFileReplacingADeletedOneKeepsTheTabsText() async throws {
        _ = await open("a.txt")
        _ = try sandbox.sh("rm a.txt", in: "repo")
        await checkDisk()
        try sandbox.write(["a.txt": "another\n"], in: "repo")
        await checkDisk()
        await checkDisk()
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(store.documents[0].text, "one\n")
        XCTAssertTrue(store.documents[0].isDirty)
        XCTAssertEqual(store.documents[0].diskState, .changed(version: WorkspaceFiles.gitBlobHash(Data("another\n".utf8))))
        XCTAssertFalse(store.close(store.documents[0].id), "Closing asks first")
    }

    // MARK: The Overwrite / Reload / Cancel question

    /// Sets up a tab with unsaved edits over a file changed on disk, whose save asks.
    private func conflict(mine: String = "mine\n", theirs: String = "theirs\n") async throws -> String {
        _ = await open("a.txt")
        edit("a.txt", mine)
        try sandbox.write(["a.txt": theirs], in: "repo")
        let id = store.documents[0].id
        store.save(id)
        await settle()
        XCTAssertTrue(store.documents[0].asksToOverwrite, "Saving asks before overwriting")
        XCTAssertEqual(store.documents[0].overwriteVersion, WorkspaceFiles.gitBlobHash(Data(theirs.utf8)))
        return id
    }

    /// Cancel keeps the edits and the newer file; the next save asks again.
    func testCancellingTheOverwriteQuestionKeepsBothVersions() async throws {
        let id = try await conflict()
        store.cancelOverwrite(id)
        store.cancelOverwrite(id)
        XCTAssertFalse(store.documents[0].asksToOverwrite)
        XCTAssertEqual(store.documents[0].text, "mine\n")
        XCTAssertTrue(store.documents[0].isDirty)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "theirs\n")
        await checkDisk()
        XCTAssertEqual(store.documents[0].text, "mine\n", "A disk check does not drop the edits")

        store.save(id)
        await settle()
        XCTAssertTrue(store.documents[0].asksToOverwrite, "Asked again")
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "theirs\n")
    }

    /// Reload, from the question, discards the edits for the newer file.
    func testReloadingFromTheOverwriteQuestionReadsTheNewerFile() async throws {
        let id = try await conflict()
        store.revert(id)
        await waitUntil("The newer file is read") { store.documents[0].text == "theirs\n" }
        XCTAssertFalse(store.documents[0].asksToOverwrite)
        XCTAssertNil(store.documents[0].overwriteVersion)
        XCTAssertFalse(store.documents[0].isDirty)
        XCTAssertEqual(store.documents[0].diskState, .current)
    }

    /// A change on disk while the question is shown is not overwritten unseen: Overwrite writes
    /// nothing and says why, and the next save asks about the newer file.
    func testAChangeWhileTheQuestionIsShownIsNotOverwrittenUnseen() async throws {
        let id = try await conflict()
        try sandbox.write(["a.txt": "third\n"], in: "repo")
        await checkDisk()
        let third = WorkspaceFiles.gitBlobHash(Data("third\n".utf8))
        XCTAssertEqual(store.documents[0].diskState, .changed(version: third))
        var saved = 0
        store.overwrite(id) { saved += 1 }
        await settle()
        XCTAssertEqual(saved, 0)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "third\n")
        XCTAssertEqual(store.documents[0].error, WorkspaceDocumentStore.changedAgainMessage)
        XCTAssertEqual(store.documents[0].text, "mine\n")
        XCTAssertTrue(store.documents[0].isDirty)
        XCTAssertFalse(store.documents[0].asksToOverwrite)

        store.save(id)
        await settle()
        XCTAssertTrue(store.documents[0].asksToOverwrite)
        XCTAssertEqual(store.documents[0].overwriteVersion, third)
        store.overwrite(id) { saved += 1 }
        await settle()
        XCTAssertEqual(saved, 1)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "mine\n")
        XCTAssertNil(store.documents[0].error)
        XCTAssertFalse(store.documents[0].isDirty)
    }

    /// The same without a disk check in between: the conflict-checked write finds the newer file,
    /// writes nothing and says why. Asking the same question again would read as a missed click,
    /// and a second Overwrite would then replace a version nobody saw.
    func testAChangeBeforeAnyCheckIsFoundByTheWrite() async throws {
        let id = try await conflict()
        try sandbox.write(["a.txt": "third\n"], in: "repo")
        var saved = 0
        store.overwrite(id) { saved += 1 }
        await settle()
        let third = WorkspaceFiles.gitBlobHash(Data("third\n".utf8))
        XCTAssertEqual(saved, 0)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "third\n")
        XCTAssertFalse(store.documents[0].asksToOverwrite)
        XCTAssertNil(store.documents[0].overwriteVersion)
        XCTAssertEqual(store.documents[0].error, WorkspaceDocumentStore.changedAgainMessage)
        XCTAssertEqual(store.documents[0].diskState, .changed(version: third))
        XCTAssertEqual(store.documents[0].text, "mine\n")
        XCTAssertTrue(store.documents[0].isDirty)

        // The next save asks about the newer file, and Overwrite then writes over it.
        store.save(id)
        await settle()
        XCTAssertTrue(store.documents[0].asksToOverwrite)
        XCTAssertEqual(store.documents[0].overwriteVersion, third)
        store.overwrite(id) { saved += 1 }
        await settle()
        XCTAssertEqual(saved, 1)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "mine\n")
        XCTAssertNil(store.documents[0].error)
    }

    /// Repeated clicks save once.
    func testRepeatedSavesAndOverwritesWriteOnce() async throws {
        _ = await open("a.txt")
        edit("a.txt", "changed\n")
        var saved = 0
        let id = store.documents[0].id
        store.save(id) { saved += 1 }
        store.save(id) { saved += 1 }
        await settle()
        XCTAssertEqual(saved, 1)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "changed\n")

        edit("a.txt", "mine\n")
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        store.save(id)
        await settle()
        store.overwrite(id) { saved += 1 }
        store.overwrite(id) { saved += 1 }
        await settle()
        XCTAssertEqual(saved, 2)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "mine\n")
        store.keepEdits(id)
        store.revert(id)
        store.revert(id)
        await waitUntil("Read again") { !store.documents[0].isDirty && store.documents[0].text == "mine\n" }
    }

    func testSaveFinishesOnItsOriginalDocumentAfterSwitchingSpace() async throws {
        store.showSpace("first")
        let opened = await open("a.txt")
        let document = try XCTUnwrap(opened)
        edit("a.txt", "saved in original space\n")
        store.save(document.id)
        store.showSpace("second")
        await settle()
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "saved in original space\n")
        XCTAssertFalse(try XCTUnwrap(store.document(document.id)).isDirty)
        XCTAssertEqual(store.space, "second")
        XCTAssertTrue(store.visibleDocuments.isEmpty)
        XCTAssertNil(store.activeID)
    }

    /// Saving a tab other than the active one writes that tab's own text and leaves the active one alone.
    func testSavingAnInactiveTabWritesItsOwnText() async throws {
        let firstOpened = await open("a.txt")
        let first = try XCTUnwrap(firstOpened)
        let secondOpened = await open("b.txt")
        let second = try XCTUnwrap(secondOpened)
        edit("a.txt", "a edited\n")
        edit("b.txt", "b edited\n")
        XCTAssertEqual(store.activeID, second.id)

        store.save(first.id)
        await settle()
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "a edited\n")
        XCTAssertEqual(try sandbox.read("b.txt", in: "repo"), "bee\n")
        XCTAssertFalse(try XCTUnwrap(store.document(first.id)).isDirty)
        XCTAssertTrue(try XCTUnwrap(store.document(second.id)).isDirty)
        XCTAssertEqual(store.activeID, second.id, "Saving does not switch tabs")

        // A conflict on the inactive tab asks about that tab.
        edit("a.txt", "a again\n")
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        store.save(first.id)
        await settle()
        XCTAssertTrue(try XCTUnwrap(store.document(first.id)).asksToOverwrite)
        XCTAssertFalse(try XCTUnwrap(store.document(second.id)).asksToOverwrite)
    }

    /// A failed write keeps the edits and the file as it was; saving works once it can.
    func testAFailedWriteKeepsTheEdits() async throws {
        _ = await open("a.txt")
        edit("a.txt", "mine\n")
        let folder = repo.root
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        var saved = false
        store.save(store.documents[0].id) { saved = true }
        await settle()
        XCTAssertFalse(saved)
        XCTAssertNotNil(store.documents[0].error)
        XCTAssertEqual(store.documents[0].text, "mine\n")
        XCTAssertTrue(store.documents[0].isDirty)
        XCTAssertFalse(store.documents[0].asksToOverwrite)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "one\n")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        store.save(store.documents[0].id) { saved = true }
        await settle()
        XCTAssertTrue(saved)
        XCTAssertNil(store.documents[0].error)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "mine\n")
    }

    /// A failed read, such as a reload of a file that became unreadable, keeps the edits.
    func testAFailedReloadKeepsTheEdits() async throws {
        _ = await open("a.txt")
        edit("a.txt", "mine\n")
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        let file = repo.absolutePath("a.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file) }
        store.revert(store.documents[0].id)
        await waitUntil("The read fails") { store.documents[0].error != nil }
        XCTAssertEqual(store.documents[0].text, "mine\n")
        XCTAssertTrue(store.documents[0].isDirty)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
        store.revert(store.documents[0].id)
        await waitUntil("The read succeeds") { store.documents[0].text == "theirs\n" }
        XCTAssertNil(store.documents[0].error)
    }

    /// This Mac's files: a rewrite of the same size that puts the modification time back is
    /// still seen, through the status change time.
    func testLocalDiskVersionsSeeRewritesThatKeepTheModificationTime() throws {
        try sandbox.write(["same.txt": "aaa\n"], in: "repo")
        let before = WorkspaceFiles.diskVersions(["same.txt"], at: repo)
        _ = try sandbox.sh("touch -r same.txt ref && printf 'bbb\\n' > same.txt && touch -r ref same.txt", in: "repo")
        XCTAssertEqual(try sandbox.read("same.txt", in: "repo"), "bbb\n")
        XCTAssertNotEqual(WorkspaceFiles.diskVersions(["same.txt"], at: repo), before)
        XCTAssertEqual(WorkspaceFiles.diskVersions(["same.txt"], at: repo),
                       ["same.txt": .present(WorkspaceFiles.gitBlobHash(Data("bbb\n".utf8)))])
    }

    /// Only files at the location checked are compared.
    func testCheckingAnotherLocationLeavesDocumentsAlone() async throws {
        _ = await open("a.txt")
        try sandbox.write(["a.txt": "theirs\n"], in: "repo")
        await store.checkDisk(at: sandbox.location("other").identity).value
        XCTAssertEqual(store.documents[0].diskState, .current, "Not compared")
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(store.documents[0].text, "one\n")
        await store.checkDisk().value
        await waitUntil("Every location is checked") { store.documents[0].text == "theirs\n" }
    }

    /// A reload replaces in the editor only the text that differs, never half a surrogate pair.
    func testReloadReplacesOnlyTheChangedText() {
        func changed(_ old: String, _ new: String) -> NSRange {
            EditorRevealCoordinator.changedRange(from: old as NSString, to: new as NSString)
        }
        XCTAssertEqual(changed("one\ntwo\nthree\n", "one\n2\nthree\n"), NSRange(location: 4, length: 3))
        XCTAssertEqual(changed("abc", "abcdef"), NSRange(location: 3, length: 0))
        XCTAssertEqual(changed("abcdef", "def"), NSRange(location: 0, length: 3))
        XCTAssertEqual(changed("aaa", "aa"), NSRange(location: 2, length: 1))
        XCTAssertEqual(changed("x😀y", "x😃y"), NSRange(location: 1, length: 2))
        XCTAssertEqual(changed("", "new"), NSRange(location: 0, length: 0))
    }

    func testClosingAskFirstForUnsavedEdits() async throws {
        let firstOpened = await open("a.txt")
        let first = try XCTUnwrap(firstOpened)
        let secondOpened = await open("b.txt")
        let second = try XCTUnwrap(secondOpened)
        edit("b.txt", "edited\n")
        XCTAssertFalse(store.close(second.id))
        XCTAssertEqual(store.documents.count, 2)
        XCTAssertEqual(store.activeID, second.id)

        XCTAssertTrue(store.close(second.id, force: true))
        XCTAssertNil(store.activeID, "Closing the active tab shows the terminals")
        store.activeID = WorkspaceSearchModel.tabID
        XCTAssertTrue(store.close(first.id))
        XCTAssertEqual(store.activeID, WorkspaceSearchModel.tabID)
        XCTAssertTrue(store.documents.isEmpty)
        XCTAssertTrue(store.close("not open"))
    }

    /// After a project replace, open files are read again unless they have unsaved edits.
    func testFilesWrittenElsewhereReloadUnlessEdited() async throws {
        _ = await open("a.txt")
        _ = await open("b.txt")
        edit("b.txt", "unsaved\n")
        XCTAssertTrue(store.hasUnsavedEdits(at: repo, path: "b.txt"))
        XCTAssertFalse(store.hasUnsavedEdits(at: repo, path: "a.txt"))
        XCTAssertFalse(store.hasUnsavedEdits(at: sandbox.location("other"), path: "b.txt"))

        try sandbox.write(["a.txt": "replaced\n", "b.txt": "replaced\n"], in: "repo")
        await store.checkDisk(at: repo.identity).value
        // A reload keeps showing the old text rather than a spinner, so wait for the new one.
        await waitUntil("a.txt reloads") { store.documents[0].text == "replaced\n" }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(store.documents.map(\.text), ["replaced\n", "unsaved\n"])
    }

    // MARK: Untitled files

    /// New untitled tabs take the lowest free number of their Space, open as regular tabs and
    /// take the keyboard; nothing is read from disk.
    func testUntitledFilesAreNumberedPerSpaceAndFocused() throws {
        store.showSpace("one")
        let first = store.newUntitled(at: repo)
        let second = store.newUntitled(at: repo)
        XCTAssertEqual(store.visibleDocuments.map(\.title), ["Untitled-1", "Untitled-2"])
        XCTAssertEqual(store.activeID, second)
        let document = try XCTUnwrap(store.document(second))
        XCTAssertTrue(document.isUntitled)
        XCTAssertFalse(document.isLoading)
        XCTAssertFalse(document.isPreview)
        XCTAssertFalse(document.isDirty, "An empty untitled file has nothing to save")
        XCTAssertNotNil(document.focusRequest)
        XCTAssertEqual(document.displayPath, "Untitled-2")
        XCTAssertTrue(store.recentPaths(at: repo).isEmpty, "Untitled files are not recent files")

        XCTAssertTrue(store.close(first))
        store.newUntitled(at: repo)
        XCTAssertEqual(store.visibleDocuments.map(\.title), ["Untitled-2", "Untitled-1"], "The lowest free number is reused")

        store.showSpace("two")
        store.newUntitled(at: repo)
        XCTAssertEqual(store.visibleDocuments.map(\.title), ["Untitled-1"], "Each Space numbers its own")
        XCTAssertEqual(Set(store.documents.map(\.id)).count, store.documents.count)
    }

    func testClosingAnUntitledFileAsksOnlyOnceItHasText() throws {
        let id = store.newUntitled(at: repo)
        let index = try XCTUnwrap(store.documents.firstIndex { $0.id == id })
        store.documents[index].text = "draft"
        XCTAssertTrue(store.documents[index].isDirty)
        XCTAssertFalse(store.close(id))
        store.documents[index].text = ""
        XCTAssertTrue(store.close(id), "An emptied untitled file closes without asking")
        XCTAssertTrue(store.documents.isEmpty)
    }

    func testSavePathsAreRelativeToTheSpaceRoot() {
        let root = "/work/project"
        func path(_ input: String) -> String? { try? WorkspaceDocumentStore.untitledSavePath(input, root: root).get() }
        XCTAssertEqual(path(" notes.md "), "notes.md")
        XCTAssertEqual(path("./docs/notes.md"), "docs/notes.md")
        XCTAssertEqual(path("/work/project/docs/notes.md"), "docs/notes.md", "An absolute path inside the root is accepted")
        XCTAssertNil(path(""))
        XCTAssertNil(path("docs/"))
        XCTAssertNil(path("../outside.txt"))
        XCTAssertNil(path("/elsewhere/notes.md"))
        XCTAssertNil(path("docs//notes.md"))
    }

    /// Saving writes a new file, creating its folders, and the tab becomes that file's tab.
    func testSavingAnUntitledFileCreatesItAndOpensItAsAFile() async throws {
        store.showSpace("one")
        let id = store.newUntitled(at: repo)
        let index = try XCTUnwrap(store.documents.firstIndex { $0.id == id })
        store.documents[index].text = "# Notes\n"
        store.documents[index].syntaxOverride = "ini"

        let error = await store.saveUntitled(id, as: "docs/notes.md")
        XCTAssertNil(error)
        XCTAssertEqual(try sandbox.read("docs/notes.md", in: "repo"), "# Notes\n")
        XCTAssertEqual(store.documents.count, 1)
        let saved = store.documents[0]
        XCTAssertFalse(saved.isUntitled)
        XCTAssertEqual(saved.path, "docs/notes.md")
        XCTAssertEqual(saved.title, "notes.md")
        XCTAssertEqual(saved.space, "one")
        XCTAssertFalse(saved.isDirty)
        XCTAssertEqual(saved.version, WorkspaceFiles.gitBlobHash(Data("# Notes\n".utf8)))
        XCTAssertEqual(saved.markdownMode, .source, "The text being written stays in view")
        XCTAssertEqual(saved.syntaxOverride, "ini")
        XCTAssertEqual(store.activeID, saved.id)

        // The saved file is an ordinary document from then on.
        store.documents[0].text = "# Notes\nmore\n"
        store.save(saved.id)
        await settle()
        XCTAssertEqual(try sandbox.read("docs/notes.md", in: "repo"), "# Notes\nmore\n")
    }

    func testSavingAnUntitledFileRefusesExistingFilesAndBadPaths() async throws {
        let id = store.newUntitled(at: repo)
        store.documents[0].text = "mine\n"
        let existing = await store.saveUntitled(id, as: "a.txt")
        XCTAssertNotNil(existing)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "one\n", "An existing file is not overwritten")
        let outside = await store.saveUntitled(id, as: "../escape.txt")
        XCTAssertNotNil(outside)
        XCTAssertTrue(store.documents[0].isUntitled, "A failed save keeps the untitled tab")
        XCTAssertFalse(store.documents[0].isSaving)
        XCTAssertEqual(store.documents[0].text, "mine\n")
    }

    // MARK: Failures

    /// A size as the editor writes it, whose spacing depends on the system's formatter.
    private func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    func testATooLargeFileNamesTheLimitAndItsSizeAndOpensOnceItFits() async throws {
        try sandbox.write(["big.txt": String(repeating: "x", count: 2_300_000)], in: "repo")
        let opened = await open("big.txt")
        let document = try XCTUnwrap(opened)
        XCTAssertTrue(document.failedToOpen)
        XCTAssertEqual(document.oversizedFile, WorkspaceOversizedFile(bytes: 2_300_000))
        XCTAssertEqual(document.loadFailureHeadline,
                       "big.txt is larger than \(size(WorkspaceFiles.maximumFileBytes)), the most wooloo opens for editing.")
        XCTAssertEqual(document.loadFailureDetail, "It is \(size(2_300_000)).")
        XCTAssertNil(document.errorBannerMessage, "The failure view says it already")

        try sandbox.write(["big.txt": "small now\n"], in: "repo")
        store.revert(document.id)
        XCTAssertTrue(store.documents[0].isLoading, "Try Again shows that it is reading")
        await settle()
        XCTAssertFalse(store.documents[0].failedToOpen)
        XCTAssertNil(store.documents[0].oversizedFile)
        XCTAssertEqual(store.documents[0].text, "small now\n")
    }

    func testLoadFailuresNameTheMachineAndTheNotebookLimit() {
        let machine = HerdrMachineProfile(id: "m", label: "devbox", target: "dev.test", session: "default", enabled: true)
        let remote = WorkspaceFileLocation(machine: machine, session: "default", workspaceID: "w",
                                           workspaceLabel: "W", root: "/srv")
        var notebook = WorkspaceDocument(location: remote, path: "work/model.ipynb", kind: .file)
        notebook.isLoading = false
        notebook.report("File is too large", from: .load)
        notebook.oversizedFile = WorkspaceOversizedFile()
        XCTAssertEqual(notebook.openByteLimit, NotebookDocument.maximumFileBytes)
        XCTAssertEqual(notebook.loadFailureHeadline,
                       "model.ipynb on devbox is larger than \(size(NotebookDocument.maximumFileBytes)), the most wooloo opens for editing.")
        XCTAssertEqual(notebook.loadFailureDetail, "It cannot be opened in a local application.")

        notebook.oversizedFile = nil
        notebook.report("Permission denied", from: .load)
        XCTAssertEqual(notebook.loadFailureHeadline, "model.ipynb could not be opened from devbox.")
        XCTAssertEqual(notebook.loadFailureDetail, "Permission denied")
    }

    func testErrorBannersOfferWhatFitsTheirError() async throws {
        let opened = await open("a.txt")
        var document = try XCTUnwrap(opened)
        XCTAssertNil(document.errorBannerMessage)
        XCTAssertNil(document.errorAction)

        document.report("Permission denied", from: .load)
        XCTAssertEqual(document.errorBannerMessage, "a.txt was not reloaded: Permission denied")
        XCTAssertEqual(document.errorAction, .tryAgain)

        document.text = "mine\n"
        XCTAssertNil(document.errorAction, "Reading again would drop the edits without asking")

        document.report("Permission denied", from: .save)
        XCTAssertEqual(document.errorBannerMessage, "a.txt was not saved: Permission denied")
        XCTAssertEqual(document.errorAction, .saveAgain)

        document.report(WorkspaceFileError.tooLargeMessage, from: .save)
        XCTAssertEqual(document.errorBannerMessage,
                       "a.txt was not saved: it is larger than \(size(WorkspaceFiles.maximumFileBytes)), the most wooloo saves.")

        document.report(WorkspaceDocumentStore.changedAgainMessage, from: .changedAgain)
        XCTAssertEqual(document.errorBannerMessage, WorkspaceDocumentStore.changedAgainMessage)
        XCTAssertEqual(document.errorAction, .saveAgain)

        document.isErrorDismissed = true
        XCTAssertNil(document.errorBannerMessage)
        XCTAssertNil(document.errorAction)
        XCTAssertNotNil(document.error)
        document.report("Permission denied", from: .save)
        XCTAssertNotNil(document.errorBannerMessage, "A new error shows again")
    }

    func testAClosedReloadFailureIsNotRetriedByTheNextDiskCheck() async throws {
        let opened = await open("a.txt")
        let document = try XCTUnwrap(opened)
        try sandbox.write(["a.txt": String(repeating: "x", count: 1_100_000)], in: "repo")
        await checkDisk()
        // A reload of a read file does not mark it loading, so settling does not wait for it.
        await waitUntil("The reload fails") { store.documents[0].error != nil }
        XCTAssertEqual(store.documents[0].errorBannerMessage,
                       "a.txt was not reloaded: it is now larger than \(size(WorkspaceFiles.maximumFileBytes)), the most wooloo opens for editing.")
        XCTAssertEqual(store.documents[0].errorAction, .tryAgain)
        XCTAssertEqual(store.documents[0].text, "one\n")
        let request = store.documents[0].loadRequest

        store.documents[0].isErrorDismissed = true
        await checkDisk()
        XCTAssertEqual(store.documents[0].loadRequest, request)
        XCTAssertNil(store.documents[0].errorBannerMessage)
        XCTAssertEqual(store.documents[0].id, document.id)
    }

    func testTheHeaderFolderIsOnlyThatOfAFileBelowTheRoot() {
        XCTAssertNil(WorkspaceDocument(location: repo, path: "README.md", kind: .file).breadcrumbFolder)
        XCTAssertEqual(WorkspaceDocument(location: repo, path: "a/b/c.swift", kind: .file).breadcrumbFolder, "a/b")
        var draft = WorkspaceDocument(location: repo, path: "", kind: .file)
        draft.untitledNumber = 1
        XCTAssertNil(draft.breadcrumbFolder)
        XCTAssertEqual(draft.title, "Untitled-1")
    }

    func testSaveIsOfferedOnlyWhileThereIsSomethingToWrite() {
        var document = WorkspaceDocument(location: repo, path: "a.txt", kind: .file)
        XCTAssertFalse(document.showsSave, "A saved file has nothing to write")
        document.text = "edited"
        XCTAssertTrue(document.showsSave)
        document.savedText = "edited"
        XCTAssertFalse(document.showsSave)
        document.isSaving = true
        XCTAssertTrue(document.showsSave, "It stays while the file is written")
        document.isSaving = false
        document.diskState = .deleted
        XCTAssertTrue(document.showsSave, "Saving recreates a deleted file")
        var draft = WorkspaceDocument(location: repo, path: "", kind: .file)
        draft.untitledNumber = 1
        XCTAssertTrue(draft.showsSave, "An empty draft can be saved somewhere")
        XCTAssertFalse(WorkspaceDocument(location: repo, path: "a.txt", kind: .change).showsSave)
    }

    func testAFileDeletedOnDiskIsNotCalledSaved() {
        var document = WorkspaceDocument(location: repo, path: "a.txt", kind: .file)
        XCTAssertEqual(document.saveStatus, "Saved")
        document.diskState = .deleted
        XCTAssertEqual(document.saveStatus, "Deleted on disk")
        document.text = "edited"
        XCTAssertEqual(document.saveStatus, "Unsaved", "Edits that exist nowhere else come first")
        document.isSaving = true
        XCTAssertEqual(document.saveStatus, "Saving…")
    }

    // MARK: Reordering

    /// Tabs move to a gap of the shown Space's order, as Herdr's `tab.move` takes it; other
    /// Spaces' tabs keep their places.
    func testMovingTabsReordersOnlyTheShownSpace() async throws {
        store.showSpace("one")
        _ = await open("a.txt")
        _ = await open("b.txt")
        store.showSpace("two")
        _ = await open("c.txt")
        store.showSpace("one")
        _ = await open("c.txt")
        let ids = store.visibleDocuments.map(\.id)
        XCTAssertEqual(store.visibleDocuments.map(\.path), ["a.txt", "b.txt", "c.txt"])

        store.move(ids[0], to: 2)
        XCTAssertEqual(store.visibleDocuments.map(\.path), ["b.txt", "a.txt", "c.txt"], "A tab moved right goes before the gap's tab")
        store.move(ids[0], to: 3)
        XCTAssertEqual(store.visibleDocuments.map(\.path), ["b.txt", "c.txt", "a.txt"], "The last gap is after every tab")
        store.move(ids[2], to: 0)
        XCTAssertEqual(store.visibleDocuments.map(\.path), ["c.txt", "b.txt", "a.txt"])
        store.move(ids[2], to: 1)
        store.move(ids[2], to: 9)
        XCTAssertEqual(store.visibleDocuments.map(\.path), ["c.txt", "b.txt", "a.txt"], "No move in place or out of range")

        store.showSpace("two")
        XCTAssertEqual(store.visibleDocuments.map(\.path), ["c.txt"])
        XCTAssertEqual(store.documents.filter { $0.space == "two" }.count, 1)
    }

    func testOpeningBinaryFileMarksDocumentAsBinaryReadOnlyEvenWhenLarge() async throws {
        var largePptx = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x06, 0x00])
        largePptx.append(Data(repeating: 0x41, count: WorkspaceFiles.maximumFileBytes + 64))
        try largePptx.write(to: URL(fileURLWithPath: repo.absolutePath("deck.pptx")))
        let largeText = Data(repeating: 0x78, count: WorkspaceFiles.maximumFileBytes + 64)
        try largeText.write(to: URL(fileURLWithPath: repo.absolutePath("large.txt")))

        let openedPptx = await open("deck.pptx")
        let pptx = try XCTUnwrap(openedPptx)
        XCTAssertTrue(pptx.isBinary)
        XCTAssertTrue(pptx.isReadOnly)
        XCTAssertFalse(pptx.isEditable)
        XCTAssertNil(pptx.version)

        let openedText = await open("large.txt")
        let text = try XCTUnwrap(openedText)
        XCTAssertFalse(text.isBinary)
        XCTAssertEqual(text.error, "File is too large")

        // Replacing the binary file with UTF-8 text and reloading clears binary state.
        try sandbox.write(["deck.pptx": "plain text now\n"], in: "repo")
        store.load(pptx.id)
        await waitUntil("Reloading after replacing binary with text") { store.document(pptx.id)?.version != nil }
        let reloaded = try XCTUnwrap(store.document(pptx.id))
        XCTAssertFalse(reloaded.isBinary)
        XCTAssertTrue(reloaded.isEditable)
        XCTAssertEqual(reloaded.text, "plain text now\n")
        XCTAssertNil(reloaded.error)
    }

    func testReloadingDirtyDocumentWhoseFileBecameBinaryPreservesUnsavedEdits() async throws {
        let opened = await open("a.txt")
        let document = try XCTUnwrap(opened)
        edit("a.txt", "unsaved draft\n")
        try Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0xFF]).write(to: URL(fileURLWithPath: repo.absolutePath("a.txt")))

        store.load(document.id)
        await waitUntil("Reloading dirty document against binary file on disk") {
            store.document(document.id)?.error != nil
        }

        let updated = try XCTUnwrap(store.document(document.id))
        XCTAssertFalse(updated.isBinary)
        XCTAssertTrue(updated.isEditable)
        XCTAssertTrue(updated.isDirty)
        XCTAssertEqual(updated.text, "unsaved draft\n")
        XCTAssertEqual(updated.error, WorkspaceFileError.binary.localizedDescription)
        XCTAssertFalse(store.close(document.id), "Dirty buffer must still prompt before closing")
    }

    func testValidatedLocalFilePathRejectsEscapingSymlinkAndNonRegularFiles() throws {
        let outsidePath = sandbox.path("outside.txt")
        try Data("secret\n".utf8).write(to: URL(fileURLWithPath: outsidePath))
        try FileManager.default.createSymbolicLink(atPath: repo.absolutePath("escape.txt"),
                                                   withDestinationPath: outsidePath)
        try FileManager.default.createDirectory(atPath: repo.absolutePath("subdir"),
                                                withIntermediateDirectories: true)

        let validDoc = WorkspaceDocument(location: repo, path: "a.txt", kind: .file)
        XCTAssertEqual(WorkspaceDocumentView.validatedLocalFilePath(for: validDoc),
                       URL(fileURLWithPath: repo.absolutePath("a.txt")).resolvingSymlinksInPath().path)

        let symlinkDoc = WorkspaceDocument(location: repo, path: "escape.txt", kind: .file)
        XCTAssertNil(WorkspaceDocumentView.validatedLocalFilePath(for: symlinkDoc))

        let folderDoc = WorkspaceDocument(location: repo, path: "subdir", kind: .file)
        XCTAssertNil(WorkspaceDocumentView.validatedLocalFilePath(for: folderDoc))

        var untitledDoc = WorkspaceDocument(location: repo, path: "", kind: .file)
        untitledDoc.untitledNumber = 1
        XCTAssertNil(WorkspaceDocumentView.validatedLocalFilePath(for: untitledDoc))

        let remoteLocation = WorkspaceFileLocation(machine: HerdrMachineProfile(id: "m", label: "box", target: "box",
                                                                                session: "s", enabled: true),
                                                   session: "s", workspaceID: "w", workspaceLabel: "repo", root: repo.root)
        let remoteDoc = WorkspaceDocument(location: remoteLocation, path: "a.txt", kind: .file)
        XCTAssertNil(WorkspaceDocumentView.validatedLocalFilePath(for: remoteDoc))
    }
}

extension WorkspaceDocumentStoreTests {
    func testAtomicTerminalTransitionPreservesOutgoingDocumentAndContextIdentity() async throws {
        store.transition(targetContextID: "core:one", targetSpace: "A", intent: .restoreDocument)
        let opened = await open("a.txt")
        let document = try XCTUnwrap(opened)
        XCTAssertEqual(store.activeID, document.id)
        store.transition(targetContextID: "core:one", targetSpace: "B", intent: .showTerminal)
        XCTAssertNil(store.activeID)
        XCTAssertEqual(store.space, "core:one|B")
        store.transition(targetContextID: "core:one", targetSpace: "A", intent: .restoreDocument)
        XCTAssertEqual(store.activeID, document.id)
        store.transition(targetContextID: "core:two", targetSpace: "A", intent: .restoreDocument)
        XCTAssertNil(store.activeID)
        store.transition(targetContextID: "core:one", targetSpace: "A", intent: .restoreDocument)
        XCTAssertEqual(store.activeID, document.id)
    }

    // MARK: Review discards (issue #392, design 6)

    /// After a review's discard, a clean tab of the file reloads at once, but only if its text is what the discard
    /// replaced; a tab with edits, or one that shows something else, is left alone.
    func testACleanTabReloadsAfterADiscardOnlyIfItShowsWhatWasReplaced() async throws {
        _ = await open("a.txt")
        _ = await open("b.txt")
        try sandbox.write(["a.txt": "discarded to this\n", "b.txt": "changed too\n"], in: "repo")
        store.reloadAfterDiscard([ReviewChangedFile(path: "a.txt", replaced: Data("one\n".utf8)),
                                  ReviewChangedFile(path: "b.txt", replaced: Data("not what the tab shows\n".utf8))], in: repo)
        await waitUntil("The matching tab reloads") { store.documents.first { $0.path == "a.txt" }?.text == "discarded to this\n" }
        await settle()
        XCTAssertEqual(store.documents.first { $0.path == "b.txt" }?.text, "bee\n", "A tab that shows something else is not reloaded")
    }

    func testATabWithEditsIsNotReloadedByADiscard() async throws {
        _ = await open("a.txt")
        edit("a.txt", "my edits\n")
        try sandbox.write(["a.txt": "from the discard\n"], in: "repo")
        store.reloadAfterDiscard([ReviewChangedFile(path: "a.txt", replaced: Data("one\n".utf8))], in: repo)
        await settle()
        XCTAssertEqual(store.documents.first?.text, "my edits\n")
        XCTAssertTrue(store.documents.first?.isDirty == true)
    }

    func testATabOpenedThroughAnotherRootOfTheSameWorktreeIsMatchedAndCounted() async throws {
        let link = repo.root + "-link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: repo.root)
        defer { try? FileManager.default.removeItem(atPath: link) }
        let through = WorkspaceFileLocation(machine: nil, session: repo.session, workspaceID: repo.workspaceID,
                                            workspaceLabel: repo.workspaceLabel, root: link)
        store.open(.file, path: "a.txt", at: through, preview: false)
        await settle()
        edit("a.txt", "edited through the link\n")
        let tabs = ReviewTabPaths.paths(in: repo.root, machine: nil, tabs: store.unsavedFiles, resolve: ReviewTabPaths.localResolver)
        XCTAssertEqual(tabs, ["a.txt"], "a dirty tab opened through a link blocks a discard of the worktree's file")
        edit("a.txt", "one\n")
        try sandbox.write(["a.txt": "after discard\n"], in: "repo")
        store.reloadAfterDiscard([ReviewChangedFile(path: "a.txt", replaced: Data("one\n".utf8))], in: repo)
        await waitUntil("The tab opened through the link reloads") { store.documents.first?.text == "after discard\n" }
    }

    /// The undo of a discard (and its redo) reloads clean tabs the same way: it names the bytes it replaced.
    func testACleanTabReloadsAfterAnUndoOfADiscardToo() async throws {
        _ = await open("a.txt")
        func state(_ text: String) -> ReviewFileState { ReviewFileState(kind: .file, hash: text, bytes: Data(text.utf8), mode: "100644") }
        // The discard had written "one"; its undo writes the edited text back.
        let entry = ReviewUndoEntry(name: "Discard File", changes: [.worktree(path: "a.txt", before: state("edited\n"), after: state("one\n"))])
        try sandbox.write(["a.txt": "edited\n"], in: "repo")
        store.reloadAfterDiscard(entry.changedFiles(undoing: true), in: repo)
        await waitUntil("The tab shows the undone text") { store.documents.first?.text == "edited\n" }
        // A redo replaces "edited" with "one" again.
        try sandbox.write(["a.txt": "one\n"], in: "repo")
        store.reloadAfterDiscard(entry.changedFiles(undoing: false), in: repo)
        await waitUntil("The tab shows the redone text") { store.documents.first?.text == "one\n" }
    }
}
