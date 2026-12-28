import XCTest
@testable import wooloo

/// The rules of restarting a crew role's Claude to apply an update (#504). Most screens are written by hand to the shape of
/// Claude Code's prompt (a rule, the prompt line, a rule, a footer), to cover the edge cases; `testPromptDraftReadsRealScreens`
/// reads the ones captured on a Mac, which are the reference for that shape.
final class CrewRestartTests: XCTestCase {
    private typealias Version = CrewClaudeAvailability.Version
    private let session = "0b1c2d3e-aaaa-bbbb-cccc-0123456789ab"

    private func facts(state: String? = "idle", asking: Bool = false, front: Int64? = 200, shell: Int64? = 100,
                       app: String? = "claude-code", started: String? = "2.1.69", pid: Int64? = 200,
                       argv: [String]? = nil, labels: [String: String] = [:]) -> CrewRestart.Facts {
        var all = ["crew.kind": "claude", "crew.session": session]
        if let started { all[CrewRestart.versionLabel] = started }
        if let pid { all[CrewRestart.pidLabel] = String(pid) }
        for (key, value) in labels { all[key] = value }
        return CrewRestart.Facts(live: true, shellPid: shell, foregroundPid: front,
                                 foregroundArgv: argv ?? ["claude", "--resume", session, "-n", "dev"], app: app, state: state,
                                 asking: asking, labels: all)
    }

    // MARK: The version

    func testTheNoticeNamesTheInstalledVersionOnlyForAnOlderStart() {
        XCTAssertEqual(CrewRestart.updateAvailable(facts(), installed: Version(2, 1, 70)), Version(2, 1, 70))
        XCTAssertNil(CrewRestart.updateAvailable(facts(started: "2.1.70"), installed: Version(2, 1, 70)))
        XCTAssertNil(CrewRestart.updateAvailable(facts(started: "2.1.71"), installed: Version(2, 1, 70)), "a newer start is not behind")
        XCTAssertNil(CrewRestart.updateAvailable(facts(), installed: nil), "no installed version, no notice")
        XCTAssertNil(CrewRestart.updateAvailable(facts(started: nil), installed: Version(2, 1, 70)), "a role from before the labels")
        XCTAssertNil(CrewRestart.updateAvailable(facts(started: "next"), installed: Version(2, 1, 70)), "an unreadable label")
    }

    func testTheRecordedVersionCountsOnlyWhileTheProcessIsTheOneLaunched() {
        let installed = Version(2, 1, 70)
        XCTAssertNotNil(CrewRestart.startedVersion(facts()))
        // Claude started by hand: another pid.
        XCTAssertNil(CrewRestart.updateAvailable(facts(front: 300), installed: installed))
        // A pid reused after a core stop and start, by a program of another conversation.
        XCTAssertNil(CrewRestart.updateAvailable(facts(argv: ["claude", "--resume", "other", "-n", "dev"]), installed: installed))
        XCTAssertNil(CrewRestart.updateAvailable(facts(argv: ["bash"]), installed: installed))
        // A stop and start brings the terminal back as a shell: no Claude in front, no version.
        XCTAssertNil(CrewRestart.updateAvailable(facts(front: 100), installed: installed))
        XCTAssertNil(CrewRestart.updateAvailable(facts(pid: nil), installed: installed), "no pid label")
        // `--session-id` is a launch's argument as `--resume` is.
        XCTAssertNotNil(CrewRestart.startedVersion(facts(argv: ["claude", "--session-id", session, "-n", "dev"])))
    }

    func testTheConversationOfAnArgumentList() {
        XCTAssertEqual(CrewRestart.conversation(inArguments: ["claude", "--resume", "a", "-n", "x"]), "a")
        XCTAssertEqual(CrewRestart.conversation(inArguments: ["claude", "--session-id", "b"]), "b")
        XCTAssertNil(CrewRestart.conversation(inArguments: ["claude", "--", "--resume", "c"]), "after -- is the first message")
        XCTAssertNil(CrewRestart.conversation(inArguments: ["claude", "--resume", "d", "--fork-session"]), "a fork is another conversation")
        XCTAssertNil(CrewRestart.conversation(inArguments: []))
    }

