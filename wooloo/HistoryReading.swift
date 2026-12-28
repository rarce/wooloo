import Foundation

/// The output of the script of `WorkspaceFiles.history`. Every field ends with a NUL, which no name, title or path can
/// hold, and a word before each record says which one it is. The words are only looked for where a record starts.
enum HistoryParser {
    enum Problem: Error { case incomplete }

    /// Nil when the script answered that nothing changed since `signature`.
    static func parse(_ data: Data, mainLimit: Int, workLimit: Int) throws -> HistoryReading? {
        var fields = data.split(separator: 0, omittingEmptySubsequences: false)[...]
        func next() throws -> Data.SubSequence {
            guard let field = fields.popFirst() else { throw Problem.incomplete }
            return field
        }
        func text() throws -> String { String(decoding: try next(), as: UTF8.self) }
        func commit() throws -> HistoryCommit {
            let (id, short) = (try text(), try text())
            let parents = try text().split(separator: " ").map(String.init)
            let (subject, author) = (try text(), try text())
            guard let seconds = TimeInterval(try text()) else { throw Problem.incomplete }
            return HistoryCommit(id: id, shortHash: short, parents: parents, subject: subject, author: author,
                                 date: Date(timeIntervalSince1970: seconds))
        }

        var reading = HistoryReading()
        var baseRef = Data()
        reading.mainLimit = mainLimit
        reading.workLimit = workLimit
        // A script that was cut short never gets to its last record.
        while let field = fields.popFirst() {
            // `for-each-ref` ends each of its records with a line feed, whatever its format.
            switch field.first == 10 ? field.dropFirst() : field {
            case Data("same".utf8):
                return nil
            case Data("state".utf8):
                reading.signature = try text()
                reading.checkout = try text()
                reading.fetched = TimeInterval(try text()).map { Date(timeIntervalSince1970: $0) }
            case Data("base".utf8):
                let name = try text(), ref = Data(try next())
                let kind = try text()
                baseRef = ref
                reading.base = HistoryBase(name: name, branch: localBranch(of: ref, name: name), isHead: kind == "head")
                reading.branchCount = Int(try text().trimmingCharacters(in: .whitespaces)) ?? 0
            case Data("refs".utf8):
                // No name of a ref has a space or a line feed.
                for line in try next().split(separator: 10) {
                    let parts = line.split(separator: 32, omittingEmptySubsequences: false)
                    guard parts.count == 3, parts[0].starts(with: heads) else { continue }
                    let name = Data(parts[0].dropFirst(heads.count))
                    // A branch made from `origin/main` follows it, which publishes nothing.
                    let followsBase = Data(parts[2]) == baseRef && name != reading.base?.branch
                    reading.branches.append(HistoryBranch(name: name, head: String(decoding: parts[1], as: UTF8.self),
                                                          hasUpstream: !parts[2].isEmpty && !followsBase))
                }
            case Data("main".utf8):
                reading.main.append(try commit())
            case Data("work".utf8):
                let isBoundary = try text() == "-"
                let found = try commit()
                if isBoundary { reading.dates[found.id] = found.date } else { reading.work.append(found) }
            case Data("tip".utf8):
                let id = try text()
                guard let seconds = TimeInterval(try text()) else { throw Problem.incomplete }
                reading.dates[id] = Date(timeIntervalSince1970: seconds)
            case Data("unpushed".utf8):
                reading.unpushed = Set(try text().split(separator: "\n").map(String.init))
            case Data("worktrees".utf8):
                (reading.worktrees, reading.repository) = worktrees(try next())
            case Data("end".utf8):
                return reading
            default:
                throw Problem.incomplete
            }
        }
        throw Problem.incomplete
    }

    private static let heads = Data("refs/heads/".utf8)

    /// The local branch the base is, or that has the name of the remote one: `main` for `origin/main`.
    private static func localBranch(of ref: Data, name: String) -> Data? {
        if ref.starts(with: heads) { return Data(ref.dropFirst(heads.count)) }
        guard ref.starts(with: Data("refs/remotes/".utf8)) else { return nil }
        let rest = ref.dropFirst("refs/remotes/".utf8.count)
        return rest.firstIndex(of: UInt8(ascii: "/")).map { Data(rest[rest.index(after: $0)...]) }
    }

    /// `git worktree list --porcelain -z` with a line feed for each NUL and a byte 1 for each line feed of a path, without the
    /// bare worktrees and those whose folder is gone; and the main one, unless it is bare.
    private static func worktrees(_ data: Data) -> ([HistoryWorktree], main: String?) {
        var result: [HistoryWorktree] = []
        var path: String?, head = "", branch: Data?, isUsable = true
        // Git lists it first.
        var main: String?, isFirst = true
        func value(_ field: Data, _ name: String) -> Data? {
            field.starts(with: Data(name.utf8)) ? Data(field.dropFirst(name.utf8.count)) : nil
        }
        func finish() {
            if let path, isFirst { main = isUsable ? path : nil; isFirst = false }
            // A branch without a commit has a HEAD of zeros.
            if let path, isUsable, head.contains(where: { $0 != "0" }) {
                result.append(HistoryWorktree(path: path, head: head, branch: branch))
            }
            path = nil; head = ""; branch = nil; isUsable = true
        }
        for field in data.split(separator: 10, omittingEmptySubsequences: false) {
            if field.isEmpty {
                finish()
            } else if let found = value(field, "worktree ") {
                path = String(decoding: found.map { $0 == 1 ? 10 : $0 }, as: UTF8.self)
            } else if let found = value(field, "HEAD ") {
                head = String(decoding: found, as: UTF8.self)
            } else if let found = value(field, "branch refs/heads/") {
                branch = found
            } else if field == Data("bare".utf8) || value(field, "prunable") != nil {
                isUsable = false
            }
        }
        finish()
        return (result, main)
    }
}
