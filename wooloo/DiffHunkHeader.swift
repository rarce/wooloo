import Foundation

/// Gives a hunk's header row its title. The default is git's `@@ -a,b +c,d @@ context` line; #6a
/// supplies a readable one.
protocol DiffHunkHeaderFormatting: Sendable {
    func title(for hunk: DiffHunk, in file: DiffFile) -> String
}

struct RawDiffHunkHeader: DiffHunkHeaderFormatting {
    func title(for hunk: DiffHunk, in file: DiffFile) -> String { hunk.header }
}