    // MARK: Who may restart

    func testAnIdleOrDoneRoleWithClaudeInFrontMayRestart() {
        XCTAssertEqual(CrewRestart.verdict(facts(state: "idle")), .ready(sendIf: "idle"))
        XCTAssertEqual(CrewRestart.verdict(facts(state: "done")), .ready(sendIf: nil), "core's `if` takes no done")
    }

    func testTheStateAndTheFrontDecide() {
        XCTAssertEqual(CrewRestart.verdict(facts(state: "working")), .busy("working"))
        XCTAssertEqual(CrewRestart.verdict(facts(state: "blocked")), .refused("asks a question"))
        XCTAssertEqual(CrewRestart.verdict(facts(state: "idle", asking: true)), .refused("asks a question"), "a child record's question")
        XCTAssertEqual(CrewRestart.verdict(facts(state: "error")), .refused("its state is unknown"))
        XCTAssertEqual(CrewRestart.verdict(facts(state: nil)), .refused("its state is unknown"))
        XCTAssertEqual(CrewRestart.verdict(facts(front: 100)), .refused("Claude is not in front"), "the shell is in front")
        XCTAssertEqual(CrewRestart.verdict(facts(front: nil)), .refused("Claude is not in front"))
        XCTAssertEqual(CrewRestart.verdict(facts(app: "codex")), .refused("Claude is not in front"))
        XCTAssertEqual(CrewRestart.verdict(facts(labels: ["crew.kind": "codex"])), .refused("Claude is not in front"))
        var dead = facts()
        dead.live = false
        XCTAssertEqual(CrewRestart.verdict(dead), .notRunning)
        XCTAssertNil(CrewRestart.verdict(dead).reason)
        XCTAssertEqual(CrewRestart.verdict(facts(state: "working")).reason, "working")
    }

    func testAnUnusableConversationRefusesBeforeAnythingIsSent() {
        for id in ["", "-x", "a b", "a;b", String(repeating: "a", count: 129)] {
            let verdict = CrewRestart.verdict(facts(labels: ["crew.session": id]))
            XCTAssertEqual(verdict, .refused("its conversation id is not usable; exit it by hand and press Bring Up"), "\(id.prefix(8))")
        }
        var none = facts()
        none.labels["crew.session"] = nil
        XCTAssertFalse(CrewRestart.verdict(none).isReady)
    }

    func testTheDraftReadingDecides() {
        XCTAssertEqual(CrewRestart.verdict(facts(), draft: .empty), .ready(sendIf: "idle"))
        XCTAssertEqual(CrewRestart.verdict(facts(), draft: .text), .refused("has a draft"))
        XCTAssertEqual(CrewRestart.verdict(facts(), draft: .unknown),
                       .refused("can't tell whether something is typed in its prompt; exit it by hand and press Bring Up"))
        XCTAssertEqual(CrewRestart.verdict(facts(state: "working"), draft: .empty), .busy("working"), "the state comes first")
    }

    // MARK: What the roster offers

    func testTheOfferSaysWhatToDoOrWhyNot() {
        let installed = Version(2, 1, 70)
        let ready = CrewRestart.offer(facts(), installed: installed)
        XCTAssertEqual(ready?.caption, "Claude 2.1.70 installed · restart to apply")
        XCTAssertEqual(ready?.title, "Restart to Apply Update")
        XCTAssertEqual(ready?.isReady, true)
        XCTAssertNil(ready?.unavailable)
        let busy = CrewRestart.offer(facts(state: "working"), installed: installed)
        XCTAssertEqual(busy?.caption, "Claude 2.1.70 installed · can't restart: working")
        XCTAssertEqual(busy?.unavailable, "Can't restart now: working")
        XCTAssertEqual(busy?.isReady, false)
        // Up to date, or of an unknown version: no caption; the menu still offers the plain restart.
        let current = CrewRestart.offer(facts(started: "2.1.70"), installed: installed)
        XCTAssertNil(current?.caption)
        XCTAssertEqual(current?.title, "Restart Claude")
        XCTAssertNil(CrewRestart.offer(facts(started: nil), installed: installed)?.caption)
        var dead = facts()
        dead.live = false
        XCTAssertNil(CrewRestart.offer(dead, installed: installed), "a role with no terminal offers nothing")
    }

