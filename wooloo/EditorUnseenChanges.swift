import CodeEditSourceEditor
import Foundation

// "Changed on disk" (#444): the text the person last saw (the baseline) of a tab whose file was rewritten under
// it, what changed since, and what ends it. The rules are in `EditorDiskChange.swift`.

/// What a tab remembers of a file that changed on disk. In memory only: it is not in the session backup and goes
/// with the tab.
struct UnseenChange: Equatable {
    /// The saved text before the first reload since the person last looked.
    var baseline: String
    /// The hunks of the baseline against the saved text, 0-based, split at LF only; empty until the diff, which
    /// runs off the main thread, has answered.
    var hunks: [GutterView.LineChange] = []
    /// This Mac's time when wooloo detected the latest change, not the file's modification time.
    var changedAt: Date
    /// Changes with each reload, so an answer for an older text is dropped.
    var generation = UUID()
    /// Set when the hunks of a reload are applied; the shown editor consumes it to tint them once.
    var tint: UUID?
    /// The same hunks with their identities, for the gutter's rings (#481 N10).
    var marks: [EditorUnseenHunk] = []
    /// The reload `marks` were computed for. While it differs from `generation`, a newer reload is being read and the marks
    /// are of the text before it, so no caret change may see a hunk by them.
    var marksGeneration: UUID?
    /// The hunks the person has put the caret in: their rings are gone. It lives and goes with the baseline, so ending the
    /// baseline clears every ring, and a hunk that a later reload changes has another identity and is unseen again.
    var seen: Set<String> = []
}

extension EditorLineChanges {
    /// The changes of `text` against `base`, found on the line-change queue like the gutter's.
    static func unseenHunks(from base: String, to text: String) async
        -> (hunks: [GutterView.LineChange], marks: [EditorUnseenHunk]) {
        await withCheckedContinuation { continuation in
            EditorLineChangeCoordinator.queue.async { continuation.resume(returning: unseenAnalysis(from: base, to: text)) }
        }
    }
}

extension WorkspaceDocumentStore {
    /// A read has just replaced the buffer of the tab `id`, whose saved text was `previous`. Starts the baseline,
    /// keeps the one pending, or leaves none, and finds what changed off the main thread.
    func recordReload(_ id: String, backupID: UUID, previous: String, isFirstRead: Bool) {
        guard let index = documents.firstIndex(where: { $0.id == id && $0.backupID == backupID }) else { return }
        let document = documents[index]
        let decision = EditorUnseenBaseline.decision(
            isFile: document.kind == .file && !document.isUntitled, isFirstRead: isFirstRead,
            hasBaseline: document.unseen != nil, previous: previous, next: document.savedText, path: document.path)
        switch decision {
        case .none:
            // Too large to keep one, or not a file tab: a baseline that was pending no longer describes the text.
            if document.unseen != nil { documents[index].unseen = nil }
            return
        case .start:
            documents[index].unseen = UnseenChange(baseline: previous, changedAt: clock())
        case .keep:
            documents[index].unseen?.changedAt = clock()
        }
        let generation = UUID()
        documents[index].unseen?.generation = generation
        let (baseline, text) = (documents[index].unseen?.baseline ?? previous, document.savedText)
        Task { [weak self] in
            let (hunks, marks) = await EditorLineChanges.unseenHunks(from: baseline, to: text)
            guard let self, let current = self.documents.firstIndex(where: { $0.id == id && $0.backupID == backupID }),
                  self.documents[current].unseen?.generation == generation,
                  self.documents[current].savedText == text else { return }
            // The file went back to the text the person saw: nothing is unseen.
            if hunks.isEmpty {
                self.documents[current].unseen = nil
            } else {
                self.documents[current].unseen?.hunks = hunks
                self.documents[current].unseen?.marks = marks
                self.documents[current].unseen?.marksGeneration = generation
                self.documents[current].unseen?.tint = UUID()
            }
        }
    }

    /// The change has been seen: the notice, the tint and the tab's marker go. Closing the notice, closing "View
    /// Changes", a save and #450's Mark Viewed all end it here.
    func clearUnseen(_ id: String) {
        guard let index = documents.firstIndex(where: { $0.id == id }), documents[index].unseen != nil else { return }
        documents[index].unseen = nil
    }

    /// Opens "View Changes": the baseline against the saved text, which is the file as read from disk, never the
    /// buffer, so unsaved edits are not in it.
    func compareUnseen(_ id: String) {
        guard let document = document(id), let unseen = document.unseen else { return }
        var comparison = WorkspaceDiskComparison(documentID: id, location: document.location, path: document.path,
                                                  buffer: document.savedText, syntaxOverride: document.syntaxOverride,
                                                  mode: .sinceLastSeen)
        comparison.disk = unseen.baseline
        diskComparison = comparison
        let (before, now, path, location) = (unseen.baseline, document.savedText, document.path, document.location)
        Task {
            let result = await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
                Result { try WorkspaceFiles.comparisonPatch(disk: before, buffer: now, path: path) }
            }
            guard diskComparison?.id == comparison.id else { return }
            diskComparison?.isLoading = false
            switch result {
            case .success(let patch): diskComparison?.patch = patch
            case .failure(let error): diskComparison?.error = error.localizedDescription
            }
        }
    }

    /// "View Changes" was closed (or replaced): the change it showed has been seen, unless a reload brought other
    /// text meanwhile, which stays unseen.
    func acknowledge(_ closed: WorkspaceDiskComparison?) {
        guard let closed, closed.mode == .sinceLastSeen, diskComparison?.id != closed.id,
              let document = document(closed.documentID), document.savedText == closed.buffer else { return }
        clearUnseen(closed.documentID)
    }
}
