import Markdown
import SwiftUI
import XCTest
@testable import wooloo

private actor GitHubFailureBox {
    private(set) var text: String
    init(_ text: String) { self.text = text }
    func set(_ text: String) { self.text = text }
}

private actor GitHubReadFixture {
    var requests: [String] = []
    var shouldFail = false
    var slowRoot: String?
    var emptyResults = false
    var repository = WorkspaceGitHubRepository(nameWithOwner: "team/app", url: "https://github.com/team/app", hasIssuesEnabled: true)

    func closeAll() {
        emptyResults = true
        repository.issues = .init(totalCount: 0)
        repository.pullRequests = .init(totalCount: 0)
    }
    func fail() { shouldFail = true }
    func delay(_ root: String) { slowRoot = root }
    func read(_ location: WorkspaceFileLocation, kind: WorkspaceGitHubKind) async throws -> [WorkspaceGitHubItem] {
        requests.append(location.root + "|" + kind.rawValue)
        if location.root == slowRoot { try await Task.sleep(for: .milliseconds(80)) }
        if shouldFail { throw WorkspaceFileError.message("HTTP 403: API rate limit exceeded") }
        if emptyResults { return [] }
        return [WorkspaceGitHubItem(number: 7, title: location.root + kind.rawValue,
                                    url: "https://github.com/team/app/issues/7", author: nil)]
    }
}

@MainActor
final class WorkspaceGitHubTests: XCTestCase {
    func testDiscussionMarkdownPreservesFormattedTextAfterComments() throws {
        let markdown = """
            <!-- template
            instructions --> <!-- extra --> Keep **this**.

            Before <!-- inline -->after.

            `<!-- literal -->`
            """
        var rewriter = GitHubDiscussionMarkdown(itemURL: nil)
        let blocks = Array(rewriter.rewrite(Markdown.Document(parsing: markdown)).children)
        XCTAssertEqual(blocks.count, 3)
        let first = try XCTUnwrap(blocks.first as? Paragraph)
        XCTAssertEqual(first.plainText, "Keep this.")
        XCTAssertTrue(first.children.contains { $0 is Strong })
        XCTAssertEqual((blocks.dropFirst().first as? Paragraph)?.plainText, "Before after.")
        XCTAssertEqual((blocks.last as? Paragraph)?.plainText, "`<!-- literal -->`")
    }

    func testDiscussionMarkdownResolvesRelativeImagesFromIssuesAndPullRequests() {
        let document = Markdown.Document(parsing: """
            ![Setup](../blob/main/docs/setup.png?raw=true "Guide")

            ![External](HTTPS://example.org/demo.png)
            """)
        for page in ["issues", "pull"] {
            var rewriter = GitHubDiscussionMarkdown(itemURL: URL(string: "https://github.com/team/app/\(page)/7"))
            let images = rewriter.rewrite(document).children.compactMap { $0.child(at: 0) as? Markdown.Image }
            XCTAssertEqual(images.map(\.source), [
                "https://github.com/team/app/blob/main/docs/setup.png?raw=true",
                "https://example.org/demo.png"
            ])
            XCTAssertEqual(images.first?.title, "Guide")
        }
    }

    func testDiscussionMarkdownLeavesOnlyAltTextForUnsupportedImages() {
        let document = Markdown.Document(parsing: """
            ![Local](file:///private/tmp/demo.png)

            ![Credentials](https://name@example.org/demo.png)
            """)
        var rewriter = GitHubDiscussionMarkdown(itemURL: nil)
        let images = rewriter.rewrite(document).children.compactMap { $0.child(at: 0) as? Markdown.Image }
        XCTAssertEqual(images.map(\.plainText), ["Local", "Credentials"])
        XCTAssertTrue(images.allSatisfy { $0.source == nil })
    }

    private func location(_ root: String = "/repo", machine: HerdrMachineProfile? = nil) -> WorkspaceFileLocation {
        WorkspaceFileLocation(machine: machine, session: "test", workspaceID: "w1", workspaceLabel: "Test", root: root)
    }