    func testRestartIdleRolesTakesTheOnesThatAreOlderAndReady() {
        let installed = Version(2, 1, 70)
        let rows: [(String, CrewRestart.Facts)] = [
            ("lead", facts()), ("dev", facts(state: "working")), ("reviewer", facts(started: "2.1.70")),
            ("designer", facts(state: "done")), ("tester", facts(started: nil)),
        ]
        XCTAssertEqual(CrewRestart.idleRoles(rows, role: \.0, offer: { CrewRestart.offer($0.1, installed: installed) }), ["lead", "designer"])
        XCTAssertEqual(CrewRestart.idleRoles(rows, role: \.0, offer: { CrewRestart.offer($0.1, installed: nil) }), [])
    }

    // MARK: The exit

    func testTheExitWaitsAndTimesOut() {
        XCTAssertEqual(CrewRestart.exitText, "/exit")
        XCTAssertEqual(CrewRestart.exitStep(shellInFront: false, waited: 0), .waiting)
        XCTAssertEqual(CrewRestart.exitStep(shellInFront: false, waited: 19.9), .waiting)
        XCTAssertEqual(CrewRestart.exitStep(shellInFront: false, waited: 20), .timedOut)
        XCTAssertEqual(CrewRestart.exitStep(shellInFront: true, waited: 25), .exited, "the shell back wins over the clock")
    }

    func testWhatARestartSaysOfEachRole() {
        XCTAssertEqual(CrewRestart.Outcome.restarted(Version(2, 1, 70)).line(role: "dev"), "dev restarted on Claude 2.1.70")
        XCTAssertEqual(CrewRestart.Outcome.restarted(nil).line(role: "dev"), "dev restarted")
        XCTAssertEqual(CrewRestart.Outcome.leftAlone("has a draft").line(role: "dev"), "dev left alone: has a draft")
        XCTAssertEqual(CrewRestart.Outcome.couldNotResume("abc").line(role: "dev"), "claude could not resume abc; see its tab")
        XCTAssertTrue(CrewRestart.Outcome.didNotExit.line(role: "dev").contains("did not exit within 20 s"))
        XCTAssertTrue(CrewRestart.Outcome.didNotExit.isFailure)
        XCTAssertEqual(CrewRestart.Outcome.stopped("cancelled").line(role: "dev"),
                       "dev exited but was not resumed (cancelled); press Bring Up to resume it")
        XCTAssertTrue(CrewRestart.Outcome.stopped("x").isFailure)
        XCTAssertFalse(CrewRestart.Outcome.leftAlone("working").isFailure)
    }

    // MARK: The plan

    private func plan() -> CrewPlan {
        var plan = CrewPlan()
        plan.verdicts = [("lead", .resume("s-lead")), ("dev", .resume("s-dev")), ("reviewer", .noAgent), ("designer", .create)]
        plan.readableNames = ["lead", "dev", "designer"]
        plan.steps = [
            .createTab(workspace: "w1", label: "designer", cwd: "/p"),
            .writePrompt(name: "lead", path: "/p/lead.txt"),
            .resumeAgent(args: ["--model", "x"], name: "lead", pane: .existing("t1"), prompt: "/p/lead.txt", session: "s-lead"),
            .writePrompt(name: "dev", path: "/p/dev.txt"),
            .resumeAgent(args: [], name: "dev", pane: .existing("t2"), prompt: "/p/dev.txt", session: "s-dev"),
            .startAgent(args: [], name: "designer", pane: .ofTab("designer"), prompt: "/p/d.txt", message: nil),
            .warn("tab dev is not bound to this core (it has no crew.core label)"),
            .warn("role lead is still running codex"),
            .warn("the developer prompt moved on"),
            .writeSchema(path: "/p/schema"),
        ]
        return plan
    }

