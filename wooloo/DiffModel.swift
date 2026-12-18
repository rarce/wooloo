import AppKit
import CodeEditLanguages
import CodeEditSourceEditor
import SwiftTreeSitter

/// A syntax capture within one line, in UTF-16 offsets.
struct DiffSyntaxSpan {
    let range: Range<Int>
    let capture: CaptureName
}

struct DiffLine {
    enum Kind { case context, added, removed }

    let kind: Kind
    let text: String
    let oldNumber: Int?
    let newNumber: Int?
    var missingNewline = false
    /// Words changed within a paired edit, in UTF-16 offsets.
    var emphasis: [Range<Int>] = []
    /// Outer captures first, so inner ones paint over them.
    var syntax: [DiffSyntaxSpan] = []
}

struct DiffHunk {
    let header: String
    let oldStart: Int, oldCount: Int, newStart: Int, newCount: Int
    var lines: [DiffLine] = []

    /// First line of each side at or after the hunk; an empty side starts after `start`.
    var oldFirst: Int { oldCount == 0 ? oldStart + 1 : oldStart }
    var newFirst: Int { newCount == 0 ? newStart + 1 : newStart }
    var oldNext: Int { oldFirst + oldCount }
    var newNext: Int { newFirst + newCount }
}

struct DiffFile {
    var oldPath: String?
    var newPath: String?
    /// `new file mode`, `rename from`, `Binary files …` and similar extended header lines.
    var notes: [String] = []
    var hunks: [DiffHunk] = []
    /// The whole new file, when loaded, so unchanged lines between hunks can be shown.
    var newLines: [String]?
    var newSyntax: [[DiffSyntaxSpan]] = []

    var path: String {
        if let newPath, newPath != "/dev/null" { return newPath }
        return oldPath ?? ""
    }
    var status: String? {
        if oldPath == "/dev/null" || notes.contains(where: { $0.hasPrefix("new file") }) { return "Added" }
        if newPath == "/dev/null" || notes.contains(where: { $0.hasPrefix("deleted file") }) { return "Deleted" }
        if let oldPath, let newPath, oldPath != newPath { return "Renamed from \(oldPath)" }
        return nil
    }
    var additions: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .added }.count } }
    var deletions: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .removed }.count } }
    var lineNumberDigits: Int {
        let last = hunks.last?.lines.last
        return String(max(last?.oldNumber ?? 0, last?.newNumber ?? 0, newLines?.count ?? 0, 999)).count
    }
}

/// A unified diff (`git diff`, `git diff-tree -p`) parsed into files, hunks and numbered lines,
/// with word-level emphasis on edited lines and, given the whole files, syntax highlighting.
struct ParsedDiff {
    var files: [DiffFile] = []

    init(_ patch: String) {
        files = Self.parse(patch)
        for index in files.indices {
            for hunk in files[index].hunks.indices {
                Self.highlightEdits(&files[index].hunks[hunk].lines)
            }
        }
    }

    init(_ patch: String, old: String?, new: String?) {
        self = ParsedDiff(patch).withSides(old: old, new: new)
    }

    /// Splits on LF only and drops a CR before it, so CRLF files line up with their patch.
    static func lines(_ text: String) -> [String] {
        text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { bytes in
            let line = Substring(bytes)
            return String(line.utf8.last == 13 ? line.dropLast() : line)
        }
    }

    // MARK: Parsing

    private static func parse(_ text: String) -> [DiffFile] {
        var files: [DiffFile] = []
        var file: DiffFile?
        var hunk: DiffHunk?
        var oldLine = 0, newLine = 0, oldLeft = 0, newLeft = 0

        func closeHunk() {
            if let current = hunk { file?.hunks.append(current) }
            hunk = nil
        }
        func closeFile() {
            closeHunk()
            if let current = file { files.append(current) }
            file = nil
        }

        for line in lines(text) {
            // Counts from the hunk header tell body lines apart from a following file's headers.
            if hunk != nil, oldLeft > 0 || newLeft > 0 {
                let body = String(line.dropFirst())
                switch line.first {
                case "+":
                    hunk?.lines.append(DiffLine(kind: .added, text: body, oldNumber: nil, newNumber: newLine))
                    newLine += 1; newLeft -= 1
                case "-":
                    hunk?.lines.append(DiffLine(kind: .removed, text: body, oldNumber: oldLine, newNumber: nil))
                    oldLine += 1; oldLeft -= 1
                case "\\":
                    if let last = hunk?.lines.indices.last { hunk?.lines[last].missingNewline = true }
                default:
                    hunk?.lines.append(DiffLine(kind: .context, text: body, oldNumber: oldLine, newNumber: newLine))
                    oldLine += 1; newLine += 1; oldLeft -= 1; newLeft -= 1
                }
                continue
            }
            if line.hasPrefix("\\"), let last = hunk?.lines.indices.last {
                hunk?.lines[last].missingNewline = true
            } else if line.hasPrefix("diff ") {
                closeFile()
                file = DiffFile()
            } else if line.hasPrefix("@@"), let header = hunkHeader(line) {
                closeHunk()
                if file == nil { file = DiffFile() }
                (oldLine, oldLeft, newLine, newLeft) = header
                hunk = DiffHunk(header: line, oldStart: oldLine, oldCount: oldLeft, newStart: newLine, newCount: newLeft)
            } else if line.hasPrefix("--- ") {
                // Diffs without a `diff --git` line (e.g. an untracked file) start at `---`.
                if file == nil || file?.hunks.isEmpty == false || hunk != nil { closeFile(); file = DiffFile() }
                file?.oldPath = diffPath(line.dropFirst(4))
            } else if line.hasPrefix("+++ ") {
                file?.newPath = diffPath(line.dropFirst(4))
            } else if !line.isEmpty, file != nil, hunk == nil {
                file?.notes.append(line)
                if line.hasPrefix("rename from ") { file?.oldPath = String(line.dropFirst(12)) }
                if line.hasPrefix("rename to ") { file?.newPath = String(line.dropFirst(10)) }
            }
        }
        closeFile()
        return files
    }