    private func model(_ fixture: GitHubReadFixture) -> WorkspaceGitHubModel {
        WorkspaceGitHubModel(loadRepository: { _ in await fixture.repository }, loadItems: { location, kind, _ in
            try await fixture.read(location, kind: kind)
        })
    }

    func testTabSwitchReusesCacheAndRefreshKeepsStaleResultsOnFailure() async {
        let fixture = GitHubReadFixture()
        let model = model(fixture)
        await model.load(location(), kind: .issues)
        let issues = model.items
        await model.load(location(), kind: .prs)
        XCTAssertNotEqual(model.items, issues)
        await model.load(location(), kind: .issues)
        XCTAssertEqual(model.items, issues)
        let requests = await fixture.requests
        XCTAssertEqual(requests.count, 2)
        await fixture.fail()
        await model.load(location(), kind: .issues, refresh: true)
        XCTAssertEqual(model.items, issues)
        XCTAssertTrue(model.error?.contains("limit") == true)
        XCTAssertFalse(model.isLoading)
    }

    /// The section keeps its height for a list, also with nothing open; a sign-in or an error takes what it says (#585).
    func testOnlyAListTakesRoomFromTheFiles() async {
        let fixture = GitHubReadFixture()
        let model = WorkspaceGitHubModel(loadRepository: { _ in await fixture.repository },
                                         loadItems: { location, kind, _ in try await fixture.read(location, kind: kind) })
        let location = WorkspaceFileLocation(machine: nil, session: "s", workspaceID: "w", workspaceLabel: "w", root: "/one")
        XCTAssertFalse(model.needsRoom, "nothing is known yet")
        await model.load(location, kind: .issues)
        XCTAssertTrue(model.needsRoom)
        // An error over earlier rows still lists them.
        await fixture.fail()
        await model.load(location, kind: .issues, refresh: true)
        XCTAssertNotNil(model.error)
        XCTAssertTrue(model.needsRoom)
        await model.load(location, kind: .prs)
        XCTAssertNil(model.items)
        XCTAssertFalse(model.needsRoom, "only the error to show")
        model.showsDetail = true
        XCTAssertTrue(model.needsRoom, "an open item is read in the same room as before")
        let closed = GitHubReadFixture()
        await closed.closeAll()
        let empty = WorkspaceGitHubModel(loadRepository: { _ in await closed.repository },
                                         loadItems: { location, kind, _ in try await closed.read(location, kind: kind) })
        await empty.load(location, kind: .issues)
        XCTAssertEqual(empty.items, [])
        XCTAssertTrue(empty.needsRoom, "no open issues")
        await empty.load(location, kind: .prs)
        XCTAssertEqual(empty.items, [])
        XCTAssertTrue(empty.needsRoom, "no open pull requests")
    }

    func testTheSectionsHeightFollowsWhatItShows() {
        func panel(applies: Bool = true, folded: Bool = false, room: Bool = false) -> GitHubPanelHeight {
            GitHubPanelHeight(applies: applies, folded: folded, needsRoom: room)
        }
        XCTAssertEqual(panel(applies: false, room: true).height(in: 700, chosen: 300), 0)
        XCTAssertNil(panel().height(in: 700, chosen: 300), "its content's own height")
        XCTAssertNil(panel(folded: true, room: true).height(in: 700, chosen: nil))
        let list = panel(room: true)
        XCTAssertEqual(list.height(in: 700, chosen: nil), 350)
        XCTAssertEqual(list.height(in: 700, chosen: 240), 240)
        XCTAssertEqual(list.height(in: 700, chosen: 40), 160)
        XCTAssertEqual(list.height(in: 700, chosen: 690), 510, "Explorer keeps its minimum")
        XCTAssertEqual(list.height(in: 200, chosen: nil), 160)
    }

