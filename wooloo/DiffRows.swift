import Foundation

enum DiffDisplayMode: String, CaseIterable, Identifiable {
    case unified = "Unified"
    case split = "Split"

    static let storageKey = "DiffDisplayMode"

    var id: Self { self }
    var icon: String {
        switch self {
        case .unified: "rectangle.grid.1x2"
        case .split: "rectangle.split.2x1"
        }
    }
}

/// Unchanged lines before hunk `hunk` of file `file`; `hunk == hunks.count` is the end of the file.
struct DiffGap: Hashable {
    let file: Int
    let hunk: Int
}

enum DiffRow {
    case file(DiffFile)
    case hunk(String)
    case gap(DiffGap, count: Int)
    case line(DiffLine, digits: Int)
    case pair(DiffLine?, DiffLine?, digits: Int)
}

/// A built row with its identity and what to draw on it besides its text.
struct DiffRowItem {
    let id: DiffRowID
    let row: DiffRow
    let decoration: DiffRowDecoration?
}

/// Everything that decides which rows a diff has, besides the diff and the display mode. The defaults
/// give the rows the view has always shown.
struct DiffRowInputs {
    var expansion = DiffExpansion()
    var options = DiffOptions()
    var headers: any DiffHunkHeaderFormatting = HunkHeaderFormatter()
    var decorations = DiffRowDecorations.none
    /// Files shown by their header row only: no hunks, gaps or lines, so a file nobody opened costs nothing.
    var collapsedFiles: Set<DiffFileKey> = []
    /// False leaves the file header rows out: a host whose own heading says which file it shows (Compare with Disk).
    var showsFileHeaders = true
}

enum DiffRows {
    static func build(_ diff: ParsedDiff, mode: DiffDisplayMode, inputs: DiffRowInputs = DiffRowInputs()) -> [DiffRowItem] {
        var rows: [DiffRowItem] = []
        for (fileIndex, file) in diff.files.enumerated() {
            let key = file.key
            let digits = file.lineNumberDigits
            if inputs.showsFileHeaders {
                rows.append(DiffRowItem(id: DiffRowID(file: key, kind: .fileHeader, hunk: nil), row: .file(file),
                                        decoration: inputs.decorations.files[key].map { .file($0) }))
            }
            if inputs.collapsedFiles.contains(key) { continue }

            func lineRow(_ line: DiffLine, id: DiffLineID, hunk: DiffHunkID?) -> DiffRowItem {
                let decoration = inputs.decorations.lines[id]
                if mode == .split {
                    return DiffRowItem(id: DiffRowID(file: key, kind: .pair(old: id, new: id), hunk: hunk),
                                       row: .pair(line, line, digits: digits),
                                       decoration: decoration.map { .pair(old: $0, new: $0) })
                }
                return DiffRowItem(id: DiffRowID(file: key, kind: .line(id), hunk: hunk), row: .line(line, digits: digits),
                                   decoration: decoration.map { .line($0) })
            }
            func gap(_ gap: DiffGap, before hunk: DiffHunk?, from first: Int, to next: Int, oldDelta: Int) {
                guard let newLines = file.newLines, first < next, next - 1 <= newLines.count else { return }
                let size = next - first
                let (top, bottom) = inputs.expansion.reveal(of: DiffGapKey(file: key, before: hunk?.id)).clamped(to: size)
                func revealed(_ numbers: Range<Int>) {
                    for number in numbers {
                        let line = DiffLine(kind: .context, text: newLines[number - 1], oldNumber: number + oldDelta,
                                            newNumber: number,
                                            syntax: number <= file.newSyntax.count ? file.newSyntax[number - 1] : [])
                        rows.append(lineRow(line, id: .revealed(key, old: number + oldDelta, new: number), hunk: nil))
                    }
                }
                revealed(first..<(first + top))
                if size - top - bottom > 0 {
                    rows.append(DiffRowItem(id: DiffRowID(file: key, kind: .gap, hunk: hunk?.id),
                                            row: .gap(gap, count: size - top - bottom), decoration: nil))
                }
                revealed((next - bottom)..<next)
            }
            for (hunkIndex, hunk) in file.hunks.enumerated() {
                gap(DiffGap(file: fileIndex, hunk: hunkIndex), before: hunk,
                    from: hunkIndex == 0 ? 1 : file.hunks[hunkIndex - 1].newNext, to: hunk.newFirst,
                    oldDelta: hunk.oldFirst - hunk.newFirst)
                rows.append(DiffRowItem(id: DiffRowID(file: key, kind: .hunkHeader, hunk: hunk.id),
                                        row: .hunk(inputs.headers.title(for: hunk, in: file)),
                                        decoration: inputs.decorations.hunks[hunk.id].map { .hunk($0) }))
                func id(_ ordinal: Int) -> DiffLineID { .hunkLine(hunk.id, ordinal: ordinal) }
                if mode == .split {
                    for (old, new) in ParsedDiff.pairIndexes(hunk.lines) {
                        let oldID = old.map(id), newID = new.map(id)
                        let oldDecoration = oldID.flatMap { inputs.decorations.lines[$0] }
                        let newDecoration = newID.flatMap { inputs.decorations.lines[$0] }
                        rows.append(DiffRowItem(
                            id: DiffRowID(file: key, kind: .pair(old: oldID, new: newID), hunk: hunk.id),
                            row: .pair(old.map { hunk.lines[$0] }, new.map { hunk.lines[$0] }, digits: digits),
                            decoration: oldDecoration == nil && newDecoration == nil ? nil
                                : .pair(old: oldDecoration, new: newDecoration)))
                    }
                } else {
                    for (ordinal, line) in hunk.lines.enumerated() {
                        rows.append(lineRow(line, id: id(ordinal), hunk: hunk.id))
                    }
                }
            }
            if let last = file.hunks.last, let newLines = file.newLines {
                gap(DiffGap(file: fileIndex, hunk: file.hunks.count), before: nil, from: last.newNext,
                    to: newLines.count + 1, oldDelta: last.oldNext - last.newNext)
            }
        }
        return rows
    }
}

