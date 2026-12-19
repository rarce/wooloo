import Foundation

/// What a table draws on a diff's rows besides their text. The table renders whatever it is given;
/// the review surface, the notes and the reading options only produce values.
struct DiffFileDecoration: Equatable, Sendable {
    var viewed = false
    /// The file can be marked viewed (it has a key): its header shows the mark as a control (#417 N12).
    var canMarkViewed = false
    /// Unchanged lines of the file are shown: its header offers Fold (#417 F8). Set by the table's host.
    var contextRevealed = false
    /// The file no longer has changes; it stays, struck out, until the next manual refresh.
    var struckOut = false
    var banner: String?
    /// The listing's counts of a file the table shows without hunks (its patch not read yet), so its header does not
    /// say "+0 −0" for a file with changes.
    var listedAdditions: Int?
    var listedDeletions: Int?
}

enum DiffStagedState: Equatable, Sendable {
    case none, partial, full
}

struct DiffHunkDecoration: Equatable, Sendable {
    var staged = DiffStagedState.none
}

struct DiffLineDecoration: Equatable, Sendable {
    var noteCount = 0
    /// Its notes' anchors no longer match the text.
    var outdated = false
}

struct DiffRowDecorations: Equatable, Sendable {
    var files: [DiffFileKey: DiffFileDecoration] = [:]
    var hunks: [DiffHunkID: DiffHunkDecoration] = [:]
    var lines: [DiffLineID: DiffLineDecoration] = [:]

    static let none = DiffRowDecorations()
}

/// The decoration that matches one row.
enum DiffRowDecoration: Equatable, Sendable {
    case file(DiffFileDecoration)
    case hunk(DiffHunkDecoration)
    case line(DiffLineDecoration)
    /// A split row: its old side's line and its new side's.
    case pair(old: DiffLineDecoration?, new: DiffLineDecoration?)
}

extension DiffFileDecoration {
    /// The counts a file header shows: its hunks', or the listing's while its patch is not read. A file with no lines
    /// to count shows none (the caller leaves "+0 −0" out).
    static func shownCounts(file: DiffFile, decoration: DiffFileDecoration) -> (additions: Int, deletions: Int) {
        if file.hunks.isEmpty, let additions = decoration.listedAdditions, let deletions = decoration.listedDeletions {
            return (additions, deletions)
        }
        return (file.additions, file.deletions)
    }
}
