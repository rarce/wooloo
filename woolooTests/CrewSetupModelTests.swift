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
    /// What the fake preview says `claude` must list.
    private var previewFlags: Set<String> = CrewClaudeAvailability.baseFlags
    private let context = CrewSetupContext(folder: "Fx Project", hasRemote: true, defaultBase: "origin/main")

    private func report(version: CrewClaudeAvailability.Version = .init(2, 1, 347), flags: Set<String>? = nil,
                        login: CrewClaudeAvailability.Login = .signedIn) -> CrewClaudeAvailability.Report {
        CrewClaudeAvailability.Report(path: "/bin/claude", version: version, login: login,
                                      helpFlags: flags ?? ["--session-id", "--resume", "--name", "--permission-mode", "--model", "--effort", "--fallback-model"],
                                      checkedAt: Date())
    }

    private func services(context read: Result<CrewSetupContext, Error>? = nil,
                          base: @escaping @Sendable (String) -> CrewSetupBaseStatus = { CrewSetupBaseStatus(base: $0, problem: nil, known: true) },
                          claude: CrewClaudeAvailability.Report? = nil,
                          create: Result<Void, Error> = .success(()),
                          afterContext: (@Sendable () async -> Void)? = nil) -> CrewSetupServices {
        let log = log
        let previewFlags = previewFlags
        let context = read ?? .success(self.context)
        let found = claude ?? report()
        return CrewSetupServices(
            context: { _ in
                let read = try context.get()
                await afterContext?()
                return read
            },
            checkBase: { _, value in log.base(value); return base(value) },
            preview: { setup, _ in
                log.previewed(setup)
                let rendering = try CrewInitManifest.render(setup, root: "/tmp/x")
                return CrewSetupWriter.Preview(rendering: rendering, gitignoreAddition: "\n# Generated crew files\n", warning: nil,
                                               gitignoreProblem: nil, requiredFlags: previewFlags)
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
        XCTAssertEqual(log.claude.first?.0, CrewClaudeAvailability.baseFlags.union(["--permission-mode", "--model", "--effort", "--fallback-model"]))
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
        XCTAssertNil(model.createFailure)
        XCTAssertFalse(model.creating)
    }

    func testAFailureIsKeptAndTheFormCanBeSubmittedAgain() async {
        let model = model(services(create: .failure(CrewSaveError.busy)))
        await model.load()
        let created = await model.create()
        XCTAssertNil(created)
        XCTAssertEqual(model.createFailure, CrewSaveError.busy.localizedDescription)
        XCTAssertFalse(model.crewAppeared)
        XCTAssertTrue(model.canCreate)
        XCTAssertEqual(log.created.count, 1)
    }

    func testAFailureIsDroppedWhenTheFormChanges() async {
        let model = model(services(create: .failure(CrewSaveError.busy)))
        await model.load()
        _ = await model.create()
        XCTAssertNotNil(model.createFailure)
        model.form.ignore = false
        XCTAssertNil(model.createFailure, "it was about the form as it was")
        XCTAssertNil(model.failure)
        // Setting a field to what it already is changes nothing.
        _ = await model.create()
        model.form.ignore = false
        XCTAssertNotNil(model.createFailure)
    }

    func testACrewThatAppearedMeanwhileMovesTheSheetOn() async {
        let exists = CrewSetupWriter.AlreadyExists(path: "/tmp/x/.herdr/crew.toml")
        let model = model(services(create: .failure(exists)))
        await model.load()
        let created = await model.create()
        XCTAssertNil(created)
        XCTAssertTrue(model.crewAppeared)
        XCTAssertEqual(model.createFailure, exists.localizedDescription)
        XCTAssertTrue(exists.localizedDescription.contains("already exists"))
        model.form.name = "other"
        XCTAssertFalse(model.crewAppeared)
    }

    // MARK: Load

    func testWhatWasTypedBeforeTheProjectArrivedStays() async {
        let gate = AsyncGate()
        let model = model(services(afterContext: { await gate.wait() }))
        let loading = Task { await model.load() }
        await Task.yield()
        model.form.name = "mine"
        model.form.preset = .research
        model.form.ignore = false
        await gate.open()
        await loading.value
        XCTAssertEqual(model.form.name, "mine")
        XCTAssertEqual(model.form.preset, .research)
        XCTAssertFalse(model.form.ignore)
        XCTAssertEqual(model.form.base, "origin/main", "what was not touched comes from the project")
        XCTAssertEqual(model.form.models, .profile("balanced"))
    }

    func testTheFormTakesTheProjectsAnswersWhereItIsUntouched() {
        var form = CrewSetupForm()
        form.models = .inherit
        let filled = form.filled(from: context)
        XCTAssertEqual(filled.name, "fx-project")
        XCTAssertEqual(filled.models, .inherit)
        XCTAssertEqual(CrewSetupForm().filled(from: context), CrewSetupForm(context: context))
    }

    /// Lets a test hold the project's answer back.
    private actor AsyncGate {
        private var opened = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if opened { return }
            await withCheckedContinuation { waiting.append($0) }
        }
        func open() {
            opened = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    // MARK: Flags

    func testTheRowCountsTheFlagsOfTheFilesTheCrewWouldHave() async {
        previewFlags = CrewClaudeAvailability.baseFlags.union(["--add-dir"])
        let model = model(services(claude: report(flags: ["--session-id", "--resume", "--name", "--permission-mode", "--model", "--effort", "--fallback-model"])))
        await model.load()
        XCTAssertEqual(model.claudeRow?.isReady, true, "before there is a preview, the form's own flags")
        await model.refreshPreview()
        XCTAssertEqual(model.requiredFlags, previewFlags)
        XCTAssertEqual(model.claudeRow?.problems.count, 1, "the plan would warn about --add-dir too")
        XCTAssertTrue(model.claudeRow?.problems.first?.contains("--add-dir") == true)
    }

    func testTheWriterCountsWhatThePlanCounts() throws {
        for (preset, base, flag) in [(CrewPreset.solo, String?.none, false), (.parallel, "origin/main", true)] {
            let setup = CrewSetup(preset: preset, name: "fx", base: base, models: .profile("balanced"))
            let rendering = try CrewInitManifest.render(setup, root: "/tmp/wooloo-tests/flags")
            let flags = CrewSetupWriter.requiredFlags(of: rendering)
            XCTAssertEqual(flags.contains("--add-dir"), flag, "\(preset)")
            XCTAssertTrue(flags.isSuperset(of: CrewClaudeAvailability.baseFlags.union(["--permission-mode", "--model", "--effort", "--fallback-model"])), "\(preset)")
            XCTAssertEqual(flags, CrewClaudeAvailability.requiredFlags(
                manifest: rendering.manifest, options: CrewClaudeOptions.make(CrewClaudeOptions.Source(), manifest: rendering.manifest)))
        }
    }

    // MARK: What is said after creating

    private func created(_ ignore: CrewSetupWriter.Created.Ignore, warning: String? = nil) throws -> CrewSetupWriter.Created {
        let rendering = try CrewInitManifest.render(CrewSetup(preset: .solo, name: "fx"), root: "/tmp/x")
        return CrewSetupWriter.Created(saved: CrewManifestStore.Saved(root: "/tmp/x", text: rendering.text, revision: "r", manifest: rendering.manifest),
                                       ignore: ignore, warning: warning)
    }

    func testWhatCreatingSaysIsAddedToWhatReadingSaid() throws {
        let plain = CrewSetupWords.outcome(of: try created(.updated("x")), after: nil)
        XCTAssertEqual(plain.text, "Created .herdr/crew.toml and added its rules to .gitignore.")
        XCTAssertFalse(plain.isError)
        let skipped = CrewSetupWords.outcome(of: try created(.skipped, warning: "Warning: x."), after: nil)
        XCTAssertEqual(skipped.text, "Created .herdr/crew.toml. Warning: x.")
        // The plan could not be made: the error stays, and the .gitignore failure is not lost.
        let both = CrewSetupWords.outcome(of: try created(.failed("Could not update .gitignore: nope"), warning: "Heads up."),
                                          after: ("The plan failed.", true))
        XCTAssertEqual(both.text, "The plan failed.\nCould not update .gitignore: nope Heads up.")
        XCTAssertTrue(both.isError)
        let failedOnly = CrewSetupWords.outcome(of: try created(.failed("nope")), after: nil)
        XCTAssertTrue(failedOnly.isError)
        XCTAssertFalse(CrewSetupWords.outcome(of: try created(.current), after: ("Fine.", false)).isError)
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
        let model = model(services(claude: report(flags: ["--session-id", "--resume", "--name", "--permission-mode"])))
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
