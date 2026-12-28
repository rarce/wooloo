import XCTest
@testable import wooloo

/// The words of the graph's rows: short ones to look at, whole ones to point at or to hear.
final class HistoryTextTests: XCTestCase {
    private func group(commits: Int = 3, isCut: Bool = false, behind: Int? = 0, stackedOn: String? = nil, unpushed: Int = 0,
                       isUnpublished: Bool = false, isCurrent: Bool = false) -> HistoryGroup {
        let commit = HistoryCommit(id: "a", shortHash: "a", parents: [], subject: "a", author: "Ada", date: .distantPast)
        return HistoryGroup(id: Data(), name: "topic", worktree: HistoryWorktree(path: "/work/topic", head: "a", branch: Data("topic".utf8)),
                            isCurrent: isCurrent, head: "a", commits: Array(repeating: commit, count: commits), attach: .main(0), isCut: isCut,
                            behind: behind, stackedOn: stackedOn, unpushed: unpushed, isUnpublished: isUnpublished, date: .distantPast)
    }

    private func landing(_ number: Int?) -> HistoryLanding {
        HistoryLanding(HistoryCommit(id: "1a2b3c4d5e", shortHash: "1a2b3c4", parents: [], subject: "Title" + (number.map { " (#\($0))" } ?? ""),
                                     author: "Ada", date: .distantPast))
    }

    func testAges() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let ages: [(Double, String)] = [(-90, "now"), (59, "now"), (60, "1m"), (3_599, "59m"), (3_600, "1h"), (86_399, "23h"), (86_400, "1d"),
                                        (13 * 86_400, "13d"), (14 * 86_400, "2w"), (364 * 86_400, "52w"), (365 * 86_400, "1y")]
        for (seconds, text) in ages { XCTAssertEqual(HistoryText.age(of: now.addingTimeInterval(-seconds), at: now), text, "\(seconds)") }
    }

    func testTheHeaderSaysOnlyWhatIsNotAsUsual() {
        XCTAssertEqual(HistoryText.status(of: group(), landing: nil), "")
        XCTAssertEqual(HistoryText.status(of: group(behind: 12, unpushed: 2), landing: nil), "↑2 ↓12")
        XCTAssertEqual(HistoryText.status(of: group(behind: nil), landing: nil), "")
        XCTAssertEqual(HistoryText.status(of: group(behind: 12, unpushed: 3, isUnpublished: true), landing: nil), "↑3 ↓12")
        XCTAssertEqual(HistoryText.status(of: group(behind: 12, unpushed: 3), landing: landing(588)), "Landed as #588")
        XCTAssertEqual(HistoryText.status(of: group(), landing: landing(nil)), "Landed as 1a2b3c4")
    }

    func testTheRestIsInWords() {
        XCTAssertEqual(HistoryText.spoken(group(behind: 12, stackedOn: "base", unpushed: 1, isCurrent: true), base: "origin/main", landing: nil),
                       "topic, On top of base, 1 commit not pushed, 12 behind origin/main, This Space's branch")
        XCTAssertEqual(HistoryText.tooltip(of: group(behind: 0, unpushed: 3, isUnpublished: true), base: "origin/main", landing: nil),
                       "topic\nNot published: 3 commits\n/work/topic")
        XCTAssertEqual(HistoryText.spoken(group(commits: 0), base: "main", landing: nil), "topic, No commits of its own")
        XCTAssertEqual(HistoryText.spoken(group(commits: 0, isCut: true), base: "main", landing: nil), "topic, Its commits were not read")
        XCTAssertEqual(HistoryText.spoken(group(), base: "main", landing: landing(5)), "topic, Landed on main as #5 (it may have been reverted since)")
    }

    func testTheAgentGoesFirst() {
        let agent = HistoryAgent(name: "dev-2", state: .blocked)
        XCTAssertEqual(HistoryText.spoken(group(), agent: agent, base: "main", landing: nil), "dev-2, needs you, topic")
        XCTAssertEqual(HistoryText.tooltip(of: group(), agent: agent, base: "main", landing: nil), "topic\ndev-2, needs you\n/work/topic")
        let commit = HistoryCommit(id: "abc", shortHash: "ab", parents: [], subject: "Fix it", author: "Ada", date: Date())
        XCTAssertEqual(HistoryText.spoken(commit, by: agent, on: "topic", isUnpushed: false), "Fix it, dev-2, topic, just now")
    }

    func testACommitSaysItsBranchAndWhetherItIsPushed() {
        let commit = HistoryCommit(id: "abc", shortHash: "ab", parents: [], subject: "Fix it", author: "Ada", date: Date())
        XCTAssertEqual(HistoryText.spoken(commit, on: "topic", isUnpushed: true), "Fix it, topic, not pushed, just now")
        XCTAssertEqual(HistoryText.spoken(commit, on: "topic", isUnpushed: false), "Fix it, topic, just now")
        XCTAssertTrue(HistoryText.tooltip(of: commit, isUnpushed: true).hasSuffix("abc, not pushed"))
    }
}