    func testFailedNewContextNeverShowsPreviousSpacesResults() async {
        let fixture = GitHubReadFixture()
        let model = model(fixture)
        await model.load(location(), kind: .issues)
        await fixture.fail()
        await model.load(location("/other"), kind: .issues)
        XCTAssertNil(model.items)
        XCTAssertNotNil(model.error)
    }

    func testLateResponseCannotReplaceNewContext() async {
        let fixture = GitHubReadFixture()
        await fixture.delay("/slow")
        let model = model(fixture)
        let old = Task { await model.load(location("/slow"), kind: .issues) }
        // Let the old load enter its deliberately slow request.
        while await fixture.requests.isEmpty { await Task.yield() }
        await model.load(location("/fast"), kind: .prs)
        await old.value
        XCTAssertEqual(model.items?.first?.title, "/fastprs")
        XCTAssertEqual(model.context, WorkspaceGitHubModel.contextKey(location("/fast")))
    }

    func testListContinuationRequiresMoreOpenItemsAndPreservesRepositoryHost() throws {
        let repository = WorkspaceGitHubRepository(nameWithOwner: "team/app", url: "https://git.example.org/team/app",
                                                  hasIssuesEnabled: true, issues: .init(totalCount: 50),
                                                  pullRequests: .init(totalCount: 126))
        XCTAssertNil(repository.truncatedTotal(for: .issues, showing: 50))
        XCTAssertNil(repository.truncatedTotal(for: .prs, showing: 0))
        XCTAssertEqual(repository.truncatedTotal(for: .prs, showing: 50), 126)
        for (kind, path, query) in [(WorkspaceGitHubKind.issues, "issues", "is:issue is:open"), (.prs, "pulls", "is:pr is:open")] {
            let url = try XCTUnwrap(repository.openListURL(kind))
            XCTAssertEqual(url.host, "git.example.org")
            XCTAssertEqual(url.path, "/team/app/" + path)
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, [URLQueryItem(name: "q", value: query)])
        }
    }

    func testCollapsedPanelLoadsBothTotalsWithoutFetchingLists() async throws {
        let fixture = GitHubReadFixture()
        let repository = try JSONDecoder().decode(WorkspaceGitHubRepository.self, from: Data("""
            {"nameWithOwner":"team/app","url":"https://github.com/team/app","hasIssuesEnabled":true,
             "issues":{"totalCount":123},"pullRequests":{"totalCount":0}}
            """.utf8))
        let model = WorkspaceGitHubModel(loadRepository: { _ in repository }, loadItems: { location, kind, _ in
            try await fixture.read(location, kind: kind)
        })
        await model.load(location(), kind: .issues, includeItems: false)
        XCTAssertEqual(model.repository?.count(.issues), 123)
        XCTAssertEqual(model.repository?.count(.prs), 0)
        XCTAssertNil(model.items)
        let requests = await fixture.requests
        XCTAssertTrue(requests.isEmpty)
        await model.load(location(), kind: .issues)
        XCTAssertEqual(model.items?.count, 1)
        XCTAssertEqual(model.repository?.count(.issues), 123)
        await model.load(nil, kind: .issues, includeItems: false)
        XCTAssertNil(model.repository)
    }

    func testExpandedRefreshInvalidatesTheOtherTab() async {
        let fixture = GitHubReadFixture()
        let model = model(fixture)
        await model.load(location(), kind: .prs)
        await model.load(location(), kind: .issues)
        await fixture.closeAll()
        await model.load(location(), kind: .issues, refresh: true)
        await model.load(location(), kind: .prs)
        XCTAssertEqual(model.repository?.count(.prs), 0)
        XCTAssertEqual(model.items, [])
    }

    func testCollapsedRefreshInvalidatesBothListsOnlyForItsContext() async {
        let fixture = GitHubReadFixture()
        let model = model(fixture)
        await model.load(location("/other"), kind: .issues)
        await model.load(location(), kind: .issues)
        await model.load(location(), kind: .prs)
        await model.load(location(), kind: .prs, includeItems: false)
        await fixture.closeAll()
        await model.load(location(), kind: .prs, refresh: true, includeItems: false)
        XCTAssertEqual(model.repository?.count(.issues), 0)
        XCTAssertEqual(model.repository?.count(.prs), 0)
        XCTAssertNil(model.items)
        let collapsedRequests = await fixture.requests
        XCTAssertEqual(collapsedRequests.count, 3)

        await model.load(location(), kind: .prs)
        XCTAssertEqual(model.items, [])
        await model.load(location(), kind: .issues)
        XCTAssertEqual(model.items, [])
        let expandedRequests = await fixture.requests
        XCTAssertEqual(expandedRequests, ["/other|issues", "/repo|issues", "/repo|prs", "/repo|prs", "/repo|issues"])

        await model.load(location("/other"), kind: .issues)
        XCTAssertEqual(model.items?.count, 1)
        let finalRequests = await fixture.requests
        XCTAssertEqual(finalRequests, expandedRequests)
    }

    func testDisabledIssuesDoNotRequestIssueList() async {
        let fixture = GitHubReadFixture()
        let model = WorkspaceGitHubModel(loadRepository: { _ in
            WorkspaceGitHubRepository(nameWithOwner: "team/app", url: "https://github.com/team/app", hasIssuesEnabled: false)
        }, loadItems: { location, kind, _ in try await fixture.read(location, kind: kind) })
        await model.load(location(), kind: .issues)
        XCTAssertEqual(model.items, [])
        let requests = await fixture.requests
        XCTAssertTrue(requests.isEmpty)
    }

    /// A Space without a GitHub remote folds the section to its header; errors a retry can fix
    /// (sign-in, missing gh) keep the panel open with its message and Retry.
    func testOnlyConditionsRetryCannotFixMarkGitHubUnavailable() async {
        let failure = GitHubFailureBox("WOOL_GH_NO_REMOTE")
        let model = WorkspaceGitHubModel(loadRepository: { _ in throw WorkspaceFileError.message(await failure.text) },
                                         loadItems: { _, _, _ in [] })
        await model.load(location(), kind: .issues)
        XCTAssertEqual(model.unavailableReason, "No GitHub remote")

        await failure.set("gh auth login")
        await model.load(location(), kind: .issues, refresh: true)
        XCTAssertNil(model.unavailableReason)
        XCTAssertNotNil(model.error)

        XCTAssertEqual(WorkspaceGitHub.unavailableReason(for: WorkspaceFileError.message("WOOL_GH_NO_REPOSITORY")),
                       "Not a Git repository")
        XCTAssertEqual(WorkspaceGitHub.unavailableReason(for: WorkspaceFileError.message("none of the git remotes")),
                       "Not on GitHub")
        XCTAssertNil(WorkspaceGitHub.unavailableReason(for: WorkspaceFileError.message("WOOL_GH_MISSING")))
    }

    func testUnavailableReasonClearsForAnotherSpace() async {
        let model = WorkspaceGitHubModel(loadRepository: { location in
            if location.root == "/plain" { throw WorkspaceFileError.message("WOOL_GH_NO_REMOTE") }
            return WorkspaceGitHubRepository(nameWithOwner: "team/app", url: "https://github.com/team/app", hasIssuesEnabled: true)
        }, loadItems: { _, _, _ in [] })
        await model.load(location("/plain"), kind: .issues)
        XCTAssertNotNil(model.unavailableReason)
        await model.load(location("/hosted"), kind: .issues)
        XCTAssertNil(model.unavailableReason)
        XCTAssertNil(model.error)
    }

    func testHostIdentitySeparatesCredentials() {
        let a = HerdrMachineProfile(id: "server", label: "Server", target: "alice@server", session: "test", enabled: true)
        let b = HerdrMachineProfile(id: "server", label: "Server", target: "bob@server", session: "test", enabled: true)
        XCTAssertNotEqual(WorkspaceGitHubModel.contextKey(location(machine: a)),
                          WorkspaceGitHubModel.contextKey(location(machine: b)))
    }

    func testOverflowKeepsActiveTabAndWideStripShowsAllTabs() {
        let strip = PanelTabStrip(tabs: PanelTab.explorer, selection: .constant("branches"))
        // Too narrow for every title: the others shrink to icons before any leaves the strip.
        XCTAssertTrue(strip.isCompact(in: 200))
        XCTAssertEqual(strip.visibleTabs(in: 200), PanelTab.explorer)
        // Too narrow even for icons: the active tab stays, others move to the menu.
        let narrow = strip.visibleTabs(in: 120)
        XCTAssertFalse(strip.isCompact(in: 120))
        XCTAssertTrue(narrow.contains { $0.id == "branches" })
        XCTAssertLessThan(narrow.count, 4)
        XCTAssertFalse(strip.isCompact(in: 560))
        XCTAssertEqual(strip.visibleTabs(in: 560), PanelTab.explorer)
    }

    func testExplorerTabsKeepTheirTitlesAtTheDefaultWidthAndNeverFollowTheSelection() {
        var tabs = PanelTab.explorer
        tabs[1].count = 4
        XCTAssertEqual(tabs.map(\.shortTitle), ["Files", "Changes 4", "History", "Branches"])
        let strips = ["files", "branches"].map {
            PanelTabStrip(tabs: tabs, selection: .constant($0), keepsTitles: true)
        }
        // The sidebar's default width: every title, without icons.
        let room = strips[0].titlePadding(in: 244)
        XCTAssertNotNil(room)
        XCTAssertEqual(strips[1].titlePadding(in: 244), room)
        XCTAssertFalse(strips[0].showsOnlyIcons(in: 244))
        // Its narrowest: every tab is an icon, the selected one too.
        for strip in strips {
            XCTAssertNil(strip.titlePadding(in: 180))
            XCTAssertTrue(strip.showsOnlyIcons(in: 180))
            XCTAssertNil(strip.titlePadding(in: 560))
            XCTAssertFalse(strip.showsOnlyIcons(in: 560))
        }
    }

    func testCommandPassesArgumentsLiterallyWithoutExecutingShellSyntax() throws {
        let directory = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("wooloo-gh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stub = directory.appendingPathComponent("gh")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\"\n".write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let dangerous = "https://github.com/team/$(touch SHOULD_NOT_EXIST)'repo"
        let script = "PATH=\(WorkspaceFiles.quote(directory.path)):$PATH\n" + WorkspaceGitHub.command(["pr", "list", "--repo", dangerous])
        let data = try WorkspaceFiles.shell(script, at: location(directory.path), limit: 10_000)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "pr\nlist\n--repo\n\(dangerous)\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("SHOULD_NOT_EXIST").path))
    }

    func testGitHubURLsAndErrorStates() throws {
        let issue = try JSONDecoder().decode(WorkspaceGitHubItem.self, from: Data("""
            {"number":12,"title":"Issue","url":"https://github.com/team/app/issues/12","author":null}
            """.utf8))
        XCTAssertNotNil(issue.browserURL)
        XCTAssertNil(WorkspaceGitHubItem(number: 1, title: "Unsafe", url: "file:///etc/passwd", author: nil).browserURL)
        XCTAssertTrue(WorkspaceGitHub.message(for: WorkspaceFileError.message("WOOL_GH_MISSING"), machine: "Server").contains("Server"))
        XCTAssertTrue(WorkspaceGitHub.message(for: WorkspaceFileError.message("gh auth login"), machine: "Server").contains("gh auth login"))
    }

    // MARK: Checks and merge state

    private func reading(_ name: String, _ conclusion: String, status: String = "COMPLETED", at start: String? = nil) -> WorkspaceGitHubCheck.Reading {
        .init(name: name, workflowName: "CI", status: status, conclusion: conclusion, startedAt: start)
    }

    func testChecksPutWhatNeedsSomeoneFirstAndCountOnlyTheLastRun() {
        let checks = WorkspaceGitHubCheck.checks(in: [
            reading("Lint", "SUCCESS"), reading("Docs", "SKIPPED"), reading("Build", "", status: "IN_PROGRESS"),
            reading("Tests", "FAILURE", at: "2026-12-29T10:00:00Z"), reading("Tests", "SUCCESS", at: "2026-12-29T11:00:00Z"),
            reading("Release", "SUCCESS", at: "2026-12-29T10:00:00Z"), reading("Release", "", status: "QUEUED", at: "0001-01-01T00:00:00Z"),
            reading("Links", "TIMED_OUT"),
            .init(context: "deploy", state: "PENDING", targetUrl: "https://example.org/1"), .init(context: "cla", state: "ERROR", targetUrl: "file:///etc/passwd")
        ])
        XCTAssertEqual(checks.map(\.name), ["Links", "cla", "Build", "Release", "deploy", "Lint", "Docs", "Tests"])
        XCTAssertEqual(checks.map(\.result), [.failed, .failed, .running, .running, .running, .passed, .passed, .passed])
        XCTAssertEqual(checks.first { $0.name == "deploy" }?.url?.host, "example.org")
        XCTAssertNil(checks.first { $0.name == "cla" }?.url, "only https is opened")
    }

    func testAPullRequestSaysWhatKeepsItFromBeingMerged() {
        func text(_ mergeState: String?, _ results: [WorkspaceGitHubCheck.Result] = [.passed], review: String? = nil, isDraft: Bool = false) -> String {
            WorkspacePullRequestStatus(checks: results.enumerated().map { .init(id: "\($0)", name: "", result: $1) },
                                       mergeState: mergeState, review: review, isDraft: isDraft).text
        }
        XCTAssertEqual(text("CLEAN"), "Ready to merge")
        XCTAssertEqual(text("CLEAN", []), "Ready to merge")
        XCTAssertEqual(text("BLOCKED", [.running, .passed]), "Checks running")
        XCTAssertEqual(text("BLOCKED", [.running, .failed]), "1 check failed", "a failure is said before the rest ends")
        XCTAssertEqual(text("UNSTABLE", [.failed, .failed]), "2 checks failed")
        XCTAssertEqual(text("DIRTY", [.failed]), "Has conflicts")
        XCTAssertEqual(text("BLOCKED", review: "REVIEW_REQUIRED"), "Needs review")
        XCTAssertEqual(text("BLOCKED", review: "CHANGES_REQUESTED"), "Changes requested")
        XCTAssertEqual(text("BLOCKED"), "Merge blocked")
        XCTAssertEqual(text("BEHIND"), "Behind its base branch")
        XCTAssertEqual(text("DRAFT", isDraft: true), "Draft")
        XCTAssertEqual(text("DRAFT", [.failed], isDraft: true), "Draft · 1 check failed")
        // GitHub has not worked it out yet: never "Ready to merge".
        XCTAssertEqual(text("UNKNOWN"), "Checks passed")
        XCTAssertEqual(text(nil, []), "Open")
    }

    func testReadsWhatGhAnswersForAList() throws {
        let issue = try JSONDecoder().decode(WorkspaceGitHubItem.self, from: Data("""
            {"number":602,"title":"Graph","url":"https://github.com/team/app/issues/602","author":{"login":"ana"},
             "labels":[{"id":"L1","name":"bug","description":"","color":"d73a4a"},{"name":"odd","color":"red"}],
             "closedByPullRequestsReferences":[{"id":"P1","number":598,"url":"u"},{"id":"P2","number":604,"url":"u"}]}
            """.utf8))
        XCTAssertEqual(issue.linkedPullRequest, 604)
        XCTAssertEqual(issue.labels?.map(\.colorValue), [0xD73A4A, nil])
        let pulls = try JSONDecoder().decode([WorkspacePullRequestReading].self, from: Data("""
            [{"number":1,"isDraft":false,"mergeStateStatus":"BLOCKED","reviewDecision":"","statusCheckRollup":[
               {"__typename":"CheckRun","name":"Build","workflowName":"CI","status":"IN_PROGRESS","conclusion":"","startedAt":"2026-12-29T15:08:03Z"}]},
             {"number":2,"mergeStateStatus":"CLEAN","reviewDecision":"APPROVED","statusCheckRollup":[]}]
            """.utf8))
        XCTAssertEqual(pulls.map(\.status.state), [.running, .ready])
    }

    func testThePullRequestOfThisBranchIsNotAForksWithTheSameName() {
        func item(_ branch: String?, fork: Bool? = nil) -> WorkspaceGitHubItem {
            WorkspaceGitHubItem(number: 1, title: "", url: "", author: nil, headRefName: branch, isCrossRepository: fork)
        }
        XCTAssertTrue(item("topic").isFrom(branch: "topic"))
        XCTAssertFalse(item("topic", fork: true).isFrom(branch: "topic"))
        XCTAssertFalse(item("topic").isFrom(branch: "main"))
        XCTAssertFalse(item(nil).isFrom(branch: nil), "a detached HEAD has no pull request")
    }

    func testDetailOfAPullRequestHasItsSizeAndChecksAndAnIssueDoesNot() throws {
        let pull = try JSONDecoder().decode(WorkspaceGitHubDetail.self, from: Data("""
            {"number":8,"title":"T","url":"u","author":null,"isDraft":true,"state":"OPEN","body":"","headRefName":"topic","baseRefName":"main",
             "additions":5145,"deletions":67,"changedFiles":54,"statusCheckRollup":[{"name":"Build","status":"COMPLETED","conclusion":"SUCCESS"}]}
            """.utf8))
        XCTAssertEqual(pull.change, .init(headRefName: "topic", baseRefName: "main", additions: 5145, deletions: 67, changedFiles: 54))
        XCTAssertEqual(pull.checks.map(\.result), [.passed])
        XCTAssertEqual(pull.stateName, "Draft")
        let issue = try JSONDecoder().decode(WorkspaceGitHubDetail.self, from: Data("""
            {"number":7,"title":"T","url":"u","author":null,"state":"CLOSED","body":""}
            """.utf8))
        XCTAssertNil(issue.change)
        XCTAssertEqual(issue.checks, [])
        XCTAssertEqual(issue.stateName, "Closed")
    }

    /// An older gh refuses the whole list for one field it does not know, and a token may not read checks.
    func testFieldsThatGhRefusesAreLeftOut() throws {
        for refusal in ["Unknown JSON field: \"closedByPullRequestsReferences\"", "GraphQL: Resource not accessible by personal access token"] {
            var asked: [Bool] = []
            let answer = try WorkspaceGitHub.withoutExtraFieldsIfRefused { extra in
                asked.append(extra)
                if extra { throw WorkspaceFileError.message(refusal) }
                return "list"
            }
            XCTAssertEqual(answer, "list")
            XCTAssertEqual(asked, [true, false])
        }
        var reads = 0
        XCTAssertThrowsError(try WorkspaceGitHub.withoutExtraFieldsIfRefused { _ in
            reads += 1
            throw WorkspaceFileError.message("HTTP 502")
        })
        XCTAssertEqual(reads, 1)
        XCTAssertTrue(WorkspaceGitHubKind.issues.arguments().last?.contains("closedBy") == true)
        XCTAssertFalse(WorkspaceGitHubKind.issues.arguments(extra: false).last?.contains("closedBy") == true)
        XCTAssertFalse(WorkspaceGitHubKind.prs.arguments().last?.contains("statusCheckRollup") == true, "the list does not wait for the checks")
    }

    private actor StatusFixture {
        private(set) var reads: [String] = []
        private var failure = false
        private var status = WorkspacePullRequestStatus(checks: [.init(id: "1", name: "Build", result: .failed)], mergeState: "BLOCKED", review: nil, isDraft: false)
        func fail() { failure = true }
        func pass() { status = WorkspacePullRequestStatus(checks: [], mergeState: "CLEAN", review: nil, isDraft: false) }
        func read(_ location: WorkspaceFileLocation) throws -> [Int: WorkspacePullRequestStatus] {
            reads.append(location.root)
            if failure { throw WorkspaceFileError.message("HTTP 502") }
            return [7: status]
        }
    }

    private func model(_ fixture: GitHubReadFixture, _ statuses: StatusFixture) -> WorkspaceGitHubModel {
        WorkspaceGitHubModel(loadRepository: { _ in await fixture.repository },
                             loadItems: { location, kind, _ in try await fixture.read(location, kind: kind) },
                             loadStatuses: { location, _ in try await statuses.read(location) })
    }

    func testStatusesAreReadOnceKeptWhenARefreshFailsAndNeverShownForAnotherSpace() async throws {
        let fixture = GitHubReadFixture(), statuses = StatusFixture()
        let model = model(fixture, statuses)
        await model.load(location(), kind: .prs)
        let item = try XCTUnwrap(model.items?.first)
        XCTAssertNil(model.status(of: item), "the list does not wait for them")
        await model.loadStatuses(location())
        XCTAssertEqual(model.status(of: item)?.state, .failed(1))
        XCTAssertEqual(model.failedPullRequests, 1)
        await model.loadStatuses(location())
        var reads = await statuses.reads
        XCTAssertEqual(reads, ["/repo"])

        // Another Space with the same numbers.
        await model.load(location("/other"), kind: .prs)
        XCTAssertNil(model.status(of: item))
        XCTAssertEqual(model.failedPullRequests, 0)
        await model.load(location(), kind: .prs)

        await statuses.fail()
        await model.loadStatuses(location(), refresh: true)
        XCTAssertEqual(model.status(of: item)?.state, .failed(1))
        XCTAssertTrue(model.statusesFailed)
        XCTAssertNil(model.error, "the list is still good")
        XCTAssertNotNil(model.items)
        reads = await statuses.reads
        XCTAssertEqual(reads, ["/repo", "/repo"])
    }

    func testRefreshingTheListReadsTheStatusesAgain() async throws {
        let fixture = GitHubReadFixture(), statuses = StatusFixture()
        let model = model(fixture, statuses)
        await model.load(location(), kind: .prs)
        await model.loadStatuses(location())
        await statuses.pass()
        // Refreshed on Issues, so nothing asked for the statuses then.
        await model.load(location(), kind: .issues, refresh: true)
        await model.load(location(), kind: .prs)
        await model.loadStatuses(location())
        XCTAssertEqual(model.status(of: try XCTUnwrap(model.items?.first))?.state, .ready)
    }

    func testNoOpenPullRequestsAskForNoStatusesAndLeaveNoneBehind() async {
        let fixture = GitHubReadFixture(), statuses = StatusFixture()
        let model = model(fixture, statuses)
        await model.load(location(), kind: .prs, includeItems: false)
        await model.loadStatuses(location())
        XCTAssertEqual(model.failedPullRequests, 1, "the folded header knows it without the list")
        await fixture.closeAll()
        await model.load(location(), kind: .prs, refresh: true, includeItems: false)
        await model.loadStatuses(location(), refresh: true)
        XCTAssertEqual(model.failedPullRequests, 0)
        let reads = await statuses.reads
        XCTAssertEqual(reads, ["/repo"])
    }

    func testOnlyAMissingAccountOffersToSignIn() async {
        let failure = GitHubFailureBox("To get started with GitHub CLI, please run:  gh auth login")
        let model = WorkspaceGitHubModel(loadRepository: { _ in throw WorkspaceFileError.message(await failure.text) }, loadItems: { _, _, _ in [] })
        await model.load(location(), kind: .issues)
        XCTAssertTrue(model.needsSignIn)
        XCTAssertEqual(model.error, "Sign in with gh auth login on this Mac, then retry.")
        for other in ["HTTP 403: API rate limit exceeded", "WOOL_GH_MISSING", "HTTP 502"] {
            await failure.set(other)
            await model.load(location(), kind: .issues, refresh: true)
            XCTAssertFalse(model.needsSignIn, other)
        }
    }
}
