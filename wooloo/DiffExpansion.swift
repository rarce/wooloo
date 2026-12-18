import Foundation

/// Which gap of a file: the unchanged lines before a hunk, or, with no hunk, those after the last one.
struct DiffGapKey: Hashable, Sendable {
    let file: DiffFileKey
    let before: DiffHunkID?
}

/// How much of a gap is shown, counted from each end. A gap shows `fromTop` lines after the hunk above
/// it and `fromBottom` lines before the hunk below it; what is left between stays a gap row.
struct DiffGapReveal: Equatable, Sendable {
    var fromTop = 0
    var fromBottom = 0

    static let all = DiffGapReveal(fromTop: .max, fromBottom: 0)

    /// The lines revealed from each end of a gap of `size` lines: never more than the gap has.
    func clamped(to size: Int) -> (top: Int, bottom: Int) {
        let top = min(max(fromTop, 0), size)
        return (top, min(max(fromBottom, 0), size - top))
    }
}

/// The unchanged lines the person has asked to see, by gap. Nothing is revealed by default.
struct DiffExpansion: Equatable, Sendable {
    var revealed: [DiffGapKey: DiffGapReveal] = [:]

    func reveal(of gap: DiffGapKey) -> DiffGapReveal { revealed[gap] ?? DiffGapReveal() }

    mutating func revealAll(_ gap: DiffGapKey) { revealed[gap] = .all }
}
