import XCTest
@testable import wooloo

/// Applying undo entries against a fake repository: every write is guarded by the state the action left.
final class ReviewUndoTests: XCTestCase {
    /// A repository in memory: work-tree files by hash and bytes, index entries, the Trash.
    final class FakeIO: ReviewUndoIO, @unchecked Sendable {
        static func file(_ hash: String) -> ReviewFileState { ReviewFileState(kind: .file, hash: hash, bytes: Data(), mode: "100644") }
        private let lock = NSLock()
        var files: [String: ReviewFileState] = [:]
        var index: [String: GitIndexEntry] = [:]
        var trashed: [String: WorkspaceTrashedItem] = [:]
        var writes: [String] = []
        var failIndexWrites = false

        private func locked<T>(_ work: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try work() }

        func writeIndex(_ changes: [GitIndexChange]) async throws {
            try locked {
                if failIndexWrites { throw GitStagingError.busy }
                for change in changes {
                    guard index[change.path] == change.expect else { throw GitStagingError.changed }
                    if let token = change.workTreeToken, (files[change.path]?.hash ?? "-") != token { throw GitStagingError.changed }
                }
                for change in changes {
                    switch change.write {
                    case .entry(let mode, let blob): index[change.path] = GitIndexEntry(mode: mode, blob: blob)
                    case .remove: index[change.path] = nil
                    case .intentToAdd: index[change.path] = GitIndexEntry(mode: "100644", blob: "empty", intentToAdd: true)
                    case .add: index[change.path] = GitIndexEntry(mode: "100644", blob: "added")
                    }
                }
                writes.append("index \(changes.map(\.path))")
            }
        }

        func indexEntry(_ path: String) async throws -> GitIndexEntry? { locked { index[path] } }
        func hash(_ path: String) async throws -> String { locked { files[path]?.hash ?? "-" } }

        func writeFile(_ state: ReviewFileState, path: String, expecting hash: String) async throws {
            try locked {
                guard (files[path]?.hash ?? "-") == hash else { throw GitStagingError.changed }
                files[path] = state
                writes.append("write \(path)")
            }
        }

        func removeFile(path: String, expecting hash: String) async throws {
            try locked {
                guard (files[path]?.hash ?? "-") == hash else { throw GitStagingError.changed }
                files[path] = nil
                writes.append("remove \(path)")
            }
        }

        func trash(path: String, expecting hash: String) async throws -> WorkspaceTrashedItem {
            try locked {
                guard (files[path]?.hash ?? "-") == hash else { throw GitStagingError.changed }
                let item = WorkspaceTrashedItem(path: path, trashPath: "/Trash/\(path)-\(trashed.count)")
                trashed[item.trashPath] = item
                files[path] = nil
                writes.append("trash \(path)")
                return item
            }
        }

        func untrash(_ item: WorkspaceTrashedItem) async throws {
            try locked {
                guard files[item.path] == nil else { throw ReviewUndoError.refused("occupied") }
                trashed[item.trashPath] = nil
                files[item.path] = ReviewFileState(kind: .file, hash: "trashed-\(item.path)", bytes: Data(), mode: "100644")
                writes.append("untrash \(item.path)")
            }
        }

        func isOccupied(_ path: String) async -> Bool { locked { files[path] != nil } }
    }

    private func file(_ hash: String, _ text: String? = nil) -> ReviewFileState {
        ReviewFileState(kind: .file, hash: hash, bytes: text.map { Data($0.utf8) } ?? Data(), mode: "100644")
    }

    // MARK: Work tree

    func testUndoAndRedoOfADiscardWriteTheOtherStateOnlyWhileTheFileIsAsTheActionLeftIt() async throws {
        let io = FakeIO()
        io.files["a"] = file("after", "after")
        let entry = ReviewUndoEntry(name: "Discard Hunk", changes: [.worktree(path: "a", before: file("before", "before"), after: file("after", "after"))])
        let redo = try await entry.apply(undoing: true, io: io)
        XCTAssertEqual(io.files["a"]?.hash, "before")
        let again = try await redo.apply(undoing: false, io: io)
        XCTAssertEqual(io.files["a"]?.hash, "after")
        XCTAssertEqual(again, entry)
    }