    func testRestrictedKeepsOnlyTheChosenRolesStepsAndWarnings() {
        let restricted = plan().restricted(to: ["dev"])
        XCTAssertEqual(restricted.verdicts.map(\.role), ["dev"])
        XCTAssertEqual(restricted.readableNames, ["dev"])
        XCTAssertEqual(restricted.steps, [
            .writePrompt(name: "dev", path: "/p/dev.txt"),
            .resumeAgent(args: [], name: "dev", pane: .existing("t2"), prompt: "/p/dev.txt", session: "s-dev"),
            .warn("tab dev is not bound to this core (it has no crew.core label)"),
        ], "no tab, schema or start of another role, and a warning about \"developer\" is not about dev")
        let both = plan().restricted(to: ["dev", "lead"])
        XCTAssertEqual(both.actions.count, 4)
        XCTAssertEqual(both.verdicts.map(\.role), ["lead", "dev"], "the plan's order stays")
        XCTAssertTrue(plan().restricted(to: []).steps.isEmpty)
    }

    func testRestrictedDropsATabCreatedOnAMachineWhoseRoleIsChosen() {
        var remote = plan()
        remote.steps.insert(.createRemoteTab(machine: "build-box", workspace: "w1", label: "dev", cwd: "/home/ci/wooloo"), at: 0)
        let restricted = remote.restricted(to: ["dev"])
        XCTAssertFalse(restricted.steps.contains { if case .createRemoteTab = $0 { true } else { false } })
        XCTAssertEqual(restricted.steps, plan().restricted(to: ["dev"]).steps)
    }

    func testARestartResumesOnlyTheConversationThatWasRunning() {
        XCTAssertNil(CrewRestart.firstNotResumed(plan(), roles: ["dev": "s-dev", "lead": "s-lead"]))
        XCTAssertEqual(CrewRestart.firstNotResumed(plan(), roles: ["dev": "other"]), "dev", "another conversation")
        XCTAssertEqual(CrewRestart.firstNotResumed(plan(), roles: ["reviewer": "s"]), "reviewer", "no agent, no resume")
        XCTAssertEqual(CrewRestart.firstNotResumed(plan(), roles: ["designer": "s"]), "designer", "a new tab")
        XCTAssertEqual(CrewRestart.firstNotResumed(plan(), roles: ["ghost": "s"]), "ghost")
        var fresh = plan()
        fresh.verdicts = [("dev", .new)]
        XCTAssertEqual(CrewRestart.firstNotResumed(fresh, roles: ["dev": "s-dev"]), "dev", "a new conversation is never a restart")
    }

    // MARK: The prompt

    private func screen(_ box: [String], footer: [String] = ["  ? for shortcuts"], above: [String] = ["● Done. The tests pass."]) -> String {
        let rule = String(repeating: "─", count: 60)
        return (above + [rule] + box + [rule] + footer).joined(separator: "\n")
    }

