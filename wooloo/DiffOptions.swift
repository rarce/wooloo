import Foundation

/// What changes the patch git is asked for. Reading options (#6a) set them; hunk actions need patches
/// made with the defaults.
struct DiffOptions: Equatable, Sendable {
    static let defaultContextLines = 3

    var ignoresWhitespace = false
    var contextLines = DiffOptions.defaultContextLines

    /// Appended to every diff command: the context size, and `-w` when whitespace is ignored.
    var gitArguments: [String] {
        ["--unified=\(contextLines)"] + (ignoresWhitespace ? ["-w"] : [])
    }

    /// With whitespace ignored the hunks no longer match the ones git would stage or revert.
    var allowsHunkActions: Bool { !ignoresWhitespace }
}
