import Darwin
import Foundation

struct WorkspaceSearchOptions: Equatable {
    var query = ""
    var caseSensitive = false
    var wholeWord = false
    var regex = false
    var includeIgnored = false
    var include = ""
    var exclude = ""

    var isEmpty: Bool { query.isEmpty }
}

struct WorkspaceSearchLine: Identifiable, Equatable {
    let number: Int
    let text: String
    /// UTF-16 ranges of matches within `text`; empty for context lines.
    let matches: [NSRange]
    var id: Int { number }
}

struct WorkspaceSearchFile: Identifiable, Equatable {
    let path: String
    /// Lines grouped into excerpts; each excerpt is a run of consecutive line numbers.
    let excerpts: [[WorkspaceSearchLine]]
    let matchCount: Int
    var id: String { path }
}

struct WorkspaceSearchResult: Equatable {
    let files: [WorkspaceSearchFile]
    let matchCount: Int
    let truncated: Bool
}

/// One match, addressed so Replace Next can find it again in the file.
struct WorkspaceSearchMatchRef: Hashable {
    let path: String
    let line: Int
    let occurrence: Int
}

enum WorkspaceSearch {
    static let contextLines = 2
    /// Output lines kept from the search tool, including context; mirrors Zed's ~10k match cap.
    static let maximumOutputLines = 40_000

