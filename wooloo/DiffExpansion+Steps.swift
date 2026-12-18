import Foundation

/// Where a gap is in its file, which decides the directions it can grow in.
enum DiffGapPosition: Equatable, Sendable {
    /// Before the first hunk: nothing above it, so it can only grow upward from the hunk below.
    case leading
    case between
    /// After the last hunk: it can only grow downward from the hunk above.
    case trailing
}

/// A run of unchanged lines the row builder can show: its key, how many lines it has and where it is.
struct DiffGapInfo: Equatable, Sendable {
    let key: DiffGapKey
    let size: Int
    let position: DiffGapPosition
}

/// Opening the unchanged lines between hunks a step at a time, a file whole, and folding them back.
extension DiffExpansion {
    /// Lines revealed by one step.
    static let stepSize = 20

    /// Which end of a gap grows.
    enum Direction: Equatable, Hashable, Sendable {
        /// The lines directly above the hunk that follows the gap.
        case up
        /// The lines directly below the hunk that precedes the gap.
        case down
    }

    /// The gaps of a file, in order, with nothing revealed. It follows the row builder's arithmetic (a gap
    /// exists only with the whole new file loaded, between `newNext` of one hunk and `newFirst` of the next) and
    /// a test keeps the two in agreement.
    static func gaps(of file: DiffFile) -> [DiffGapInfo] {
        guard let newLines = file.newLines, !file.hunks.isEmpty else { return [] }
        var result: [DiffGapInfo] = []
        for (index, hunk) in file.hunks.enumerated() {
            let first = index == 0 ? 1 : file.hunks[index - 1].newNext
            if first < hunk.newFirst, hunk.newFirst - 1 <= newLines.count {
                result.append(DiffGapInfo(key: DiffGapKey(file: file.key, before: hunk.id), size: hunk.newFirst - first,
                                          position: index == 0 ? .leading : .between))
            }
        }
        if let last = file.hunks.last, last.newNext < newLines.count + 1 {
            result.append(DiffGapInfo(key: DiffGapKey(file: file.key, before: nil), size: newLines.count + 1 - last.newNext,
                                      position: .trailing))
        }
        return result
    }

    /// Why a file offers no expansion, or nil when it does.
    static func expansionUnavailable(for file: DiffFile) -> String? {
        if file.hunks.isEmpty { return "Nothing to expand" }
        if file.newLines == nil { return "The whole file is not loaded" }
        return gaps(of: file).isEmpty ? "Nothing to expand" : nil
    }

    /// Lines of a gap still hidden.
    func hidden(in gap: DiffGapInfo) -> Int {
        let (top, bottom) = reveal(of: gap.key).clamped(to: gap.size)
        return gap.size - top - bottom
    }

    /// The directions a gap can still grow in: none once it is fully shown.
    func directions(of key: DiffGapKey, in file: DiffFile) -> Set<Direction> {
        guard let gap = Self.gaps(of: file).first(where: { $0.key == key }), hidden(in: gap) > 0 else { return [] }
        switch gap.position {
        case .leading: return [.up]
        case .between: return [.up, .down]
        case .trailing: return [.down]
        }
    }

    /// Reveals one more step at one end of a gap of `size` lines. The two ends never overlap: what is left
    /// is all the end being grown takes, and a gap that ends up fully shown is stored as such, so it stays
    /// open if the gap later grows.
    mutating func expand(_ key: DiffGapKey, _ direction: Direction, size: Int) {
        guard size > 0 else { return }
        var (top, bottom) = reveal(of: key).clamped(to: size)
        switch direction {
        case .up: bottom = min(bottom + Self.stepSize, size - top)
        case .down: top = min(top + Self.stepSize, size - bottom)
        }
        revealed[key] = top + bottom >= size ? .all : DiffGapReveal(fromTop: top, fromBottom: bottom)
    }

    /// Reveals every gap of the file: the whole file.
    mutating func expandFile(_ file: DiffFile) {
        for gap in Self.gaps(of: file) { revealAll(gap.key) }
    }

    /// No gap of the file has a hidden line. False for a file with no gaps.
    func isFullyExpanded(_ file: DiffFile) -> Bool {
        let gaps = Self.gaps(of: file)
        return !gaps.isEmpty && gaps.allSatisfy { hidden(in: $0) == 0 }
    }

    mutating func collapse(_ key: DiffGapKey) { revealed[key] = nil }

    mutating func collapse(file: DiffFileKey) {
        for key in revealed.keys where key.file == file { revealed[key] = nil }
    }

    mutating func collapseAll() { revealed = [:] }

    /// What is still true after the diff was rebuilt: reveals of files and hunks that exist in `new` are kept
    /// (the row builder clamps them to the new gap), the others dropped. The gap after the last hunk has no hunk
    /// in its key, so it is kept only when the file's last hunk has the same id in both diffs.
    func pruned(from old: ParsedDiff, to new: ParsedDiff) -> DiffExpansion {
        var oldLast: [DiffFileKey: DiffHunkID] = [:]
        for file in old.files where oldLast[file.key] == nil { oldLast[file.key] = file.hunks.last?.id }
        var current: [DiffFileKey: DiffFile] = [:]
        for file in new.files where current[file.key] == nil { current[file.key] = file }
        var result = DiffExpansion()
        for (key, reveal) in revealed {
            guard let file = current[key.file] else { continue }
            if let before = key.before {
                guard file.hunks.contains(where: { $0.id == before }) else { continue }
            } else {
                guard let last = file.hunks.last?.id, oldLast[key.file] == last else { continue }
            }
            result.revealed[key] = reveal
        }
        return result
    }
}

/// What Expand Context and Collapse Context do around the selected hunk (design 6 of #394). Foundation-only, so the
/// commands are tested without a table.
extension DiffExpansion {
    /// The gap after `hunk`, when it has lines still hidden: the one before the next hunk, or the file's last.
    func gapAfter(_ hunk: DiffHunkID, in diff: ParsedDiff) -> (gap: DiffGapInfo, file: DiffFile)? {
        guard let file = diff.files.first(where: { $0.key == hunk.file }),
              let index = file.hunks.firstIndex(where: { $0.id == hunk }) else { return nil }
        let before = index + 1 < file.hunks.count ? file.hunks[index + 1].id : nil
        guard let gap = Self.gaps(of: file).first(where: { $0.key.before == before }), hidden(in: gap) > 0 else { return nil }
        return (gap, file)
    }

    /// Reveals one more step below `hunk`; false when nothing is hidden there.
    mutating func expandAfter(_ hunk: DiffHunkID, in diff: ParsedDiff) -> Bool {
        guard let (gap, _) = gapAfter(hunk, in: diff) else { return false }
        expand(gap.key, .down, size: gap.size)
        return true
    }

    func hasReveals(in file: DiffFileKey) -> Bool { revealed.keys.contains { $0.file == file } }

    /// Folds every reveal of the file; false when it had none.
    mutating func collapseReveals(in file: DiffFileKey) -> Bool {
        guard hasReveals(in: file) else { return false }
        collapse(file: file)
        return true
    }
}

