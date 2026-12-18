import Foundation

/// Where the selection goes after "Stage and Go to Next" and its siblings, decided only once the touched file's
/// patch has been read again: the list read that releases the busy state comes first, and a file whose patch is
/// not loaded has no hunks to choose from (design 4 of #394).
struct ReviewPendingNext: Equatable, Sendable {
    /// The file the action touched, and where it sat in the list.
    let path: String
    let fileIndex: Int
    /// The index, in that file, of the hunk the action started from.
    let hunkIndex: Int
}

/// One file of the list as the resolver sees it.
struct ReviewNextFile: Equatable, Sendable {
    enum Patch: Equatable, Sendable {
        /// Not read yet, or being read again.
        case pending
        /// Read; the hunks that have changed lines, in order.
        case loaded([DiffHunkID])
        /// Never has hunks to review (binary, a placeholder).
        case none
    }

    let path: String
    let patch: Patch
}

enum ReviewNextResolution: Equatable, Sendable {
    /// The touched file's patch is not loaded: look again after the next read.
    case wait
    /// Select this hunk's changed lines.
    case hunk(DiffHunkID)
    /// Select this file's header; its patch is not loaded, so the hunk comes with a later read (`ReviewPendingNext`
    /// for the file at hunk 0).
    case file(String)
    /// Nothing is left to go to.
    case none
}

enum ReviewNextTarget {
    static func resolve(_ pending: ReviewPendingNext, in files: [ReviewNextFile]) -> ReviewNextResolution {
        var start = min(pending.fileIndex, files.count)
        if let found = files.firstIndex(where: { $0.path == pending.path }) {
            switch files[found].patch {
            case .pending: return .wait
            case .loaded(let hunks) where !hunks.isEmpty:
                return .hunk(hunks[min(pending.hunkIndex, hunks.count - 1)])
            case .loaded, .none:
                start = found + 1
            }
        }
        for file in files[start...] {
            switch file.patch {
            case .loaded(let hunks) where !hunks.isEmpty: return .hunk(hunks[0])
            case .pending: return .file(file.path)
            case .loaded, .none: continue
            }
        }
        return .none
    }
}
