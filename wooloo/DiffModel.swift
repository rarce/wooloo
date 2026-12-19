import Foundation

/// A syntax capture within one line, in UTF-16 offsets. `captureCode` is the editor's `CaptureName`
/// raw value, so the model needs no editor import; `ParsedDiff+Syntax.swift` gives `capture` back.
struct DiffSyntaxSpan {
    let range: Range<Int>
    let captureCode: Int8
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
    /// This line's bytes inside `DiffHunk.raw`, terminator included.
    var rawRange: Range<Int> = 0..<0
}

struct DiffHunk {
    let header: String
    let oldStart: Int, oldCount: Int, newStart: Int, newCount: Int
    var lines: [DiffLine] = []
    /// The hunk's bytes as the patch had them, from its `@@` line through its last body line and a
    /// `\ No newline at end of file` marker: CR, a BOM and the marker are all kept.
    var raw = Data()
    var id = DiffHunkID.unassigned

    /// First line of each side at or after the hunk; an empty side starts after `start`.
    var oldFirst: Int { oldCount == 0 ? oldStart + 1 : oldStart }
    var newFirst: Int { newCount == 0 ? newStart + 1 : newStart }
    var oldNext: Int { oldFirst + oldCount }
    var newNext: Int { newFirst + newCount }

    /// What git printed after the closing `@@`: usually the enclosing function.
    var functionContext: String {
        guard let close = header.range(of: "@@", range: header.index(header.startIndex, offsetBy: 2)..<header.endIndex) else { return "" }
        return header[close.upperBound...].trimmingCharacters(in: .whitespaces)
    }
}

struct DiffFile {
    /// What a file that is not valid UTF-8 says in its header.
    static let notUTF8Note = "Not UTF-8: shown with replacement characters; actions unavailable"

    var oldPath: String?
    var newPath: String?
    /// The paths' exact bytes, unquoted; a name that is not UTF-8 shows lossily in `oldPath`/`newPath`.
    var oldPathBytes: Data?
    var newPathBytes: Data?
    /// `new file mode`, `rename from`, `Binary files …` and similar extended header lines.
    var notes: [String] = []
    var hunks: [DiffHunk] = []
    /// The whole new file, when loaded, so unchanged lines between hunks can be shown.
    var newLines: [String]?
    var newSyntax: [[DiffSyntaxSpan]] = []
    /// The bytes from the `diff --git` line to the first hunk, without the not-UTF-8 mark.
    var headerRaw = Data()
    /// False when the file's bytes are not valid UTF-8, so its text has replacement characters.
    var isLossless = true
    var note: String? { isLossless ? nil : Self.notUTF8Note }
    /// The patch was made with `-w`: its context lines may come from the new side, so it is not a patch to
    /// stage, unstage or discard from. Read from the mark `WorkspaceFiles.patchText` writes, not from the content.
    var ignoresWhitespace = false

    var key: DiffFileKey { DiffFileKey(old: oldPathBytes, new: newPathBytes) }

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
    /// The line `WorkspaceFiles.patchText` puts in the header of a file that was not valid UTF-8.
    static let notUTF8Mark = "wooloo-note: not-utf8"
    /// The line `WorkspaceFiles.patchText` puts in the header of every file of a patch made with `-w`.
    static let ignoresWhitespaceMark = "wooloo-note: ignores-whitespace"

    var files: [DiffFile] = []
    /// Every file's text is exactly what its bytes say.
    var isLossless: Bool { files.allSatisfy(\.isLossless) }

    init(_ patch: String) {
        self.init(Data(patch.utf8))
    }

    /// Parses a patch from its bytes. Each file, from its `diff --git` line to the next, is judged on
    /// its own: one that is not valid UTF-8 is decoded with replacement characters and marked.
    init(_ patch: Data) {
        files = Self.parse(patch)
        for index in files.indices {
            for hunk in files[index].hunks.indices {
                Self.highlightEdits(&files[index].hunks[hunk].lines)
            }
            Self.assignIdentity(&files[index])
        }
    }

    /// Splits on LF only and drops a CR before it, so CRLF files line up with their patch.
    static func lines(_ text: String) -> [String] {
        text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { bytes in
            let line = Substring(bytes)
            return String(line.utf8.last == 13 ? line.dropLast() : line)
        }
    }

    // MARK: Identity

