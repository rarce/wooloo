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

    /// Why hunk and line actions are unavailable with `-w`. The staging core refuses a patch marked as made with
    /// `-w` with this same text.
    static let hunkActionsOffReason = "Hunk and line actions are off while whitespace is ignored"

    /// The note a view shows beside the disabled hunk and line actions; nil when they are available.
    var hunkActionsNote: String? { allowsHunkActions ? nil : Self.hunkActionsOffReason }
}

/// The changes `-w` hides, counted from two numstat results (plain and with `-w`) without reading any patch.
///
/// Every change `-w` hides is one old line and one new line that git matched while ignoring whitespace, so the
/// additions and the deletions of a file both fall by that count; additions are used. A path missing from the
/// `-w` result changed only in whitespace (a CRLF to LF conversion included: `-w` ignores a carriage return at
/// the end of a line). Never negative, and a path only in the `-w` result hides nothing. The count is a notice,
/// not an invariant: git's default diff is not guaranteed minimal on huge inputs.
struct WhitespaceOnlyChanges: Equatable, Sendable {
    /// Hidden changes by path, only for paths that hide any.
    private(set) var byPath: [String: Int] = [:]
    private var onlyWhitespacePaths: Set<String> = []

    init() {}

    init(plain: [String: WorkspaceLineCounts], ignoring: [String: WorkspaceLineCounts]) {
        for (path, counts) in plain {
            let kept = ignoring[path]
            // Only a positive difference counts: more additions with `-w` than without hides nothing.
            let hidden = counts.additions - (kept?.additions ?? 0)
            if hidden > 0 { byPath[path] = hidden }
            if counts.additions + counts.deletions > 0, (kept?.additions ?? 0) + (kept?.deletions ?? 0) == 0 {
                onlyWhitespacePaths.insert(path)
            }
        }
    }

    var total: Int { byPath.values.reduce(0, +) }

    /// "3 whitespace-only changes hidden", or nil when none are.
    var summary: String? { Self.text(total) }

    /// The same words for one file.
    func banner(for path: String) -> String? { Self.text(byPath[path] ?? 0) }

    /// Every change of the path is whitespace: its `-w` patch is empty, so it has no rows to carry a banner.
    func onlyWhitespace(_ path: String) -> Bool { onlyWhitespacePaths.contains(path) }

    /// `base` with each file of `diff` that hides changes carrying its banner.
    func decorations(for diff: ParsedDiff, base: DiffRowDecorations = .none) -> DiffRowDecorations {
        var result = base
        for file in diff.files {
            guard let banner = banner(for: file.path) else { continue }
            result.files[file.key, default: DiffFileDecoration()].banner = banner
        }
        return result
    }

    private static func text(_ count: Int) -> String? {
        count > 0 ? "\(count) whitespace-only change\(count == 1 ? "" : "s") hidden" : nil
    }
}
