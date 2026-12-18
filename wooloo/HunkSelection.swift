import Foundation

/// Applies the chosen changes of a patch to a file's bytes. It is the one piece stage, unstage and
/// discard share (#389): they differ only in which side of the patch the file is, and in where the
/// result goes. It works on bytes, never on text, so CR, a BOM, a missing final newline and any
/// other byte survive outside the lines it changes.
enum HunkSelection {
    /// Which side of the patch `base` is.
    enum Direction: Sendable {
        /// `base` is the patch's old side: the chosen changes are made (stage).
        case forward
        /// `base` is the patch's new side: the chosen changes are undone (unstage, discard).
        case reverse
    }

    /// Why a selection cannot be applied. None of them writes anything.
    enum Failure: Error, Equatable, Sendable {
        /// A line the patch names is not what `base` has at that position: the file moved since the patch.
        case baseDiffers(hunk: Int, line: Int)
        /// A line without a terminator (only a file's last one can lack it) would be followed by more
        /// content, which would glue two lines. Choose the line's own change too.
        case splitsFinalNewline
        /// The hunks are not in file order, or a hunk's raw bytes do not hold its lines.
        case malformedHunk
        /// No chosen line is a change of these hunks.
        case nothingSelected
    }

    /// Every changed line of `hunk`: choosing them all is choosing the whole hunk.
    static func changedLines(of hunk: DiffHunk) -> Set<DiffLineID> {
        var lines = Set<DiffLineID>()
        for (ordinal, line) in hunk.lines.enumerated() where line.kind != .context {
            lines.insert(.hunkLine(hunk.id, ordinal: ordinal))
        }
        return lines
    }

    /// The file's content with `chosen` applied. Positions are positions in `base`, so hunks that
    /// are not chosen are copied through and need no offset arithmetic.
    ///
    /// - Forward: a chosen `-` is dropped and a chosen `+` is added; an unchosen `-` stays and an
    ///   unchosen `+` is left out.
    /// - Reverse: the same walk with `+` and `-` swapped: a chosen `+` is dropped from `base` and a
    ///   chosen `-` is restored.
    static func apply(base: Data, hunks: [DiffHunk], chosen: Set<DiffLineID>, direction: Direction) throws -> Data {
        let bytes = [UInt8](base)
        let lines = lineRanges(of: bytes)
        var output = [UInt8]()
        output.reserveCapacity(bytes.count)
        var cursor = 0                       // the next base line not yet copied or dropped
        var openEnded = false                // the last emitted line had no terminator
        var touched = false

        func emit(_ slice: ArraySlice<UInt8>) throws {
            if openEnded { throw Failure.splitsFinalNewline }
            output.append(contentsOf: slice)
            if slice.last != 0x0A { openEnded = true }
        }

        for (hunkIndex, hunk) in hunks.enumerated() {
            let selected = hunk.lines.indices.filter { ordinal in
                hunk.lines[ordinal].kind != .context && chosen.contains(.hunkLine(hunk.id, ordinal: ordinal))
            }
            if selected.isEmpty { continue }
            touched = true
            let selectedSet = Set(selected)

            let first = (direction == .forward ? hunk.oldFirst : hunk.newFirst) - 1
            guard first >= cursor, first <= lines.count else { throw Failure.malformedHunk }
            while cursor < first { try emit(bytes[lines[cursor]]); cursor += 1 }

            for (ordinal, line) in hunk.lines.enumerated() {
                guard let content = patchContent(of: line, in: hunk) else { throw Failure.malformedHunk }
                // A line the base has: context always, and the side the base is of.
                let inBase: Bool
                let isChosen = selectedSet.contains(ordinal)
                switch (line.kind, direction) {
                case (.context, _), (.removed, .forward), (.added, .reverse): inBase = true
                default: inBase = false
                }
                if inBase {
                    guard cursor < lines.count, bytes[lines[cursor]].elementsEqual(content) else {
                        throw Failure.baseDiffers(hunk: hunkIndex, line: ordinal)
                    }
                    // A chosen change of the base's own side is the one that goes away.
                    if line.kind != .context && isChosen { cursor += 1 } else { try emit(bytes[lines[cursor]]); cursor += 1 }
                } else if isChosen {
                    try emit(content)
                }
            }
        }
        guard touched else { throw Failure.nothingSelected }
        while cursor < lines.count { try emit(bytes[lines[cursor]]); cursor += 1 }
        return Data(output)
    }

    /// The `index <old>..<new>` line of a file's header, as the full object names `git diff --full-index`
    /// prints. All zeros means "no such object" on that side. Nil when the header has no such line.
    static func indexLine(of headerRaw: Data) -> (old: String, new: String)? {
        for line in headerRaw.split(separator: 0x0A, omittingEmptySubsequences: true) {
            let text = String(decoding: line, as: UTF8.self)
            guard text.hasPrefix("index ") else { continue }
            let names = text.dropFirst("index ".count).split(separator: " ", maxSplits: 1)[0]
            let parts = names.components(separatedBy: "..")
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isHexDigit) }) else { return nil }
            return (parts[0], parts[1])
        }
        return nil
    }

    // MARK: Bytes

    /// Each line's range in `bytes`, terminator included; the last line may have none.
    private static func lineRanges(of bytes: [UInt8]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        while start < bytes.count {
            let end = bytes[start...].firstIndex(of: 0x0A).map { $0 + 1 } ?? bytes.count
            ranges.append(start..<end)
            start = end
        }
        return ranges
    }

    /// A patch line's content as the file has it: its bytes after the one-character prefix, with the
    /// terminator, or without the patch's own final LF when the file's line has no terminator.
    private static func patchContent(of line: DiffLine, in hunk: DiffHunk) -> ArraySlice<UInt8>? {
        let range = line.rawRange
        guard range.lowerBound >= 0, range.count >= 1, range.upperBound <= hunk.raw.count else { return nil }
        // An empty context line with no prefix at all (a patch made with `diff.suppressBlankEmpty`).
        if range.count == 1, hunk.raw[hunk.raw.startIndex + range.lowerBound] == 0x0A, !line.missingNewline { return [0x0A][...] }
        let slice = [UInt8](hunk.raw[(hunk.raw.startIndex + range.lowerBound + 1)..<(hunk.raw.startIndex + range.upperBound)])
        if line.missingNewline {
            guard slice.last == 0x0A else { return nil }
            return slice.dropLast()
        }
        return slice[...]
    }
}