    func testAFileChangedAfterTheActionRefusesTheUndoAndWritesNothing() async throws {
        let io = FakeIO()
        io.files["a"] = file("agent", "agent")
        let entry = ReviewUndoEntry(name: "Discard Hunk", changes: [.worktree(path: "a", before: file("before", "before"), after: file("after", "after"))])
        do { _ = try await entry.apply(undoing: true, io: io); XCTFail("refused") } catch { XCTAssertEqual(error as? GitStagingError, .changed) }
        XCTAssertEqual(io.files["a"]?.hash, "agent")
        XCTAssertEqual(io.writes, [])
    }

    func testTheSecondFileOfAnEntryIsCheckedBeforeTheFirstIsWritten() async throws {
        let io = FakeIO()
        io.files["a"] = file("a-after"); io.files["b"] = file("changed")
        let entry = ReviewUndoEntry(name: "Discard 2 Files", changes: [
            .worktree(path: "a", before: file("a-before", "x"), after: file("a-after")),
            .worktree(path: "b", before: file("b-before", "y"), after: file("b-after"))])
        do { _ = try await entry.apply(undoing: true, io: io); XCTFail("refused") } catch { XCTAssertEqual(error as? GitStagingError, .changed) }
        XCTAssertEqual(io.writes, [], "nothing written for the first file")
    }

    func testAFileRecreatedByADiscardIsRemovedByUndoWithoutTheTrashAndRecreatedByRedo() async throws {
        let io = FakeIO()
        io.files["gone"] = file("recreated", "content")
        let entry = ReviewUndoEntry(name: "Discard File", changes: [.worktree(path: "gone", before: .absent, after: file("recreated", "content"))])
        let redo = try await entry.apply(undoing: true, io: io)
        XCTAssertNil(io.files["gone"]); XCTAssertTrue(io.trashed.isEmpty, "rm, not the Trash")
        _ = try await redo.apply(undoing: false, io: io)
        XCTAssertEqual(io.files["gone"]?.hash, "recreated")
        // Changed since: not removed.
        io.files["gone"] = file("agent")
        do { _ = try await entry.apply(undoing: true, io: io); XCTFail("refused") } catch { XCTAssertEqual(error as? GitStagingError, .changed) }
        XCTAssertEqual(io.files["gone"]?.hash, "agent")
    }

    func testContentThatWasNotKeptCannotBeRedoneOrUndone() async throws {
        let io = FakeIO()
        io.files["a"] = file("after")
        let entry = ReviewUndoEntry(name: "Discard", changes: [.worktree(path: "a", before: ReviewFileState(kind: .file, hash: "before", bytes: nil, mode: "100644"), after: file("after"))])
        do { _ = try await entry.apply(undoing: true, io: io); XCTFail("refused") } catch { XCTAssertTrue(error is ReviewUndoError) }
        XCTAssertEqual(io.files["a"]?.hash, "after")
    }

    // MARK: Index

    func testStageUndoRestoresTheEntryOnlyIfItIsStillWhatTheActionWrote() async throws {
        let io = FakeIO()
        let before = GitIndexEntry(mode: "100644", blob: "b1"), after = GitIndexEntry(mode: "100644", blob: "b2")
        io.index["a"] = after
        let entry = ReviewUndoEntry(name: "Stage", changes: [.index([ReviewIndexChange(path: "a", before: before, after: after)])])
        let redo = try await entry.apply(undoing: true, io: io)
        XCTAssertEqual(io.index["a"], before)
        _ = try await redo.apply(undoing: false, io: io)
        XCTAssertEqual(io.index["a"], after)
        io.index["a"] = GitIndexEntry(mode: "100644", blob: "someone else")
        do { _ = try await entry.apply(undoing: true, io: io); XCTFail("refused") } catch { XCTAssertEqual(error as? GitStagingError, .changed) }
        XCTAssertEqual(io.index["a"]?.blob, "someone else")
    }

    func testUndoOfAStageOfAnIntentToAddFileWritesIntentToAddNotAnEmptyEntry() async throws {
        let io = FakeIO()
        let ita = GitIndexEntry(mode: "100644", blob: "empty", intentToAdd: true)
        io.index["n"] = GitIndexEntry(mode: "100644", blob: "content")
        let entry = ReviewUndoEntry(name: "Stage", changes: [.index([ReviewIndexChange(path: "n", before: ita, after: GitIndexEntry(mode: "100644", blob: "content"))])])
        _ = try await entry.apply(undoing: true, io: io)
        XCTAssertEqual(io.index["n"]?.intentToAdd, true)
    }

