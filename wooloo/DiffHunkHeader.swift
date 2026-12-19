import Foundation

/// Gives a hunk's header row its title. `HunkHeaderFormatter` is the default of every host; git's `@@ -a,b +c,d @@ context` line is
/// `RawDiffHunkHeader`, for a caller that asks for it by name.
protocol DiffHunkHeaderFormatting: Sendable {
    func title(for hunk: DiffHunk, in file: DiffFile) -> String
}

struct RawDiffHunkHeader: DiffHunkHeaderFormatting {
    func title(for hunk: DiffHunk, in file: DiffFile) -> String { hunk.header }
}

/// What a hunk header's tooltip says: git's own line, and for a hunk that is in the index too (the All scope)
/// a second line saying how much of it is.
enum DiffHunkHeaderTooltip {
    static func text(raw: String, staged: DiffStagedState) -> String {
        switch staged {
        case .none: raw
        case .partial: raw + "\nPartly staged"
        case .full: raw + "\nAlso staged"
        }
    }
}
