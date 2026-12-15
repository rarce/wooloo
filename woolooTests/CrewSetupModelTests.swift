import XCTest
@testable import wooloo

/// The setup assistant's model, with the machine answered by the test: what it reads, when it asks Git
/// and `claude`, and that it creates what the form says.
@MainActor
final class CrewSetupModelTests: XCTestCase {
    /// What the fake services were asked.
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var _created: [CrewSetup] = [], _previewed: [CrewSetup] = [], _bases: [String] = [], _claude: [(Set<String>, Bool)] = []
        var created: [CrewSetup] { lock.withLock { _created } }
        var previewed: [CrewSetup] { lock.withLock { _previewed } }
        var bases: [String] { lock.withLock { _bases } }
        var claude: [(Set<String>, Bool)] { lock.withLock { _claude } }
        func created(_ setup: CrewSetup) { lock.withLock { _created.append(setup) } }
        func previewed(_ setup: CrewSetup) { lock.withLock { _previewed.append(setup) } }
        func base(_ base: String) { lock.withLock { _bases.append(base) } }
        func claude(_ flags: Set<String>, _ refresh: Bool) { lock.withLock { _claude.append((flags, refresh)) } }
    }

    private let log = Log()
    private let root = "/tmp/wooloo-tests/setup-model"
    private let context = CrewSetupContext(folder: "Fx Project", hasRemote: true, defaultBase: "origin/main")

    private func report(version: CrewClaudeAvailability.Version = .init(2, 1, 347), flags: Set<String>? = nil,
                        login: CrewClaudeAvailability.Login = .signedIn) -> CrewClaudeAvailability.Report {
        CrewClaudeAvailability.Report(path: "/bin/claude", version: version, login: login,
                                      helpFlags: flags ?? ["--session-id", "--resume", "--name", "--model", "--effort", "--fallback-model"],
                                      checkedAt: Date())
    }

    private func services(context read: Result<CrewSetupContext, Error>? = nil,
                          base: @escaping @Sendable (String) -> CrewSetupBaseStatus = { CrewSetupBaseStatus(base: $0, problem: nil, known: true) },
                          claude: CrewClaudeAvailability.Report? = nil,
                          create: Result<Void, Error> = .success(())) -> CrewSetupServices {
        let log = log
        let context = read ?? .success(self.context)
        let found = claude ?? report()
        return CrewSetupServices(
            context: { _ in try context.get() },
            checkBase: { _, value in log.base(value); return base(value) },
            preview: { setup, _ in
                log.previewed(setup)
                let rendering = try CrewInitManifest.render(setup, root: "/tmp/x")
                return CrewSetupWriter.Preview(rendering: rendering, gitignoreAddition: "\n# Generated crew files\n", warning: nil,
                                               gitignoreProblem: nil)
            },
            create: { setup, _ in
                log.created(setup)
                try create.get()
                let rendering = try CrewInitManifest.render(setup, root: "/tmp/x")
                return CrewSetupWriter.Created(
                    saved: CrewManifestStore.Saved(root: "/tmp/x", text: rendering.text, revision: "r", manifest: rendering.manifest),
                    ignore: .skipped, warning: nil)
            },
            claude: { flags, refresh in log.claude(flags, refresh); return found })
    }

    private func model(_ services: CrewSetupServices) -> CrewSetupModel {
        CrewSetupModel(root: root, services: services, debounce: .zero)
    }

    // MARK: Loading

    func testLoadingReadsTheProjectAndTheDefaultsFollow() async {
        let model = model(services())
        XCTAssertEqual(model.blocker, "Reading the project…")
        XCTAssertFalse(model.canCreate)
        await model.load()
        XCTAssertEqual(model.context, context)
        XCTAssertEqual(model.form.name, "fx-project")
        XCTAssertEqual(model.form.base, "origin/main")
        XCTAssertNil(model.blocker, "a solo crew needs nothing more")
        XCTAssertTrue(model.canCreate)
        // `claude` is asked about at the same time, with the flags of the balanced profile, without refreshing.
        XCTAssertEqual(log.claude.count, 1)
        XCTAssertEqual(log.claude.first?.0, CrewClaudeAvailability.baseFlags.union(["--model", "--effort", "--fallback-model"]))
        XCTAssertEqual(log.claude.first?.1, false)
        XCTAssertEqual(model.claudeRow?.title, "claude 2.1.347")
        XCTAssertEqual(model.claudeRow?.isReady, true)
    }

    func testAProjectThatCannotBeReadSaysWhy() async {
        let model = model(services(context: .failure(CrewSaveError.refused("Not a Git repository"))))
        await model.load()
        XCTAssertEqual(model.failure, "Not a Git repository")
        XCTAssertNil(model.context)
        XCTAssertFalse(model.canCreate)
        XCTAssertTrue(log.claude.isEmpty)
    }

    func testLoadingTwiceKeepsTheEdits() async {
        let model = model(services())
        await model.load()
        model.form.name = "mine"
        await model.load()
        XCTAssertEqual(model.form.name, "mine")
    }

    // MARK: Base

    func testTheBaseIsCheckedForWorktreesOnly() async {
        let model = model(services())
        await model.load()
        await model.refreshBase()
        XCTAssertTrue(log.bases.isEmpty, "a solo crew has no base")
        model.form.preset = .review
        XCTAssertEqual(model.blocker, "Checking the branch…")
        await model.refreshBase()
        XCTAssertEqual(log.bases, ["origin/main"])
        XCTAssertNil(model.blocker)
        await model.refreshBase()
        XCTAssertEqual(log.bases, ["origin/main"], "the same base is not asked again")
        model.form.base = " origin/dev "
        await model.refreshBase()
        XCTAssertEqual(log.bases, ["origin/main", "origin/dev"], "asked about the trimmed base")
    }

    func testConsentToAnUnfetchedBaseDoesNotCarryToAnother() async {
        let model = model(services(base: { CrewSetupBaseStatus(base: $0, problem: nil, known: false) }))
        await model.load()
        model.form.preset = .review
        await model.refreshBase()
        XCTAssertNotNil(model.blocker)
        model.form.useUnfetchedBase = true
        XCTAssertNil(model.blocker)
        model.form.base = "origin/other"
        await model.refreshBase()
        XCTAssertFalse(model.form.useUnfetchedBase)
        XCTAssertNotNil(model.blocker)
    }

    func testABaseGitRefusesBlocksCreating() async {
        let model = model(services(base: { CrewSetupBaseStatus(base: $0, problem: "\"x\" is not a valid Git branch name", known: false) }))
        await model.load()
        model.form.preset = .parallel
        await model.refreshBase()
        XCTAssertEqual(model.blocker, "\"x\" is not a valid Git branch name.")
        let created = await model.create()
        XCTAssertNil(created)
        XCTAssertTrue(log.created.isEmpty)
    }

    // MARK: Preview and creating

    func testThePreviewFollowsWhatCanBeWritten() async {
        let model = model(services())
        await model.load()
        await model.refreshPreview()
        guard case .ready(let preview) = model.preview else { return XCTFail("\(model.preview)") }
        XCTAssertTrue(preview.rendering.text.contains("fx-project-dev"))
        model.form.name = "Bad Name"
        await model.refreshPreview()
        XCTAssertEqual(model.preview, .none, "a form that cannot be written has no preview")
        XCTAssertEqual(log.previewed.count, 1)
    }

    func testCreatingSendsTheFormsSetup() async throws {
        let model = model(services())
        await model.load()
        model.form.preset = .review
        await model.refreshBase()
        model.form.models = .inherit
        let created = await model.create()
        XCTAssertNotNil(created)
        XCTAssertEqual(log.created, [CrewSetup(preset: .review, name: "fx-project", base: "origin/main", models: .inherit)])
        XCTAssertNil(model.failure)
        XCTAssertFalse(model.creating)
    }

    func testAFailureIsKeptAndTheFormCanBeSubmittedAgain() async {
        let model = model(services(create: .failure(CrewSaveError.busy)))
        await model.load()
        let created = await model.create()
        XCTAssertNil(created)
        XCTAssertEqual(model.failure, CrewSaveError.busy.localizedDescription)
        XCTAssertTrue(model.canCreate)
        XCTAssertEqual(log.created.count, 1)
    }

    // MARK: Claude

    func testCheckAgainAsksForARefresh() async {
        let model = model(services())
        await model.load()
        await model.checkClaude(refresh: true)
        XCTAssertEqual(log.claude.map(\.1), [false, true])
        XCTAssertFalse(model.checkingClaude)
    }

    func testTheClaudeRowFollowsTheModelsChosen() async {
        let model = model(services(claude: report(flags: ["--session-id", "--resume", "--name"])))
        await model.load()
        XCTAssertEqual(model.claudeRow?.problems.count, 1, "the profile uses --model, --effort and --fallback-model")
        XCTAssertTrue(model.claudeRow?.problems.first?.contains("--effort") == true)
        model.form.models = .inherit
        XCTAssertEqual(model.claudeRow?.isReady, true)
    }

    func testClaudeThatIsOldOrSignedOutIsSaidButDoesNotBlockCreating() async {
        let model = model(services(claude: report(version: .init(2, 0, 9), login: .signedOut)))
        await model.load()
        XCTAssertEqual(model.claudeRow?.problems.count, 2)
        XCTAssertTrue(model.canCreate, "the plan and the terminal say it again; the crew can still be made")
    }
}
