import Foundation

/// A hunk of the Git changes of the editor's text, with the text its old side refers to. Lines are 0-based and
/// those of splitting at "\n", as the gutter's change bars are (a "\r" stays on its line).
struct EditorHunk: Equatable, Sendable {
    /// The text `oldLine` and `oldCount` are relative to.
    enum Base: Equatable, Sendable {
        /// A hunk that is only staged: HEAD differs from the index here and the index equals the text.
        case head
        /// A hunk with unstaged changes: the index.
        case index
    }

    /// First line in the text, and how many lines it covers there (0 for a deletion, which sits before `newLine`).
    let newLine: Int
    let newCount: Int
    /// First line in the base text, and how many lines it covered there (0 for an addition).
    let oldLine: Int
    let oldCount: Int
    let base: Base

    var isStaged: Bool { base == .head }
    var isAddition: Bool { oldCount == 0 }
    var isDeletion: Bool { newCount == 0 }

    /// The hunks of `text` for its Git bases, sorted by line: every hunk of the index diff (base `.index`) and
    /// the hunks of the HEAD diff that no unstaged hunk touches (base `.head`). Where a staged and an unstaged
    /// hunk touch, the gutter draws one bar shaped by the HEAD one; here the unstaged hunk stays, because
    /// reverting or peeking at it means its old text, the index. Nothing when the index has no version of the
    /// file (untracked, ignored, or outside a repository).
    static func hunks(text: String, head: String?, index: String?) -> [EditorHunk] {
        guard let index else { return [] }
        let unstaged = EditorLineChanges.spans(from: index, to: text, base: .index)
        guard head != index else { return unstaged }
        let staged = EditorLineChanges.spans(from: head ?? "", to: text, base: .head)
            .filter { hunk in !unstaged.contains { $0.touches(hunk) } }
        return (unstaged + staged).sorted { $0.newLine < $1.newLine }
    }

    /// The hunk a drawn change (a gutter bar: `line`, `count`) belongs to: the first that touches its lines, a
    /// deletion's edge counting as its line.
    static func hunk(touching line: Int, count: Int, in hunks: [EditorHunk]) -> EditorHunk? {
        let probe = EditorHunk(newLine: line, newCount: count, oldLine: 0, oldCount: 0, base: .index)
        return hunks.first { $0.touches(probe) }
    }

    /// Whether the two cover a line in common, a deletion occupying the line it precedes.
    func touches(_ other: EditorHunk) -> Bool {
        newLine < other.newLine + max(other.newCount, 1) && other.newLine < newLine + max(newCount, 1)
    }
}
