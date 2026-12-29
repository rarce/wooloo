import XCTest
@testable import wooloo

final class HistoryNavigationTests: XCTestCase {
    private let rows: [HistoryRow] = {
        func commit(_ id: String) -> HistoryCommit {
            HistoryCommit(id: id, shortHash: id, parents: ["m"], subject: id, author: "Ada", date: .distantPast)
        }
        let group = HistoryGroup(id: Data("b1".utf8), name: "topic", worktree: nil, isCurrent: false, head: "t", commits: [commit("t")],
                                 attach: .main(0), isCut: false, behind: 0, stackedOn: nil, unpushed: 0, isUnpublished: false,
                                 date: .distantPast)
        return [
            HistoryRow(id: .group(group.id), content: .group(group, isFolded: false)),
            HistoryRow(id: .commit("t"), content: .commit(commit("t"), group: group)),
            HistoryRow(id: .commit("m"), content: .commit(commit("m"), group: nil)),
            HistoryRow(id: .run("m"), content: .run(count: 4, isOpen: false)),
        ]
    }()

    func testUpAndDownStayInTheList() {
        XCTAssertEqual(HistoryNavigation.row(from: nil, by: 1, in: rows), rows[0].id)
        XCTAssertEqual(HistoryNavigation.row(from: nil, by: -1, in: rows), rows[3].id)
        XCTAssertEqual(HistoryNavigation.row(from: rows[1].id, by: 1, in: rows), rows[2].id)
        XCTAssertEqual(HistoryNavigation.row(from: rows[3].id, by: 1, in: rows), rows[3].id)
        XCTAssertEqual(HistoryNavigation.row(from: rows[0].id, by: -1, in: rows), rows[0].id)
        XCTAssertNil(HistoryNavigation.row(from: nil, by: 1, in: []))
    }

    func testLeftGoesToTheHeaderAndThenFoldsIt() {
        XCTAssertEqual(HistoryNavigation.fold(true, at: rows[1].id, in: rows), .select(rows[0].id))
        XCTAssertEqual(HistoryNavigation.fold(true, at: rows[0].id, in: rows), .fold(rows[0]))
        XCTAssertNil(HistoryNavigation.fold(false, at: rows[0].id, in: rows), "It is open")
        XCTAssertNil(HistoryNavigation.fold(true, at: rows[2].id, in: rows), "The base has no header to fold")
        XCTAssertEqual(HistoryNavigation.fold(false, at: rows[3].id, in: rows), .fold(rows[3]))
        XCTAssertNil(HistoryNavigation.fold(true, at: nil, in: rows))
    }

    func testFoldsAreKeptByGroupAndByRun() {
        var folds = HistoryFolds()
        folds.set(rows[0], folded: true)
        folds.set(rows[3], folded: false)
        XCTAssertEqual(folds, HistoryFolds(groups: [Data("b1".utf8): true], runs: ["m"]))
        folds.set(rows[3], folded: true)
        XCTAssertEqual(folds.runs, [])
    }
}
