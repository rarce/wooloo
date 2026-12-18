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

extension ParsedDiff {
    func rows(_ mode: DiffDisplayMode, expanded: Set<DiffGap>) -> [DiffRow] {
        var rows: [DiffRow] = []
        for (fileIndex, file) in files.enumerated() {
            rows.append(.file(file))
            let digits = file.lineNumberDigits
            func line(_ line: DiffLine) -> DiffRow {
                mode == .split ? .pair(line, line, digits: digits) : .line(line, digits: digits)
            }
            func gap(_ gap: DiffGap, from first: Int, to next: Int, oldDelta: Int) {
                guard let newLines = file.newLines, first < next, next - 1 <= newLines.count else { return }
                guard expanded.contains(gap) else { rows.append(.gap(gap, count: next - first)); return }
                for number in first..<next {
                    rows.append(line(DiffLine(kind: .context, text: newLines[number - 1], oldNumber: number + oldDelta,
                                              newNumber: number,
                                              syntax: number <= file.newSyntax.count ? file.newSyntax[number - 1] : [])))
                }
            }
            for (hunkIndex, hunk) in file.hunks.enumerated() {
                gap(DiffGap(file: fileIndex, hunk: hunkIndex),
                    from: hunkIndex == 0 ? 1 : file.hunks[hunkIndex - 1].newNext, to: hunk.newFirst,
                    oldDelta: hunk.oldFirst - hunk.newFirst)
                rows.append(.hunk(hunk.header))
                if mode == .split {
                    rows += Self.pairs(hunk.lines).map { .pair($0.0, $0.1, digits: digits) }
                } else {
                    rows += hunk.lines.map { .line($0, digits: digits) }
                }
            }
            if let last = file.hunks.last, let newLines = file.newLines {
                gap(DiffGap(file: fileIndex, hunk: file.hunks.count), from: last.newNext, to: newLines.count + 1,
                    oldDelta: last.oldNext - last.newNext)
            }
        }
        return rows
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

    static func pairs(_ lines: [DiffLine]) -> [(DiffLine?, DiffLine?)] {
        var result: [(DiffLine?, DiffLine?)] = []
        var index = 0
        var changes = blocks(lines)[...]
        while index < lines.count {
            if let block = changes.first, block.removed.lowerBound == index {
                changes.removeFirst()
                for offset in 0..<max(block.removed.count, block.added.count) {
                    result.append((offset < block.removed.count ? lines[block.removed.lowerBound + offset] : nil,
                                   offset < block.added.count ? lines[block.added.lowerBound + offset] : nil))
                }
                index = block.added.upperBound
            } else {
                result.append((lines[index], lines[index]))
                index += 1
            }
        }
        return result
    }
}
