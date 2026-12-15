import Foundation

/// The `.gitignore` rules setup adds for the files a crew generates, as `herdr-crew init` decides them
/// (`init.rs`' `ignore_check`, `git.rs`' `ignore_rules` and `shared_rules`): a rule is added only when no
/// rule shared through the repository already ignores its paths, and the user's own lines stay as they are.
///
/// Git is asked through `CrewIgnoreGit`, so that tests can answer without it; without an answer, only exact
/// lines count and there is no warning, since an advisory check must not block setup.
struct CrewIgnoreGit: Sendable {
    /// The output of `git check-ignore --no-index --verbose --non-matching --stdin -z` for these NUL-ended
    /// paths. Exit status 1 only means that none is ignored, and is not an error.
    var checkIgnore: @Sendable (_ paths: Data) throws -> Data
    /// The output of `git ls-files -z -- <paths>`.
    var listFiles: @Sendable (_ paths: [String]) throws -> Data
}

enum CrewIgnoreRules {
    /// Each generated-file rule with the paths it must ignore. A directory rule needs both the directory,
    /// so that a rule for some of its files such as `*.txt` is not enough, and a file of the shape setup
    /// writes there, so that a whitelist's `*` does not hide a re-included `!*.txt`.
    static let generated: [(rule: String, samples: [String])] = [
        ("/.herdr/status.json", [".herdr/status.json"]),
        ("/.herdr/status.json.tmp", [".herdr/status.json.tmp"]),
        ("/.herdr/.herdr-crew-*.tmp", [".herdr/.herdr-crew-1-0.tmp"]),
        ("/.herdr/status.schema.json", [".herdr/status.schema.json"]),
        ("/.herdr/prompts/", [".herdr/prompts/", ".herdr/prompts/role.txt"]),
        ("/.herdr/codex/", [".herdr/codex/", ".herdr/codex/bindings/role.json"]),
    ]
    static let worktrees: (rule: String, samples: [String]) = ("/.worktrees/", [".worktrees/", ".worktrees/role/file"])

    /// The rule that decides a path, as Git reports it.
    struct Rule: Equatable, Sendable {
        /// The file holding the rule: relative to the root for the repository's own files, absolute for a
        /// global excludes file.
        let source: String
        let line: String
        let pattern: String

        /// A negated pattern (`!rule`) matches a path in order to keep it versioned.
        var ignores: Bool { !pattern.hasPrefix("!") }

        /// Whether the rule comes from a `.gitignore` inside the repository: the root one, which setup
        /// itself writes, or one in a subdirectory, which counts only when tracked.
        var inRepository: Bool {
            let parts = source.split(separator: "/", omittingEmptySubsequences: false)
            return parts.last == ".gitignore" && !source.hasPrefix("/")
                && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
        }
    }

    struct Check: Equatable, Sendable {
        /// What to append to `.gitignore`; empty when nothing is missing.
        var addition: String
        /// Set when an existing rule ignores `crew.toml` itself.
        var warning: String?
    }

    /// `git::ignore_rules`: the rule that decides each of `paths`, nil for a path no rule matches.
    static func answer(_ git: CrewIgnoreGit, paths: [String]) throws -> [Rule?] {
        var input = Data()
        for path in paths { input.append(Data(path.utf8)); input.append(0) }
        let output = try git.checkIgnore(input)
        let fields = output.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        var reported: [String: Rule?] = [:]
        var index = 0
        while index + 4 <= fields.count {
            let (source, line, pattern, path) = (fields[index], fields[index + 1], fields[index + 2], fields[index + 3])
            reported[path] = source.isEmpty ? .some(nil) : .some(Rule(source: source, line: line, pattern: pattern))
            index += 4
        }
        return try paths.map { path in
            guard let rule = reported[path] else { throw CrewSaveError.refused("git check-ignore did not report \(path)") }
            return rule
        }
    }

    /// `git::shared_rules`: whether each rule lives in a `.gitignore` the repository shares, as opposed to
    /// `.git/info/exclude` or an excludes file other clones do not have.
    static func shared(_ git: CrewIgnoreGit, rules: [Rule?]) -> [Bool] {
        let nested = Set(rules.compactMap { $0 }.filter { $0.inRepository && $0.source != ".gitignore" }.map(\.source)).sorted()
        var tracked = Set<String>()
        if !nested.isEmpty, let output = try? git.listFiles(nested) {
            tracked = Set(output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
        }
        return rules.map { rule in
            guard let rule, rule.inRepository else { return false }
            return rule.source == ".gitignore" || tracked.contains(rule.source)
        }
    }

    /// Whether an ignore line names the same path as a root-anchored rule, ignoring negation and the
    /// optional leading and trailing slashes: `!.herdr/prompts` matches `/.herdr/prompts/`.
    static func samePath(_ line: String, _ rule: String) -> Bool {
        func normalize(_ text: String) -> String {
            var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("!") { text.removeFirst() }
            while text.hasPrefix("/") { text.removeFirst() }
            while text.hasSuffix("/") { text.removeLast() }
            return text
        }
        return normalize(line) == normalize(rule)
    }

    /// `ignore_check`: what setup would append to a `.gitignore` holding `contents` (empty when there is
    /// none), and a warning when existing rules ignore `crew.toml`. `git` nil means Git cannot be asked.
    static func check(contents: String, worktrees withWorktrees: Bool, ignore: Bool, git: CrewIgnoreGit?) -> Check {
        var rules: [(rule: String, samples: [String])] = []
        if ignore {
            rules = generated
            if withWorktrees { rules.append(worktrees) }
        }
        var samples = rules.flatMap(\.samples)
        samples.append(CrewManifest.file)
        let decided = git.flatMap { try? answer($0, paths: samples) }
        let lines = contents.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
        }
        var warning: String?
        if let rule = decided?.last.flatMap({ $0 }), rule.ignores {
            warning = "Warning: \(rule.source):\(rule.line) ignores \(CrewManifest.file) with \(debug(rule.pattern)). "
                + "Git will not version the crew until that rule changes."
        }
        let sharedRules = decided.flatMap { decided in git.map { shared($0, rules: decided) } }
        // A shared .gitignore rule that ignores the path, such as `.herdr/`, already covers it. A negation
        // counts only when it names this rule's path: the team chose to version that file on purpose, while
        // a broad `!*.json` in a whitelist was never meant for the board. Git does not report negated
        // directories, so a `!` line naming the rule counts too. Otherwise Git's answer decides, even over an
        // exact line that a later negation undoes. Local and global excludes do not count: other clones lack
        // them. Without an answer from Git, setup falls back to exact lines.
        var next = 0
        var missing: [String] = []
        for (rule, ruleSamples) in rules {
            let range = next..<next + ruleSamples.count
            next = range.upperBound
            let covered: Bool
            if let decided, let sharedRules {
                covered = range.allSatisfy { index in
                    sharedRules[index] && (decided[index].map { $0.ignores || samePath($0.pattern, rule) } ?? false)
                } || lines.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("!") && samePath($0, rule) }
            } else {
                covered = lines.contains { samePath($0, rule) }
            }
            if !covered { missing.append(rule) }
        }
        guard !missing.isEmpty else { return Check(addition: "", warning: warning) }
        let separator = contents.isEmpty || contents.hasSuffix("\n") ? "" : "\n"
        return Check(addition: "\(separator)\n# Generated crew files\n\(missing.joined(separator: "\n"))\n", warning: warning)
    }

    /// A string as Rust's `{:?}` writes it, which is how the helper quotes the rule in its warning.
    static func debug(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += "\\u{" + String(scalar.value, radix: 16) + "}"
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}