extension ParsedDiff {
    /// The rows of the view's `expanded` gaps, by index, as `build` takes them.
    func rows(_ mode: DiffDisplayMode, expanded: Set<DiffGap>) -> [DiffRow] {
        var expansion = DiffExpansion()
        for gap in expanded where files.indices.contains(gap.file) {
            let file = files[gap.file]
            expansion.revealAll(DiffGapKey(file: file.key, before: file.hunks.indices.contains(gap.hunk) ? file.hunks[gap.hunk].id : nil))
        }
        return DiffRows.build(self, mode: mode, inputs: DiffRowInputs(expansion: expansion)).map(\.row)
    }

    // MARK: Pairing

    /// Change blocks: each run of deletions followed by additions. Their lines pair up in order,
    /// as GitHub and diff-highlight do; context lines pair with themselves.
    static func blocks(_ lines: [DiffLine]) -> [(removed: Range<Int>, added: Range<Int>)] {
        var result: [(Range<Int>, Range<Int>)] = []
        var index = 0
        while index < lines.count {
            guard lines[index].kind != .context else { index += 1; continue }
            let removedStart = index
            while index < lines.count, lines[index].kind == .removed { index += 1 }
            let addedStart = index
            while index < lines.count, lines[index].kind == .added { index += 1 }
            result.append((removedStart..<addedStart, addedStart..<index))
        }
        return result
    }

    /// The lines of each split row, as indexes into `lines`: a removal with the addition in the same
    /// place of its change block, and a context line with itself.
    static func pairIndexes(_ lines: [DiffLine]) -> [(old: Int?, new: Int?)] {
        var result: [(old: Int?, new: Int?)] = []
        var index = 0
        var changes = blocks(lines)[...]
        while index < lines.count {
            if let block = changes.first, block.removed.lowerBound == index {
                changes.removeFirst()
                for offset in 0..<max(block.removed.count, block.added.count) {
                    result.append((offset < block.removed.count ? block.removed.lowerBound + offset : nil,
                                   offset < block.added.count ? block.added.lowerBound + offset : nil))
                }
                index = block.added.upperBound
            } else {
                result.append((index, index))
                index += 1
            }
        }
        return result
    }
}