    /// Real screens of Claude Code 2.1.353 read with `terminal.read {lines: 0}` (Fixtures/PromptDraft/README.md): what the
    /// parser meets. The `role` ones come from a role wooloo started, whose name is in the box's top rule (#512).
    func testPromptDraftReadsRealScreens() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/PromptDraft")
        func read(_ name: String) throws -> PromptDraft.Reading {
            PromptDraft.read(try String(contentsOf: dir.appendingPathComponent("\(name).txt"), encoding: .utf8))
        }
        XCTAssertEqual(try read("prompt-empty-fresh"), .empty)
        XCTAssertEqual(try read("prompt-empty-after-turn"), .empty)
        XCTAssertEqual(try read("prompt-draft"), .text)
        XCTAssertEqual(try read("prompt-slash-menu"), .text)
        XCTAssertEqual(try read("prompt-role-empty"), .empty)
        XCTAssertEqual(try read("prompt-role-draft"), .text)
    }

    /// Faint text alone is not enough, nor the cursor alone: a suggestion has both.
    func testOnlyAFaintTextWithTheCursorAtItsStartIsASuggestion() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/PromptDraft")
        func paint(_ name: String) throws -> String {
            try XCTUnwrap(String(data: Data(contentsOf: dir.appendingPathComponent(name)), encoding: .utf8))
        }
        func holds(_ text: String) -> Bool { CrewLauncher.paintHoldsOnlySuggestion(Data(text.utf8), cols: 200, rows: 120) }
        let suggestion = try paint("styled-suggestion.vt"), draft = try paint("styled-draft.vt")
        XCTAssertTrue(holds(suggestion))
        XCTAssertFalse(holds(draft))
        // A draft with the cursor taken back to its start, and faint text with the cursor past it.
        XCTAssertFalse(holds(draft.replacingOccurrences(of: "\u{1b}[117;6H", with: "\u{1b}[117;3H")))
        XCTAssertFalse(holds(suggestion.replacingOccurrences(of: "\u{1b}[117;3H", with: "\u{1b}[117;6H")))
        // Typed text with a faint completion after it, and a paint cut short.
        XCTAssertFalse(holds(suggestion.replacingOccurrences(of: "\u{1b}[2myes", with: "ye\u{1b}[2ms")))
        // #576: a cell under the cursor that is not faint counts as typed, inverse or not: no Claude measured draws one.
        XCTAssertFalse(holds(suggestion.replacingOccurrences(of: "\u{1b}[2myes", with: "\u{1b}[7my\u{1b}[0m\u{1b}[2mes")))
        XCTAssertFalse(holds(String(suggestion.prefix(suggestion.count / 2))))
        XCTAssertFalse(holds(""))
    }

    func testAnEmptyPromptIsEmpty() {
        XCTAssertEqual(PromptDraft.read(screen(["> "])), .empty)
        XCTAssertEqual(PromptDraft.read(screen([">"])), .empty)
        XCTAssertEqual(PromptDraft.read(screen(["❯ "])), .empty)
        XCTAssertEqual(PromptDraft.read(screen(["> Try \"fix the failing test\""])), .empty, "the placeholder is not a draft")
        XCTAssertEqual(PromptDraft.read(screen(["> "], footer: [])), .empty, "no footer")
        XCTAssertEqual(PromptDraft.read(screen(["> "]) + "\n\n\n"), .empty, "trailing blank lines")
    }

    func testAnythingTypedIsText() {
        XCTAssertEqual(PromptDraft.read(screen(["> fix the"])), .text)
        XCTAssertEqual(PromptDraft.read(screen(["> /exi"])), .text, "a left-over command")
        XCTAssertEqual(PromptDraft.read(screen(["> ", "  second line"])), .text, "a draft on a second line")
        XCTAssertEqual(PromptDraft.read(screen(["> Try this"])), .text, "only the placeholder form is one")
        XCTAssertEqual(PromptDraft.read(screen(["> Try \"a\" and more"])), .text)
        XCTAssertEqual(PromptDraft.read(screen(["> Try \"fix the test\"", "  and something more"])), .text, "a placeholder with a second line")
        XCTAssertEqual(PromptDraft.read(screen(["> Try \"fix"])), .text, "an unfinished placeholder is typed text")
    }

    func testABoxWithSidesIsReadToo() {
        let top = "╭" + String(repeating: "─", count: 58) + "╮"
        let bottom = "╰" + String(repeating: "─", count: 58) + "╯"
        XCTAssertEqual(PromptDraft.read(["old", top, "│ >                                                        │", bottom].joined(separator: "\n")), .empty)
        XCTAssertEqual(PromptDraft.read(["old", top, "│ > draft                                                  │", bottom].joined(separator: "\n")), .text)
    }

    func testABorderThatWasTypedIsText() {
        for box in [["❯ |"], ["❯ │"], ["❯ ┃"], ["❯ ||"], ["❯ |a|"], ["❯|"], ["❯ ", "  |"], ["❯ ", "  │"], ["❯ ", "  ||"], ["❯ ", "  | |"],
                    ["❯ ", "  |", "  |"], ["❯ Try \"fix the test\"", "  |"]] {
            XCTAssertEqual(PromptDraft.read(roleScreen(box)), .text, "\(box)")
            XCTAssertEqual(PromptDraft.read(screen(box)), .text, "\(box)")
        }
    }

    func testABoxWithSidesLosesOnlyItsOwn() {
        let top = "╭" + String(repeating: "─", count: 58) + "╮", bottom = "╰" + String(repeating: "─", count: 58) + "╯"
        func read(_ lines: [String], side: String = "│") -> PromptDraft.Reading {
            let box = lines.map { side + $0.padding(toLength: 58, withPad: " ", startingAt: 0) + side }
            return PromptDraft.read((["old", top] + box + [bottom]).joined(separator: "\n"))
        }
        for side in ["│", "┃", "|"] {
            XCTAssertEqual(read([" > "], side: side), .empty, side)
            XCTAssertEqual(read([" > ", "   "], side: side), .empty, side)
            XCTAssertEqual(read([" > Try \"fix the failing test\""], side: side), .empty, side)
            XCTAssertEqual(read([" > draft"], side: side), .text, side)
            XCTAssertEqual(read([" > \(side)"], side: side), .text, side)
            XCTAssertEqual(read([" > ", "   \(side)"], side: side), .text, side)
        }
        XCTAssertEqual(PromptDraft.read([top, "│ >", bottom].joined(separator: "\n")), .unknown, "one border is not a pair")
    }

    func testTheLastBoxIsTheOneThatCounts() {
        // An earlier message of the person is shown with the mark, above the box.
        let above = ["> run the tests", "● Running…", String(repeating: "─", count: 60), "  a rule of the output", "● Done."]
        XCTAssertEqual(PromptDraft.read(screen(["> "], above: above)), .empty)
        XCTAssertEqual(PromptDraft.read(screen(["> half a thought"], above: above)), .text)
    }

    /// The rule above the box of `claude -n <role>`, which carries the session name (#512), for a box 60 wide: both edges
    /// are as wide, as in the real screens (`prompt-role-empty`, `prompt-role-draft`).
    private func labelledRule(_ name: String = "mc-dev") -> String {
        String(repeating: "─", count: 60 - 3 - (name.count + 2)) + " \(name) " + String(repeating: "─", count: 3)
    }

    private func roleScreen(_ box: [String], name: String = "mc-dev", above: [String] = ["● Done. The tests pass."]) -> String {
        (above + [labelledRule(name)] + box + [String(repeating: "─", count: 60), "  ⏵⏵ accept edits on (shift+tab to cycle)"])
            .joined(separator: "\n")
    }

    func testARuleThatCarriesTheRolesNameIsTheBoxsEdge() {
        XCTAssertEqual(PromptDraft.read(roleScreen(["> "])), .empty)
        XCTAssertEqual(PromptDraft.read(roleScreen(["> Try \"fix the failing test\""])), .empty)
        XCTAssertEqual(PromptDraft.read(roleScreen(["> half a thought"])), .text)
        XCTAssertEqual(PromptDraft.read(roleScreen(["> ", "  second line"])), .text)
        XCTAssertEqual(PromptDraft.read(roleScreen(["> "], name: "my role")), .empty, "a name with a space")
        XCTAssertEqual(PromptDraft.read("old\n──── mc-dev ─\n> \n" + String(repeating: "─", count: 13)), .empty, "a short rule, as the issue shows it, with an edge as wide")
    }

    func testALabelledRuleAboveAnOlderBoxDoesNotConfuseWhichBoxIsTheLast() {
        // An older box, closed by its bottom rule, then output, then the live box under a labelled rule.
        let older = [labelledRule(), "> an older message",
                      String(repeating: "─", count: 60), "● Working…", "● Done."]
        XCTAssertEqual(PromptDraft.read(roleScreen(["> "], above: older)), .empty)
        XCTAssertEqual(PromptDraft.read(roleScreen(["> half a thought"], above: older)), .text)
        // The older box alone (its labelled top, its bottom) is a box too: it is what the last pair of edges says.
        XCTAssertEqual(PromptDraft.read(older.joined(separator: "\n")), .text)
    }

    func testABoxWhoseEdgesDifferInWidthIsNotRead() {
        let rule = String(repeating: "─", count: 60)
        // A ruled line typed in a draft is taken for the top edge; the empty line under it would read as an empty prompt.
        XCTAssertEqual(PromptDraft.read([rule, "> first", "──── x ─", ">", rule].joined(separator: "\n")), .unknown)
        XCTAssertEqual(PromptDraft.read([rule, "> first", String(repeating: "─", count: 12), ">", rule].joined(separator: "\n")), .unknown,
                       "the same with a plain rule")
        XCTAssertEqual(PromptDraft.read([labelledRule(), "> ", String(repeating: "─", count: 61)].joined(separator: "\n")), .unknown, "an edge a character wider")
    }

    func testALineThatMerelyContainsRuleCharactersIsNotAnEdge() {
        let rule = String(repeating: "─", count: 60)
        // The prompt's own line, a message and a heading with rules in them are not edges.
        XCTAssertEqual(PromptDraft.read([rule, "> a ─── b", rule].joined(separator: "\n")), .text, "the box is read, its line is not an edge")
        XCTAssertEqual(PromptDraft.read(["> a ─── b ──── c ─", "> hello", rule].joined(separator: "\n")), .unknown, "a prompt line with a rule in it")
        XCTAssertEqual(PromptDraft.read(["text ──── name ─", "> hello", rule].joined(separator: "\n")), .unknown, "rule characters not at the start")
        XCTAssertEqual(PromptDraft.read(["──── name─", "> hello", rule].joined(separator: "\n")), .unknown, "no space around the name")
        XCTAssertEqual(PromptDraft.read(["──── ─── ─", "> hello", rule].joined(separator: "\n")), .unknown, "rule characters in the name")
        XCTAssertEqual(PromptDraft.read(["── name ─", "> hello", rule].joined(separator: "\n")), .unknown, "too short a run before the name")
        XCTAssertEqual(PromptDraft.read(["──── name", "> hello", rule].joined(separator: "\n")), .unknown, "no rule after the name")
    }

    func testAScreenWithoutAPromptBoxIsUnknown() {
        XCTAssertEqual(PromptDraft.read(""), .unknown)
        XCTAssertEqual(PromptDraft.read("$ "), .unknown, "a shell")
        XCTAssertEqual(PromptDraft.read("just output\n> a user message\nmore output"), .unknown, "a mark outside a box")
        XCTAssertEqual(PromptDraft.read(String(repeating: "─", count: 60)), .unknown, "one rule")
        XCTAssertEqual(PromptDraft.read(screen(["a box without a prompt mark"])), .unknown)
        XCTAssertEqual(PromptDraft.read(screen([])), .unknown, "two rules with nothing between")
        XCTAssertEqual(PromptDraft.read(screen(["  Do you want to proceed?", "❯ 1. Yes", "  2. No"])), .unknown, "a dialog is not the prompt")
    }
}