    static func expression(for options: WorkspaceSearchOptions) throws -> NSRegularExpression {
        var pattern = options.regex ? options.query : NSRegularExpression.escapedPattern(for: options.query)
        if options.wholeWord { pattern = "\\b(?:\(pattern))\\b" }
        do {
            return try NSRegularExpression(pattern: pattern, options: options.caseSensitive ? [] : [.caseInsensitive])
        } catch {
            throw WorkspaceFileError.message("Invalid regular expression")
        }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func search(_ options: WorkspaceSearchOptions, at location: WorkspaceFileLocation) throws -> WorkspaceSearchResult {
        let expression = try expression(for: options)
        let data = try WorkspaceFiles.shell(script(for: options), at: location, limit: 24_000_000)
        return parse(data, expression: expression, include: globs(options.include), exclude: globs(options.exclude))
    }

    // MARK: - Shell script

    /// Comma-separated globs; commas inside braces belong to the glob.
    static func globs(_ value: String) -> [String] {
        var result: [String] = []
        var current = ""
        var depth = 0
        for character in value {
            switch character {
            case "{": depth += 1; current.append(character)
            case "}": depth = max(0, depth - 1); current.append(character)
            case "," where depth == 0:
                result.append(current)
                current = ""
            default: current.append(character)
            }
        }
        result.append(current)
        return result.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.flatMap(expandBraces)
    }

    /// Expands `{a,b}` alternatives, which Git pathspecs do not understand.
    static func expandBraces(_ glob: String) -> [String] {
        guard let open = glob.firstIndex(of: "{"),
              let close = glob[open...].firstIndex(of: "}") else { return [glob] }
        let prefix = glob[..<open]
        let suffix = glob[glob.index(after: close)...]
        return glob[glob.index(after: open)..<close].split(separator: ",", omittingEmptySubsequences: false)
            .flatMap { expandBraces(String(prefix) + $0 + String(suffix)) }
    }

    /// A glob without a slash matches at any depth, like .gitignore.
    private static func pathspec(_ glob: String, exclude: Bool) -> String {
        let trimmed = glob.hasPrefix("/") ? String(glob.dropFirst()) : glob
        let anywhere = glob.contains("/") ? trimmed : "**/" + trimmed
        return exclude ? ":(exclude,glob)\(anywhere)" : ":(glob)\(anywhere)"
    }

    static func script(for options: WorkspaceSearchOptions) -> String {
        let q = WorkspaceFiles.quote
        var flags = ["-n", "-I", "-z", "-C", String(contextLines)]
        if !options.caseSensitive { flags.append("-i") }
        let include = globs(options.include)
        let exclude = globs(options.exclude)

        var gitFlags = ["--untracked"] + flags
        if options.includeIgnored { gitFlags.append("--no-exclude-standard") }
        let pathspecs = ["."] + include.map { pathspec($0, exclude: false) } + exclude.map { pathspec($0, exclude: true) }
        let specs = (include.isEmpty ? pathspecs : Array(pathspecs.dropFirst())).map(q).joined(separator: " ")
        // Word boundaries are applied by the expression, so the tool only prefilters lines.
        let pattern = q(options.query)
        let gitRegex = options.regex ? "-P" : "-F"

        var grepFlags = ["-r", "--null"] + flags.filter { $0 != "-z" } + [options.regex ? "-E" : "-F", "--exclude-dir=.git"]
        grepFlags += include.map { "--include=" + ($0 as NSString).lastPathComponent }
        grepFlags += exclude.filter { !$0.contains("/") }.map { "--exclude=" + ($0 as NSString).lastPathComponent }

        return """
        tmp=$(mktemp) || exit 3
        trap 'rm -f "$tmp" "$tmp.err"' EXIT
        if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
          git grep \(gitFlags.map(q).joined(separator: " ")) \(gitRegex) -e \(pattern) -- \(specs) >"$tmp" 2>"$tmp.err"
          status=$?
          if [ "$status" -gt 1 ] && [ \(q(gitRegex)) = '-P' ] && grep -qi 'perl' "$tmp.err"; then
            git grep \(gitFlags.map(q).joined(separator: " ")) -E -e \(pattern) -- \(specs) >"$tmp" 2>"$tmp.err"
            status=$?
          fi
        else
          echo WOOL_PLAIN_SEARCH
          grep \(grepFlags.map(q).joined(separator: " ")) -e \(pattern) . >"$tmp" 2>"$tmp.err"
          status=$?
        fi
        if [ "$status" -gt 1 ]; then cat "$tmp.err" >&2; exit "$status"; fi
        wc -l < "$tmp" | tr -d ' '
        head -n \(maximumOutputLines) "$tmp"
        """
    }

    // MARK: - Parsing

    /// Match whole path components. A double star spans zero or more directories,
    /// while fnmatch handles wildcards and character classes within a component.
    private static func matchesGlob(_ pattern: String, path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard pattern.contains("/") else { return fnmatch(pattern, String(parts.last ?? ""), 0) == 0 }
        var positions: Set<Int> = [0]
        for component in pattern.split(separator: "/") {
            if component == "**", let first = positions.min() {
                positions = Set(first...parts.count)
            } else {
                positions = Set(positions.compactMap { index in
                    guard index < parts.count, fnmatch(String(component), String(parts[index]), 0) == 0 else { return nil }
                    return index + 1
                })
            }
        }
        return positions.contains(parts.count)
    }

    private static func matches(in line: String, expression: NSRegularExpression) -> [NSTextCheckingResult] {
        expression.matches(in: line, range: NSRange(line.startIndex..., in: line)).filter { $0.range.length > 0 }
    }

    /// Parses `git grep -z` (path NUL line NUL text) and `grep --null` (path NUL line [:-] text).
    static func parse(_ data: Data, expression: NSRegularExpression, include: [String] = [], exclude: [String] = []) -> WorkspaceSearchResult {
        var lines = data.split(separator: 10)[...]
        var plain = false
        // The script prints the output line count first; skip anything SSH wrote before it.
        var total = 0
        while let first = lines.first {
            lines.removeFirst()
            let header = String(decoding: first, as: UTF8.self)
            if header == "WOOL_PLAIN_SEARCH" { plain = true }
            if let count = Int(header.trimmingCharacters(in: .whitespaces)) { total = count; break }
        }

        var order: [String] = []
        var byPath: [String: [Int: String]] = [:]
        for bytes in lines {
            let record = String(decoding: bytes.last == 13 ? bytes.dropLast() : bytes, as: UTF8.self)
            guard let nul = record.firstIndex(of: "\0") else { continue }
            var path = String(record[..<nul])
            if path.hasPrefix("./") { path.removeFirst(2) }
            let rest = record[record.index(after: nul)...]
            let digits = rest.prefix { $0.isNumber }
            guard let number = Int(digits), digits.endIndex < rest.endIndex else { continue }
            let body = String(rest[rest.index(after: digits.endIndex)...])
            if byPath[path] == nil { order.append(path) }
            byPath[path, default: [:]][number] = body
        }

        var files: [WorkspaceSearchFile] = []
        var matchCount = 0
        for path in order {
            if plain {
                if !include.isEmpty && !include.contains(where: { matchesGlob($0, path: path) }) { continue }
                if exclude.contains(where: { matchesGlob($0, path: path) }) { continue }
            }
            guard let numbered = byPath[path] else { continue }
            var excerpts: [[WorkspaceSearchLine]] = []
            var fileMatches = 0
            for number in numbered.keys.sorted() {
                let body = numbered[number] ?? ""
                let ranges = matches(in: body, expression: expression).map(\.range)
                fileMatches += ranges.count
                let line = WorkspaceSearchLine(number: number, text: body, matches: ranges)
                if let last = excerpts.last?.last, last.number == number - 1 {
                    excerpts[excerpts.count - 1].append(line)
                } else {
                    excerpts.append([line])
                }
            }
            // Drop excerpts that only hold context, e.g. when the tool and the expression disagree.
            excerpts = excerpts.filter { $0.contains { !$0.matches.isEmpty } }
            guard fileMatches > 0 else { continue }
            files.append(WorkspaceSearchFile(path: path, excerpts: excerpts, matchCount: fileMatches))
            matchCount += fileMatches
        }
        return WorkspaceSearchResult(files: files, matchCount: matchCount,
                                     truncated: total > maximumOutputLines)
    }

    // MARK: - Replace

    /// Expands the replacement like Zed: `$1` captures and `\n`, `\t`, `\\` escapes in regex
    /// mode, literal text otherwise.
    static func template(_ replacement: String, regex: Bool) -> String {
        guard regex else { return NSRegularExpression.escapedTemplate(for: replacement) }
        var result = ""
        var iterator = replacement.makeIterator()
        while let character = iterator.next() {
            guard character == "\\" else { result.append(character); continue }
            switch iterator.next() {
            case "n": result.append("\n")
            case "t": result.append("\t")
            case "\\": result.append("\\\\")
            case let other?: result.append("\\"); result.append(other)
            case nil: result.append("\\\\")
            }
        }
        return result
    }

    /// Replaces every match in one file, or only `occurrence` on `line` (1-based) when given.
    /// Saving checks the version read here, so a file changed meanwhile is rejected.
    @discardableResult
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func replace(in path: String, options: WorkspaceSearchOptions, replacement: String,
                        only target: WorkspaceSearchMatchRef? = nil, reviewed: WorkspaceSearchFile? = nil,
                        at location: WorkspaceFileLocation) throws -> Int {
        let expression = try expression(for: options)
        let contents = try WorkspaceFiles.read(path, at: location)
        let template = template(replacement, regex: options.regex)
        let reviewedLines = reviewed.map { file in
            Dictionary(uniqueKeysWithValues: file.excerpts.joined().filter { !$0.matches.isEmpty }.map { ($0.number, $0) })
        }
        var count = 0
        var output = ""
        // grep reports LF-delimited lines. Split on bytes so CRLF is preserved even
        // though Swift treats it as a single Character.
        let lines = contents.text.utf8.split(separator: 10, omittingEmptySubsequences: false)
        for (index, bytes) in lines.enumerated() {
            if index > 0 { output.append("\n") }
            let cr = bytes.last == 13
            let line = String(decoding: cr ? bytes.dropLast() : bytes, as: UTF8.self)
            let expected = reviewedLines?[index + 1]
            if (target == nil || target?.line == index + 1) && (reviewedLines == nil || expected != nil) {
                var found = matches(in: line, expression: expression)
                if let expected, expected.text != line || expected.matches != found.map(\.range) {
                    throw changedSinceSearch(path)
                }
                if let target {
                    guard found.indices.contains(target.occurrence) else { throw changedSinceSearch(path) }
                    found = [found[target.occurrence]]
                }
                let edited = NSMutableString(string: line)
                for match in found.reversed() {
                    edited.replaceCharacters(in: match.range, with: expression.replacementString(
                        for: match, in: line, offset: 0, template: template))
                }
                output += edited as String
                count += found.count
            } else {
                output += line
            }
            if cr { output.append("\r") }
        }
        if target != nil && count == 0 { throw changedSinceSearch(path) }
        if target == nil, let reviewed, count != reviewed.matchCount { throw changedSinceSearch(path) }
        guard count > 0 else { return 0 }
        _ = try WorkspaceFiles.save(output, path: path, expectedVersion: contents.version, at: location)
        return count
    }

    private static func changedSinceSearch(_ path: String) -> WorkspaceFileError {
        .message("\(path) changed since the search; search again")
    }

    /// UTF-16 range of a 1-based line, excluding its newline.
    static func range(ofLine line: Int, in text: NSString) -> NSRange? {
        var current = 1
        var location = 0
        while current < line {
            let next = text.range(of: "\n", options: [], range: NSRange(location: location, length: text.length - location))
            guard next.location != NSNotFound else { return nil }
            location = next.location + 1
            current += 1
        }
        let end = text.range(of: "\n", options: [], range: NSRange(location: location, length: text.length - location))
        return NSRange(location: location, length: (end.location == NSNotFound ? text.length : end.location) - location)
    }
}