    /// `@@ -old[,count] +new[,count] @@` → start and length of each side.
    private static func hunkHeader(_ line: String) -> (Int, Int, Int, Int)? {
        let parts = line.split(separator: " ")
        guard parts.count >= 3, parts[1].hasPrefix("-"), parts[2].hasPrefix("+") else { return nil }
        func range(_ part: Substring) -> (Int, Int)? {
            let numbers = part.dropFirst().split(separator: ",")
            guard let start = numbers.first.flatMap({ Int($0) }) else { return nil }
            return (start, numbers.count > 1 ? Int(numbers[1]) ?? 1 : 1)
        }
        guard let old = range(parts[1]), let new = range(parts[2]) else { return nil }
        return (old.0, old.1, new.0, new.1)
    }

    private static func diffPath(_ value: Substring) -> String {
        let path = String(value.split(separator: "\t", maxSplits: 1).first ?? value)
        if path.hasPrefix("a/") || path.hasPrefix("b/") { return String(path.dropFirst(2)) }
        return path
    }

    // MARK: Word-level emphasis

    private static let maximumEmphasisLength = 1_000

    private static func highlightEdits(_ lines: inout [DiffLine]) {
        for block in blocks(lines) {
            for offset in 0..<min(block.removed.count, block.added.count) {
                let old = block.removed.lowerBound + offset, new = block.added.lowerBound + offset
                guard let (oldEmphasis, newEmphasis) = wordDiff(lines[old].text, lines[new].text) else { continue }
                lines[old].emphasis = oldEmphasis
                lines[new].emphasis = newEmphasis
            }
        }
    }

    /// Diffs two lines by words, whitespace runs and punctuation with Swift's Myers
    /// `CollectionDifference`. Returns nil when the lines share too little for emphasis to help.
    private static func wordDiff(_ old: String, _ new: String) -> ([Range<Int>], [Range<Int>])? {
        guard old != new, old.utf16.count <= maximumEmphasisLength, new.utf16.count <= maximumEmphasisLength else { return nil }
        let oldTokens = tokens(old), newTokens = tokens(new)
        var oldChanged = Array(repeating: false, count: oldTokens.count)
        var newChanged = Array(repeating: false, count: newTokens.count)
        for change in newTokens.difference(from: oldTokens) {
            switch change {
            case .remove(let offset, _, _): oldChanged[offset] = true
            case .insert(let offset, _, _): newChanged[offset] = true
            }
        }
        // Like delta's max-line-distance: whole-line coloring reads better than scattered fragments.
        let kept = zip(oldTokens, oldChanged).filter { !$1 && !$0.allSatisfy(\.isWhitespace) }.reduce(0) { $0 + $1.0.count }
        let visible = max(old.filter { !$0.isWhitespace }.count, new.filter { !$0.isWhitespace }.count, 1)
        guard Double(kept) / Double(visible) >= 0.4 else { return nil }
        return (ranges(oldTokens, oldChanged), ranges(newTokens, newChanged))
    }

    private static func tokens(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var currentClass = 0
        for character in line {
            let characterClass = character.isLetter || character.isNumber || character == "_" ? 1
                : character.isWhitespace ? 2 : 3
            if currentClass == characterClass && characterClass != 3 {
                current.append(character)
            } else {
                if !current.isEmpty { result.append(current) }
                current = String(character)
                currentClass = characterClass
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func ranges(_ tokens: [String], _ changed: [Bool]) -> [Range<Int>] {
        var flags = changed
        // Join changed words separated by whitespace into one highlighted run.
        for index in tokens.indices.dropFirst().dropLast()
        where !flags[index] && flags[index - 1] && flags[index + 1] && tokens[index].allSatisfy(\.isWhitespace) {
            flags[index] = true
        }
        var result: [Range<Int>] = []
        var offset = 0
        for (token, flag) in zip(tokens, flags) {
            let next = offset + token.utf16.count
            if flag {
                if let last = result.last, last.upperBound == offset {
                    result[result.count - 1] = last.lowerBound..<next
                } else {
                    result.append(offset..<next)
                }
            }
            offset = next
        }
        return result
    }
}