    func testSeveralPathsAreOneWriteAndAMismatchWritesNone() async throws {
        let io = FakeIO()
        io.index["a"] = GitIndexEntry(mode: "100644", blob: "a2"); io.index["b"] = GitIndexEntry(mode: "100644", blob: "other")
        let entry = ReviewUndoEntry(name: "Stage All Viewed", changes: [.index([
            ReviewIndexChange(path: "a", before: GitIndexEntry(mode: "100644", blob: "a1"), after: GitIndexEntry(mode: "100644", blob: "a2")),
            ReviewIndexChange(path: "b", before: GitIndexEntry(mode: "100644", blob: "b1"), after: GitIndexEntry(mode: "100644", blob: "b2"))])])
        do { _ = try await entry.apply(undoing: true, io: io); XCTFail("refused") } catch { XCTAssertEqual(error as? GitStagingError, .changed) }
        XCTAssertEqual(io.index["a"]?.blob, "a2", "the first path was not written either")
    }

    // MARK: Trash

    func testAnIntentToAddDiscardIsUndoneAsOneStepOrNotAtAll() async throws {
        let io = FakeIO()
        let ita = GitIndexEntry(mode: "100644", blob: "empty", intentToAdd: true)
        let item = WorkspaceTrashedItem(path: "n.txt", trashPath: "/Trash/n.txt")
        io.trashed[item.trashPath] = item
        let entry = ReviewUndoEntry(name: "Discard File", changes: [.trashed(path: "n.txt", item: item, rawHash: "raw", entry: ita)])
        // The path is occupied again: nothing happens.
        io.files["n.txt"] = file("other")
        do { _ = try await entry.apply(undoing: true, io: io); XCTFail("refused") } catch { XCTAssertTrue(error is ReviewUndoError) }
        XCTAssertEqual(io.writes, [])
        // An entry exists again: nothing happens.
        io.files["n.txt"] = nil; io.index["n.txt"] = GitIndexEntry(mode: "100644", blob: "x")
        do { _ = try await entry.apply(undoing: true, io: io); XCTFail("refused") } catch { XCTAssertTrue(error is ReviewUndoError) }
        XCTAssertEqual(io.writes, [])
        // Both free: the file comes back and the entry is intent-to-add again.
        io.index["n.txt"] = nil
        let redo = try await entry.apply(undoing: true, io: io)
        XCTAssertNotNil(io.files["n.txt"]); XCTAssertEqual(io.index["n.txt"]?.intentToAdd, true)
        _ = redo
    }

    func testAnIntentToAddUndoThatCannotWriteTheEntryPutsTheFileBackInTheTrash() async throws {
        let io = FakeIO()
        let item = WorkspaceTrashedItem(path: "n.txt", trashPath: "/Trash/n.txt")
        io.trashed[item.trashPath] = item
        io.files["n.txt"] = nil
        // The restored file is not in `files` with the hash the Trash move expects, so make the fake agree.
        let entry = ReviewUndoEntry(name: "Discard File", changes: [.trashed(path: "n.txt", item: item, rawHash: "trashed-n.txt", entry: GitIndexEntry(mode: "100644", blob: "empty", intentToAdd: true))])
        io.failIndexWrites = true
        do { _ = try await entry.apply(undoing: true, io: io); XCTFail("refused") } catch { XCTAssertEqual(error as? GitStagingError, .busy) }
        XCTAssertNil(io.files["n.txt"], "back in the Trash")
        XCTAssertEqual(io.writes.last, "trash n.txt")
    }

    func testRedoOfATrashedFileMovesItAgainAndKeepsTheNewItem() async throws {
        let io = FakeIO()
        let item = WorkspaceTrashedItem(path: "u.txt", trashPath: "/Trash/u.txt")
        io.files["u.txt"] = file("raw")
        let entry = ReviewUndoEntry(name: "Discard File", changes: [.trashed(path: "u.txt", item: item, rawHash: "raw", entry: nil)])
        let moved = try await entry.apply(undoing: false, io: io)
        XCTAssertNil(io.files["u.txt"])
        guard case .trashed(_, let newItem, _, _)? = moved.changes.first else { return XCTFail("a trashed change") }
        XCTAssertNotEqual(newItem.trashPath, item.trashPath)
    }

    // MARK: Stacks and size