    private static func assignIdentity(_ file: inout DiffFile) {
        var seen: [UInt64: Int] = [:]
        let key = file.key
        for index in file.hunks.indices {
            let hunk = file.hunks[index]
            let first = hunk.lines.first { $0.kind != .context }
            let marker = first.map { $0.kind == .added ? "+" : "-" } ?? ""
            let hash = fnv1a(hunk.functionContext + "\n" + marker + (first?.text ?? ""))
            let occurrence = seen[hash, default: 0]
            seen[hash] = occurrence + 1
            file.hunks[index].id = DiffHunkID(file: key, hash: hash, occurrence: occurrence)
        }
    }

    /// 64-bit FNV-1a: the same on every run, unlike `Hasher`.
    static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return hash
    }

    // MARK: Parsing

    private static func parse(_ data: Data) -> [DiffFile] {
        let bytes = [UInt8](data)
        var files: [DiffFile] = []
        var file: DiffFile?
        var fileStart = 0
        /// Between `diff --git` and `---`, `+++`, `Binary files` or the first `@@`.
        var headerOpen = false
        var marked = false
        var whitespaceMarked = false
        var header: [UInt8] = []
        var diffLine: [UInt8] = []
        var hunk: DiffHunk?
        var hunkStart = 0, hunkEnd = 0
        var oldLine = 0, newLine = 0, oldLeft = 0, newLeft = 0

        func closeHunk() {
            if var current = hunk {
                current.raw = Data(bytes[hunkStart..<hunkEnd])
                file?.hunks.append(current)
            }
            hunk = nil
        }
        func closeFile(at end: Int) {
            closeHunk()
            guard var current = file else { return }
            if current.oldPath == nil && current.newPath == nil, let paths = headerPaths(diffLine) {
                current.oldPathBytes = Data(paths); current.newPathBytes = Data(paths)
                current.oldPath = String(decoding: paths, as: UTF8.self)
                current.newPath = current.oldPath
            }
            current.headerRaw = Data(header)
            let valid = String(data: Data(bytes[fileStart..<end]), encoding: .utf8) != nil
            current.isLossless = valid && !marked
            current.ignoresWhitespace = whitespaceMarked
            files.append(current)
            file = nil; headerOpen = false; marked = false; whitespaceMarked = false; header = []; diffLine = []
        }
        func startFile(at start: Int) {
            file = DiffFile()
            fileStart = start
            header = []; diffLine = []; marked = false; whitespaceMarked = false
        }

        var start = 0
        while start < bytes.count {
            let end = bytes[start...].firstIndex(of: 10) ?? bytes.count
            let next = min(end + 1, bytes.count)
            let content = bytes[start..<end]
            let text = String(decoding: content.last == 13 ? content.dropLast() : content, as: UTF8.self)
            defer { start = next }

            // Counts from the hunk header tell body lines apart from a following file's headers.
            if hunk != nil, oldLeft > 0 || newLeft > 0 {
                let body = String(text.dropFirst())
                let range = (start - hunkStart)..<(next - hunkStart)
                switch text.first {
                case "+":
                    hunk?.lines.append(DiffLine(kind: .added, text: body, oldNumber: nil, newNumber: newLine, rawRange: range))
                    newLine += 1; newLeft -= 1
                case "-":
                    hunk?.lines.append(DiffLine(kind: .removed, text: body, oldNumber: oldLine, newNumber: nil, rawRange: range))
                    oldLine += 1; oldLeft -= 1
                case "\\":
                    if let last = hunk?.lines.indices.last { hunk?.lines[last].missingNewline = true }
                default:
                    hunk?.lines.append(DiffLine(kind: .context, text: body, oldNumber: oldLine, newNumber: newLine, rawRange: range))
                    oldLine += 1; newLine += 1; oldLeft -= 1; newLeft -= 1
                }
                hunkEnd = next
                continue
            }
            if text.hasPrefix("\\"), let last = hunk?.lines.indices.last {
                hunk?.lines[last].missingNewline = true
                hunkEnd = next
            } else if text.hasPrefix("diff ") {
                closeFile(at: start)
                startFile(at: start)
                headerOpen = text.hasPrefix("diff --git ")
                header += bytes[start..<next]
                diffLine = Array(content)
            } else if text.hasPrefix("@@"), let counts = hunkHeader(text) {
                closeHunk()
                if file == nil { startFile(at: start) }
                headerOpen = false
                (oldLine, oldLeft, newLine, newLeft) = counts
                hunk = DiffHunk(header: text, oldStart: oldLine, oldCount: oldLeft, newStart: newLine, newCount: newLeft)
                hunkStart = start; hunkEnd = next
            } else if text.hasPrefix("--- ") {
                // Diffs without a `diff --git` line (e.g. an untracked file) start at `---`.
                if file == nil || file?.hunks.isEmpty == false || hunk != nil { closeFile(at: start); startFile(at: start) }
                headerOpen = false
                header += bytes[start..<next]
                let path = diffPath(content.dropFirst(4))
                file?.oldPathBytes = Data(path); file?.oldPath = String(decoding: path, as: UTF8.self)
            } else if text.hasPrefix("+++ ") {
                headerOpen = false
                if file != nil { header += bytes[start..<next] }
                let path = diffPath(content.dropFirst(4))
                file?.newPathBytes = Data(path); file?.newPath = String(decoding: path, as: UTF8.self)
            } else if headerOpen, file != nil, hunk == nil, text == notUTF8Mark {
                // Written by `WorkspaceFiles.patchText`: only here, and not part of the file's bytes.
                marked = true
            } else if headerOpen, file != nil, hunk == nil, text == ignoresWhitespaceMark {
                whitespaceMarked = true
            } else if !text.isEmpty, file != nil, hunk == nil {
                if text.hasPrefix("Binary files") { headerOpen = false }
                file?.notes.append(text)
                header += bytes[start..<next]
                if text.hasPrefix("rename from ") {
                    let path = unquote(content.dropFirst(12))
                    file?.oldPathBytes = Data(path); file?.oldPath = String(decoding: path, as: UTF8.self)
                }
                if text.hasPrefix("rename to ") {
                    let path = unquote(content.dropFirst(10))
                    file?.newPathBytes = Data(path); file?.newPath = String(decoding: path, as: UTF8.self)
                }
            }
        }
        closeFile(at: bytes.count)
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

    /// A `---` or `+++` path: unquoted, up to the tab git adds after a name with spaces, and without
    /// the `a/` or `b/` prefix.
    static func diffPath(_ value: ArraySlice<UInt8>) -> [UInt8] {
        var path: [UInt8]
        if value.first == 0x22 {
            path = unquote(value)
        } else {
            path = Array(value.prefix { $0 != 9 })
        }
        if path.count >= 2, path[1] == 0x2F, path[0] == 0x61 || path[0] == 0x62 { path.removeFirst(2) }
        return path
    }

    /// Git's C-style quoting: the whole text in double quotes with `\a \b \f \n \r \t \v \\ \"` and
    /// three-digit octal escapes. Text that is not quoted is returned as it is.
    static func unquote(_ value: ArraySlice<UInt8>) -> [UInt8] {
        guard value.first == 0x22 else { return Array(value) }
        var result: [UInt8] = []
        var index = value.index(after: value.startIndex)
        while index < value.endIndex {
            let byte = value[index]
            index = value.index(after: index)
            if byte == 0x22 { break }
            guard byte == 0x5C, index < value.endIndex else { result.append(byte); continue }
            let escaped = value[index]
            index = value.index(after: index)
            switch escaped {
            case 0x61: result.append(7)
            case 0x62: result.append(8)
            case 0x66: result.append(12)
            case 0x6E: result.append(10)
            case 0x72: result.append(13)
            case 0x74: result.append(9)
            case 0x76: result.append(11)
            case 0x30...0x37:
                var number = Int(escaped - 0x30)
                var digits = 1
                while digits < 3, index < value.endIndex, (0x30...0x37).contains(value[index]) {
                    number = number * 8 + Int(value[index] - 0x30)
                    index = value.index(after: index)
                    digits += 1
                }
                result.append(UInt8(truncatingIfNeeded: number))
            default: result.append(escaped)
            }
        }
        return result
    }

    /// The path of a file whose header has no `---` or `+++` lines (a binary file or a change of
    /// mode), from `diff --git a/X b/X`.
    private static func headerPaths(_ line: [UInt8]) -> [UInt8]? {
        let prefix = Array("diff --git ".utf8)
        guard line.starts(with: prefix) else { return nil }
        let rest = Array(line.dropFirst(prefix.count))
        func strip(_ path: [UInt8], _ letter: UInt8) -> [UInt8]? {
            path.count >= 2 && path[0] == letter && path[1] == 0x2F ? Array(path.dropFirst(2)) : nil
        }
        if rest.first == 0x22 {
            // A quoted name: read the first token to its closing quote.
            var index = 1
            while index < rest.count, rest[index] != 0x22 { index += rest[index] == 0x5C ? 2 : 1 }
            guard index < rest.count else { return nil }
            let first = unquote(rest[0...index])
            let second = index + 2 <= rest.count ? Array(rest[(index + 2)...]) : []
            guard let old = strip(first, 0x61), let new = strip(second.first == 0x22 ? unquote(second[...]) : second, 0x62),
                  old == new else { return nil }
            return old
        }
        let separator = Array(" b/".utf8)
        var from = 0
        while from + separator.count <= rest.count {
            if Array(rest[from..<(from + separator.count)]) == separator,
               let old = strip(Array(rest[..<from]), 0x61), let new = strip(Array(rest[(from + 1)...]), 0x62), old == new {
                return old
            }
            from += 1
        }
        return nil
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
    /// `asciiFastPath` is turned off only by the test that holds both paths to the same answer.
    static func wordDiff(_ old: String, _ new: String, asciiFastPath: Bool = true) -> ([Range<Int>], [Range<Int>])? {
        guard old != new, old.utf16.count <= maximumEmphasisLength, new.utf16.count <= maximumEmphasisLength else { return nil }
        // Most code is ASCII: there a byte is a character and a UTF-16 unit, so tokens are cut from the bytes
        // without breaking graphemes, the bulk of the cost on a large diff (#397).
        if asciiFastPath, let oldTokens = asciiTokens(old), let newTokens = asciiTokens(new) {
            return emphasis(oldTokens, newTokens, visible: max(asciiVisible(old), asciiVisible(new), 1),
                            length: { $0.utf8.count }, isBlank: { $0.utf8.allSatisfy(isASCIIWhitespace) })
        }
        return emphasis(tokens(old), tokens(new),
                        visible: max(old.filter { !$0.isWhitespace }.count, new.filter { !$0.isWhitespace }.count, 1),
                        length: { $0.count }, isBlank: { $0.allSatisfy(\.isWhitespace) })
    }

    /// The changed runs of each side, or nil when under 40% of the visible characters are kept. `length` counts a
    /// token's characters and `isBlank` says it is whitespace.
    private static func emphasis<Token: StringProtocol>(_ oldTokens: [Token], _ newTokens: [Token], visible: Int,
                                                         length: (Token) -> Int,
                                                         isBlank: (Token) -> Bool) -> ([Range<Int>], [Range<Int>])? {
        var oldChanged = Array(repeating: false, count: oldTokens.count)
        var newChanged = Array(repeating: false, count: newTokens.count)
        for change in newTokens.difference(from: oldTokens) {
            switch change {
            case .remove(let offset, _, _): oldChanged[offset] = true
            case .insert(let offset, _, _): newChanged[offset] = true
            }
        }
        // Like delta's max-line-distance: whole-line coloring reads better than scattered fragments.
        let kept = zip(oldTokens, oldChanged).filter { !$1 && !isBlank($0) }.reduce(0) { $0 + length($1.0) }
        guard Double(kept) / Double(visible) >= 0.4 else { return nil }
        return (ranges(oldTokens, oldChanged, isBlank: isBlank), ranges(newTokens, newChanged, isBlank: isBlank))
    }

    /// `Character.isWhitespace` for ASCII: space, tab, LF, VT, FF and CR.
    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }

    private static func asciiVisible(_ line: String) -> Int { line.utf8.reduce(0) { $0 + (isASCIIWhitespace($1) ? 0 : 1) } }

    /// `tokens(_:)` for a line that is all ASCII, nil otherwise: the same classes (letters, digits and `_`;
    /// whitespace; anything else one character at a time).
    private static func asciiTokens(_ line: String) -> [Substring]? {
        let utf8 = line.utf8
        var result: [Substring] = []
        var start = utf8.startIndex
        var currentClass = 0
        var index = start
        while index != utf8.endIndex {
            let byte = utf8[index]
            guard byte < 0x80 else { return nil }
            let isWord = (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 95
            let characterClass = isWord ? 1 : isASCIIWhitespace(byte) ? 2 : 3
            if index != start, currentClass != characterClass || characterClass == 3 {
                result.append(line[start..<index])
                start = index
            }
            currentClass = characterClass
            index = utf8.index(after: index)
        }
        if start != utf8.endIndex { result.append(line[start..<utf8.endIndex]) }
        return result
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

    private static func ranges<Token: StringProtocol>(_ tokens: [Token], _ changed: [Bool],
                                                      isBlank: (Token) -> Bool) -> [Range<Int>] {
        var flags = changed
        // Join changed words separated by whitespace into one highlighted run.
        for index in tokens.indices.dropFirst().dropLast()
        where !flags[index] && flags[index - 1] && flags[index + 1] && isBlank(tokens[index]) {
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
