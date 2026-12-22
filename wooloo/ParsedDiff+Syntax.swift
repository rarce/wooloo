import AppKit
import CodeEditLanguages
import CodeEditSourceEditor
import SwiftTreeSitter

extension DiffSyntaxSpan {
    init(range: Range<Int>, capture: CaptureName) {
        self.init(range: range, captureCode: capture.rawValue)
    }

    var capture: CaptureName { CaptureName(rawValue: captureCode) ?? .variable }
}

extension ParsedDiff {
    init(_ patch: String, old: String?, new: String?) {
        self = ParsedDiff(patch).withSides(old: old, new: new)
    }

    /// This diff with syntax colors from the whole files, without parsing the patch again.
    func withSides(old: String?, new: String?, syntaxOverride: String? = nil,
                   associations: [SyntaxAssociation] = []) -> ParsedDiff {
        files.count == 1 ? withSides(file: 0, old: old, new: new, syntaxOverride: syntaxOverride, associations: associations) : self
    }

    /// This diff with file `index` highlighted from its whole files; the other files, and so the identity
    /// of their rows, are untouched. A diff of many files takes its files' sides one at a time this way.
    func withSides(file index: Int, old: String?, new: String?, syntaxOverride: String? = nil,
                   associations: [SyntaxAssociation] = []) -> ParsedDiff {
        guard files.indices.contains(index) else { return self }
        var diff = self
        diff.attachSides(file: index, old: old, new: new, syntaxOverride: syntaxOverride, associations: associations)
        return diff
    }

    // MARK: Whole files

    /// Highlights each line from its whole file and keeps the new file for expanding unchanged
    /// lines. A side that no longer matches the patch (e.g. edited since) is ignored.
    private mutating func attachSides(file index: Int, old: String?, new: String?, syntaxOverride: String?, associations: [SyntaxAssociation]) {
        let oldLines = old.map(Self.lines), newLines = new.map(Self.lines)
        let lines = files[index].hunks.flatMap(\.lines)
        func matches(_ side: [String]?, _ number: (DiffLine) -> Int?) -> Bool {
            guard let side else { return false }
            return lines.allSatisfy { line in
                guard let value = number(line) else { return true }
                return value <= side.count && side[value - 1] == line.text
            }
        }
        let oldMatches = matches(oldLines) { $0.kind == .added ? nil : $0.oldNumber }
        let newMatches = matches(newLines) { $0.kind == .removed ? nil : $0.newNumber }
        guard oldMatches || newMatches, let sample = newMatches ? new : old else { return }
        let syntax = EditorSyntax.resolve(path: files[index].path, text: sample, override: syntaxOverride,
                                          associations: associations)
        let language = syntax.language
        var newDocument: DiffHighlighter.Document?
        var newSyntax: [[DiffSyntaxSpan]] = [], oldSyntax: [[DiffSyntaxSpan]] = []
        if newMatches, let new {
            if syntax.isConfiguration {
                newSyntax = DiffHighlighter.highlight(new, syntax: syntax)
            } else {
                newDocument = DiffHighlighter.Document(new, language: language)
                newSyntax = newDocument?.syntax() ?? []
            }
        }
        // Only removed lines take colors from the old file: it is skipped without any, parsed by
        // editing the new file's tree where the patch changed it, and queried only around them.
        let changes = Self.changes(files[index].hunks)
        let removed = changes.filter { $0.removed > 0 }.map { $0.old..<($0.old + $0.removed) }
        if oldMatches, let old, !removed.isEmpty {
            let document = newDocument?.reparsed(as: old, changes: changes) ?? DiffHighlighter.Document(old, language: language)
            oldSyntax = syntax.isConfiguration ? DiffHighlighter.highlight(old, syntax: syntax)
                : (document?.syntax(lines: removed) ?? [])
        }
        for hunk in files[index].hunks.indices {
            for ordinal in files[index].hunks[hunk].lines.indices {
                let line = files[index].hunks[hunk].lines[ordinal]
                if line.kind == .removed, let number = line.oldNumber, number <= oldSyntax.count {
                    files[index].hunks[hunk].lines[ordinal].syntax = oldSyntax[number - 1]
                } else if line.kind != .removed, let number = line.newNumber, number <= newSyntax.count {
                    files[index].hunks[hunk].lines[ordinal].syntax = newSyntax[number - 1]
                }
            }
        }
        if newMatches, var newLines {
            if new?.utf8.last == 10, newLines.last == "" { newLines.removeLast() }
            files[index].newLines = newLines
            files[index].newSyntax = newSyntax
        }
    }

    /// Each run of removed and added lines between context lines, in 0-based line numbers.
    static func changes(_ hunks: [DiffHunk]) -> [DiffHighlighter.Change] {
        var result: [DiffHighlighter.Change] = []
        for hunk in hunks {
            var old = hunk.oldFirst - 1, new = hunk.newFirst - 1
            var change: DiffHighlighter.Change?
            for line in hunk.lines {
                if line.kind == .context {
                    if let current = change { result.append(current) }
                    change = nil
                    old += 1
                    new += 1
                    continue
                }
                if change == nil { change = DiffHighlighter.Change(old: old, removed: 0, new: new, added: 0) }
                if line.kind == .removed {
                    change?.removed += 1
                    old += 1
                } else {
                    change?.added += 1
                    new += 1
                }
            }
            if let current = change { result.append(current) }
        }
        return result
    }
}