    func testANewActionClearsRedoAndTheStackKeepsFiftyLevels() throws {
        var stacks = ReviewUndoStacks()
        let entry = ReviewUndoEntry(name: "Stage", changes: [])
        for _ in 0..<60 { stacks.record(entry) }
        XCTAssertEqual(stacks.undo.count, ReviewUndoLimits.levels)
        let popped = stacks.popUndo()
        stacks.pushRedo(try XCTUnwrap(popped))
        XCTAssertEqual(stacks.redoName, "Stage")
        stacks.record(entry)
        XCTAssertNil(stacks.redoName)
    }

    func testAnEntryCountsBothStringsOfEveryFile() {
        let entry = ReviewUndoEntry(name: "x", changes: [.worktree(path: "a", before: file("b", String(repeating: "x", count: 10)), after: file("a", String(repeating: "y", count: 7)))])
        XCTAssertEqual(entry.keptBytes, 17)
    }
}

// MARK: Partial undo and the entry cap

extension ReviewUndoTests {
    func testAnUndoRefusedPartwayKeepsWhatWasDoneAsARedoAndNamesTheFile() async throws {
        let io = FakeIO()
        io.index["a"] = GitIndexEntry(mode: "100644", blob: "a2")
        io.files["gone"] = FakeIO.file("x")
        let item = WorkspaceTrashedItem(path: "gone", trashPath: "/Trash/gone")
        io.trashed[item.trashPath] = item
        let entry = ReviewUndoEntry(name: "Discard 2 Files", changes: [
            .index([ReviewIndexChange(path: "a", before: GitIndexEntry(mode: "100644", blob: "a1"), after: GitIndexEntry(mode: "100644", blob: "a2"))]),
            .trashed(path: "gone", item: item, rawHash: "raw", entry: nil)])
        do { _ = try await entry.apply(undoing: true, io: io); XCTFail("stops at the second") } catch let partial as ReviewUndoPartial {
            XCTAssertEqual(io.index["a"]?.blob, "a1", "the first was undone")
            XCTAssertEqual(partial.applied.changes.count, 1)
            XCTAssertEqual(partial.errorDescription, "Undone in 1 of 2 files: Not undone: gone exists again")
            // The applied part can be redone.
            _ = try await partial.applied.apply(undoing: false, io: io)
            XCTAssertEqual(io.index["a"]?.blob, "a2")
        }
    }

    func testAnEntryOverTheCapDropsTheAfterBytesSoRedoIsRefusedButUndoWorks() async throws {
        let big = Data(count: 2_500_000)
        let entry = ReviewUndoEntry(name: "Discard", changes: [.worktree(
            path: "a", before: ReviewFileState(kind: .file, hash: "b", bytes: big, mode: "100644"),
            after: ReviewFileState(kind: .file, hash: "a", bytes: big, mode: "100644"))])
        let kept = entry.fittingTheCap()
        guard case .worktree(_, let before, let after) = kept.changes[0] else { return XCTFail("a work-tree change") }
        XCTAssertNotNil(before.bytes); XCTAssertNil(after.bytes)
        XCTAssertEqual(entry.fittingTheCap().keptBytes, big.count)
        let small = ReviewUndoEntry(name: "x", changes: [.worktree(path: "a", before: .absent, after: ReviewFileState(kind: .file, hash: "a", bytes: Data(count: 10), mode: "100644"))])
        XCTAssertEqual(small.fittingTheCap(), small)
    }
}

extension ReviewUndoTests {
    func testAnEntryNamesTheFilesItWroteWithWhatEachReplacedForUndoAndRedo() {
        func state(_ text: String) -> ReviewFileState { ReviewFileState(kind: .file, hash: text, bytes: Data(text.utf8), mode: "100644") }
        let entry = ReviewUndoEntry(name: "Discard 2 Files", changes: [
            .worktree(path: "a", before: state("before"), after: state("after")),
            .index([ReviewIndexChange(path: "i", before: nil, after: nil)]),
            .trashed(path: "t", item: WorkspaceTrashedItem(path: "t", trashPath: "/Trash/t"), rawHash: "r", entry: nil)])
        XCTAssertEqual(entry.changedFiles(undoing: true), [ReviewChangedFile(path: "a", replaced: Data("after".utf8))],
                       "an undo replaces the bytes the discard wrote")
        XCTAssertEqual(entry.changedFiles(undoing: false), [ReviewChangedFile(path: "a", replaced: Data("before".utf8))],
                       "a redo replaces the bytes the undo wrote")
    }

