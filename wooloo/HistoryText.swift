import Foundation

/// The words of the graph of Explorer > History: what a row has room for, and everything else in its tooltip and for
/// VoiceOver. Foundation only.
enum HistoryText {
    /// "now", "4m", "2h", "3d", "5w", "2y".
    static func age(of date: Date, at now: Date) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
        switch minutes {
        case 0: return "now"
        case ..<60: return "\(minutes)m"
        case ..<(24 * 60): return "\(minutes / 60)h"
        case ..<(14 * 24 * 60): return "\(minutes / 60 / 24)d"
        case ..<(365 * 24 * 60): return "\(minutes / 60 / 24 / 7)w"
        default: return "\(minutes / 60 / 24 / 365)y"
        }
    }

    /// Beside the name of a branch, as in the list of Spaces: "↑2 ↓12"; or "Merged #588".
    static func status(of group: HistoryGroup, merge: HistoryMerge?) -> String {
        if let merge { return merge.number.map { "Merged #\($0)" } ?? "Merged" }
        var parts: [String] = []
        if group.unpushed > 0 { parts.append("↑\(group.unpushed)") }
        if let behind = group.behind, behind > 0 { parts.append("↓\(behind)") }
        return parts.joined(separator: " ")
    }

    /// The same in sentences, for the tooltip and VoiceOver.
    static func facts(of group: HistoryGroup, base: String, merge: HistoryMerge?) -> [String] {
        var facts: [String] = []
        if let merge {
            facts.append("Merged into \(base)" + (merge.number.map { " as #\($0)" } ?? ""))
        }
        if let stackedOn = group.stackedOn { facts.append("On top of \(stackedOn)") }
        if group.commits.isEmpty {
            facts.append(group.isCut ? "Its commits were not read" : "No commits of its own")
        } else if group.isUnpublished {
            facts.append("Not published: " + commits(group.unpushed))
        } else if group.unpushed > 0 {
            facts.append(commits(group.unpushed) + " not pushed")
        }
        if let behind = group.behind, behind > 0 { facts.append("\(behind) behind \(base)") }
        if group.isCut, !group.commits.isEmpty { facts.append("Has older commits that are not shown") }
        if group.isCurrent { facts.append("This Space's branch") }
        return facts
    }

    static func commits(_ count: Int) -> String { count == 1 ? "1 commit" : "\(count) commits" }

    static func tooltip(of group: HistoryGroup, agent: HistoryAgent? = nil, base: String, merge: HistoryMerge?) -> String {
        ([group.name] + [agent.flatMap(who)].compactMap { $0 } + facts(of: group, base: base, merge: merge) + [group.worktree?.path].compactMap { $0 }).joined(separator: "\n")
    }

    static func spoken(_ group: HistoryGroup, agent: HistoryAgent? = nil, base: String, merge: HistoryMerge?) -> String {
        ([agent.flatMap(who), group.name].compactMap { $0 } + facts(of: group, base: base, merge: merge)).joined(separator: ", ")
    }

    /// "dev-2, working".
    static func who(_ agent: HistoryAgent) -> String? {
        let parts = [agent.name, agent.state?.spokenName].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func tooltip(of commit: HistoryCommit, isUnpushed: Bool) -> String {
        [commit.subject, "\(commit.author), \(commit.commit.absoluteDate)", commit.id + (isUnpushed ? ", not pushed" : "")]
            .joined(separator: "\n")
    }

    static func spoken(_ commit: HistoryCommit, by agent: HistoryAgent? = nil, on branch: String, isUnpushed: Bool) -> String {
        [commit.subject, agent?.name, branch, isUnpushed ? "not pushed" : nil, commit.commit.relativeDate].compactMap { $0 }.joined(separator: ", ")
    }

    static func tooltip(ofBase base: HistoryBase, unpushed: Int, fetched: String?) -> String {
        var lines = [base.isHead ? "The history of \(base.name). There is no main branch to compare with." : "The branch the others are compared with"]
        if unpushed > 0 { lines.append(commits(unpushed) + " not pushed") }
        if let fetched { lines.append("Last fetched \(fetched)") }
        return lines.joined(separator: "\n")
    }

    static func older(than count: Int?) -> String { count.map { "Older than \($0) commits" } ?? "Without a common history" }
    static func more(_ count: Int) -> String { count == 1 ? "1 more branch" : "\(count) more branches" }
}