    func testAStepThatRemovesAFileHasNoTabToReload() {
        func state(_ text: String) -> ReviewFileState { ReviewFileState(kind: .file, hash: text, bytes: Data(text.utf8), mode: "100644") }
        // A discard recreated a deleted file: its undo removes it, its redo writes it again.
        let entry = ReviewUndoEntry(name: "Discard File", changes: [.worktree(path: "gone", before: .absent, after: state("recreated"))])
        XCTAssertEqual(entry.changedFiles(undoing: true), [], "the undo removes the file: a clean tab would load a missing file")
        XCTAssertEqual(entry.changedFiles(undoing: false), [ReviewChangedFile(path: "gone", replaced: Data())],
                       "the redo writes it; the file was absent, so a tab shows the empty text it had")
    }
}

#if canImport(AppKit)
import AppKit

@MainActor
final class ReviewUndoManagerTests: XCTestCase {
    func testTheManagerIsOffWhileBlockedAndRunsAStepOnlyWhenNothingElseDoes() async throws {
        let manager = ReviewUndoManager()
        manager.record(ReviewUndoEntry(name: "Stage File", changes: []))
        var blocked = false
        var ran = 0
        manager.isBlocked = { blocked }
        manager.perform = { entry, _ in ran += 1; return entry }
        XCTAssertTrue(manager.canUndo)
        blocked = true
        XCTAssertFalse(manager.canUndo); XCTAssertFalse(manager.canRedo)
        manager.undo()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(ran, 0)
        XCTAssertEqual(manager.stacks.undoName, "Stage File", "a refused start keeps the entry")
        blocked = false
        var started = 0, finished = 0
        manager.onStepStarted = { started += 1 }
        manager.onStepFinished = { finished += 1 }
        manager.undo()
        XCTAssertEqual(started, 1, "the step marks the owner busy before it runs")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(ran, 1); XCTAssertEqual(finished, 1)
        XCTAssertEqual(manager.stacks.redoName, "Stage File")
    }
}

/// Edit > Undo and Redo while a review is focused: the diff table answers them as the first responder, with the review's
/// own manager and names. The window's `undoManager` is not a way in (a window that was asked once keeps the manager it
/// made), so every check here asks the window first, as the Edit menu does while it validates.
@MainActor
final class ReviewUndoWindowTests: XCTestCase {
    private func window() -> NSWindow {
        NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
    }

    /// What the first responder, window and review say, for the message of a failing check.
    private func diagnostics(_ window: NSWindow, _ manager: UndoManager) -> String {
        let responder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
        let answered = window.firstResponder?.undoManager.map { String(describing: ObjectIdentifier($0)) } ?? "nil"
        return "first responder: \(responder); its undoManager: \(answered); the review's: \(ObjectIdentifier(manager))"
    }

    /// Only the review that is the focused document answers undo with its manager: with a notebook or an editor focused
    /// the review's manager is not the first responder's, so nothing of theirs can land in it (D4). `asksEarly` makes the
    /// window answer `undoManager` once before the review is focused, as the Edit menu does.
    private func checkResponderAnswers(asksEarly: Bool) {
        let window = window(), manager = ReviewUndoManager()
        let table = DiffTableView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView?.addSubview(table)
        table.reviewUndoManager = manager
        if asksEarly { XCTAssertFalse(window.undoManager === manager, "in the window but not focused") }
        table.undoIsFocused = true
        XCTAssertTrue(window.makeFirstResponder(table.table))
        XCTAssertTrue(window.firstResponder?.undoManager === manager, "focused. \(diagnostics(window, manager))")
        table.undoIsFocused = false
        XCTAssertFalse(window.firstResponder?.undoManager === manager, "focus moved to another document. \(diagnostics(window, manager))")
        table.undoIsFocused = true
        table.removeFromSuperview()
        XCTAssertFalse(window.firstResponder?.undoManager === manager, "gone with the table. \(diagnostics(window, manager))")
    }

    func testAReviewAnswersUndoOnlyWhileItIsTheFocusedDocument() {
        checkResponderAnswers(asksEarly: true)
    }

    func testTheSameWhenTheWindowWasNotAskedBefore() {
        checkResponderAnswers(asksEarly: false)
    }

    /// An unfocused review does not claim Undo and Redo: they reach whatever is next in the chain.
    func testAnUnfocusedReviewDoesNotRespondToUndoAndRedo() {
        let manager = ReviewUndoManager()
        let table = DiffTableView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        table.reviewUndoManager = manager
        XCTAssertFalse(table.table.responds(to: #selector(DiffNSTable.undo(_:))))
        XCTAssertFalse(table.table.responds(to: #selector(DiffNSTable.redo(_:))))
        table.undoIsFocused = true
        XCTAssertTrue(table.table.responds(to: #selector(DiffNSTable.undo(_:))))
        XCTAssertTrue(table.table.responds(to: #selector(DiffNSTable.redo(_:))))
        XCTAssertTrue(table.table.responds(to: #selector(NSTableView.reloadData)), "everything else as before")
    }

    /// A text field of the review (the find bar) is another first responder: its own undo is never the review's.
    func testATextFieldKeepsItsOwnUndo() {
        let window = window(), manager = ReviewUndoManager()
        let table = DiffTableView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let field = NSTextField(frame: NSRect(x: 200, y: 0, width: 150, height: 24))
        window.contentView?.addSubview(table)
        window.contentView?.addSubview(field)
        table.reviewUndoManager = manager
        table.undoIsFocused = true
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertFalse(window.firstResponder === table.table)
        XCTAssertFalse(window.firstResponder?.undoManager === manager, "typing in the field is not undone as a stage")
    }

    /// The menu items: the review's names while it is focused, off with nothing to undo, and off for a table that is
    /// not the focused document.
    func testTheEditMenuItemsCarryTheReviewsNamesAndStepsRunThroughIt() async throws {
        let window = window(), manager = ReviewUndoManager()
        let table = DiffTableView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView?.addSubview(table)
        table.reviewUndoManager = manager
        table.undoIsFocused = true
        XCTAssertTrue(window.makeFirstResponder(table.table))
        let undo = NSMenuItem(title: "Undo", action: #selector(DiffNSTable.undo(_:)), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: #selector(DiffNSTable.redo(_:)), keyEquivalent: "z")
        XCTAssertFalse(table.table.validateMenuItem(undo), "nothing to undo yet")

        var ran: [Bool] = []
        manager.perform = { entry, undoing in ran.append(undoing); return entry }
        manager.record(ReviewUndoEntry(name: "Stage Hunk", changes: []))
        XCTAssertTrue(table.table.validateMenuItem(undo))
        XCTAssertEqual(undo.title, "Undo Stage Hunk")
        XCTAssertFalse(table.table.validateMenuItem(redo))

        table.table.undo(nil)
        for _ in 0..<100 where ran.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(ran, [true], "the step ran through the review's manager")
        for _ in 0..<100 where !manager.canRedo { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(table.table.validateMenuItem(redo))
        XCTAssertEqual(redo.title, "Redo Stage Hunk")

        table.undoIsFocused = false
        XCTAssertFalse(table.table.validateMenuItem(redo), "a review that is not the focused document leaves undo alone")
    }
}
#endif

extension ReviewUndoTests {
    func testThePartialMessageCountsFilesNotChanges() async throws {
        let io = FakeIO()
        io.index["a"] = GitIndexEntry(mode: "100644", blob: "a2"); io.index["b"] = GitIndexEntry(mode: "100644", blob: "b2")
        io.files["gone"] = FakeIO.file("x")
        let item = WorkspaceTrashedItem(path: "gone", trashPath: "/Trash/gone")
        io.trashed[item.trashPath] = item
        let entry = ReviewUndoEntry(name: "Discard 3 Files", changes: [
            .index([ReviewIndexChange(path: "a", before: GitIndexEntry(mode: "100644", blob: "a1"), after: GitIndexEntry(mode: "100644", blob: "a2")),
                    ReviewIndexChange(path: "b", before: GitIndexEntry(mode: "100644", blob: "b1"), after: GitIndexEntry(mode: "100644", blob: "b2"))]),
            .trashed(path: "gone", item: item, rawHash: "raw", entry: nil)])
        XCTAssertEqual(entry.pathCount, 3)
        do { _ = try await entry.apply(undoing: true, io: io); XCTFail("stops at the third") } catch let partial as ReviewUndoPartial {
            XCTAssertEqual(partial.errorDescription, "Undone in 2 of 3 files: Not undone: gone exists again")
        }
    }
}
