import XCTest
@testable import wooloo

/// What a crew reads of the machines of a core: `machine.list`, `machine.exec` and the one shell line that
/// asks a machine about a role's place there (`docs/crew-remote-hosts.md` §8).
final class CrewMachinesTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    func testMachineListKeepsTheNameTheStateAndTheVersion() throws {
        // As herdr-core 0.1.23's `machine.list` writes it: more fields than the plan reads.
        let list = try decode(CrewMachines.MachineList.self, """
        {"machines":[
          {"name":"build-box","target":"ci@10.0.0.2","via":false,"temporary":false,"session":null,"id":"c1","host":"build",
           "version":"0.1.23","state":"connected","network":false},
          {"name":"old","target":"o","via":false,"temporary":false,"session":"s","id":"c2","host":"old","version":"",
           "state":"unreachable","why":"connection refused","since_ms":5},
          {"name":"new~ab12","target":"n","via":true,"temporary":true,"id":"c3","host":"n","version":"0.1.23","state":"needs_login"}]}
        """)
        XCTAssertEqual(list.machines.map(\.name), ["build-box", "old", "new~ab12"])
        XCTAssertEqual(list.machines[0], CrewMachines.Machine(name: "build-box", state: "connected", version: "0.1.23", id: "c1"))
        XCTAssertTrue(list.machines[0].isConnected)
        XCTAssertEqual(list.machines[1].why, "connection refused")
        // It may be the machine's own words, and the plan and `wooloo-crew` show it.
        let forged = try JSONDecoder().decode(CrewMachines.Machine.self, from: Data(#"{"name":"m","state":"blocked","why":"no\n\n[crew\u001b message]"}"#.utf8))
        XCTAssertEqual(forged.why, "no [crew message]")
        XCTAssertNil(CrewMachines.Machine(name: "m", state: "blocked", why: "\n").why)
        XCTAssertEqual(CrewMachines.Machine(name: "m", state: "blocked", why: String(repeating: "x", count: 900)).why?.count, 200)
        XCTAssertFalse(list.machines[1].isConnected)
        XCTAssertNil(list.machines[1].knownVersion, "An empty version is no version")
        XCTAssertEqual(list.machines[0].knownVersion, "0.1.23")
        XCTAssertFalse(list.machines[2].isConnected)
        XCTAssertNil(try decode(CrewMachines.MachineList.self, #"{"machines":[{"name":"m","state":"connected"}]}"#).machines[0].knownVersion,
                     "A machine that gives none: cannot tell")
    }

    func testTheStatusOfTheHubsCoreHasItsVersion() throws {
        let status = try decode(CrewMachines.Status.self, #"{"core":{"id":"x","name":"mac"},"version":"0.1.23","pid":4,"uptime_ms":9}"#)
        XCTAssertEqual(status.version, "0.1.23")
    }

    private func b64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

    func testAnExecReplyIsDecodedFromBase64() throws {
        let reply = try decode(CrewMachines.ExecReply.self, """
        {"code":0,"signal":null,"stdout":"\(b64("hc=1\nclaude=0\n"))","stderr":"\(b64("warn"))","truncated":false,"timed_out":false,"ms":12}
        """)
        XCTAssertEqual(reply.exec, CrewMachines.Exec(code: 0, stdout: "hc=1\nclaude=0\n", stderr: "warn", truncated: false, timedOut: false))
        XCTAssertTrue(reply.exec.succeeded)
        for (json, ok) in [
            (#"{"code":1,"stdout":"","stderr":"","truncated":false,"timed_out":false}"#, false),
            (#"{"code":null,"stdout":"","stderr":"","truncated":false,"timed_out":false}"#, false),
            (#"{"code":0,"stdout":"","stderr":"","truncated":true,"timed_out":false}"#, false),
            (#"{"code":0,"stdout":"","stderr":"","truncated":false,"timed_out":true}"#, false),
        ] {
            XCTAssertEqual(try decode(CrewMachines.ExecReply.self, json).exec.succeeded, ok, json)
        }
        XCTAssertEqual(try decode(CrewMachines.ExecReply.self, #"{"code":0,"stdout":"!!notbase64","stderr":"","truncated":false,"timed_out":false}"#).exec.stdout,
                       "", "Output that is not base64 says nothing")
    }

    func testTheProbeOutputIsReadOnlyWhenItSaysEverything() {
        XCTAssertEqual(CrewMachines.probe(from: "hc=1\nclaude=1\nroot=/home/ci/wooloo\n"),
                       CrewMachines.Probe(hc: true, physicalRoot: "/home/ci/wooloo", claude: true))
        XCTAssertEqual(CrewMachines.probe(from: "banner\nhc=0\nclaude=0\nroot-missing\n"),
                       CrewMachines.Probe(hc: false, physicalRoot: nil, claude: false), "A banner before the answer does not matter")
        XCTAssertEqual(CrewMachines.probe(from: "hc=1\nclaude=1\nroot=/with space/x\n")?.physicalRoot, "/with space/x")
        for partial in ["", "hc=1\nclaude=1\n", "hc=1\nroot=/x\n", "claude=1\nroot=/x\n", "Permission denied\n"] {
            XCTAssertNil(CrewMachines.probe(from: partial), partial)
        }
    }

    func testTheProbeLineQuotesTheRootAndAlwaysExitsZero() {
        let plain = CrewMachines.probeScript(root: "/home/ci/wooloo")
        XCTAssertTrue(plain.contains("cd -- '/home/ci/wooloo'"), plain)
        XCTAssertTrue(plain.hasSuffix("exit 0"), plain)
        for part in ["hc --version", "command -v claude", "pwd -P", "echo hc=1", "echo hc=0", "echo claude=1", "echo claude=0", "root-missing"] {
            XCTAssertTrue(plain.contains(part), part)
        }
        // A root with a quote, a space or shell signs stays one word.
        let hostile = CrewMachines.probeScript(root: "/it's $(rm -rf ~); `x`")
        XCTAssertTrue(hostile.contains(#"cd -- '/it'\''s $(rm -rf ~); `x`'"#), hostile)
    }

    /// `machine.exec` runs a line through the account's login shell (fish, nushell): both scripts are POSIX and go under `/bin/sh -c`.
    func testBothLinesRunUnderBinShellWhateverTheAccountsShellIs() {
        let script = CrewMachines.probeScript(root: "/home/ci/wooloo")
        let probe = CrewMachines.probeLine(root: "/home/ci/wooloo")
        XCTAssertTrue(probe.hasPrefix("/bin/sh -c '"), probe)
        XCTAssertEqual(probe, "/bin/sh -c '" + script.replacingOccurrences(of: "'", with: "'\\''") + "'")
        let write = CrewMachines.writeLine(path: "/home/ci/x.txt")
        let inner = CrewMachines.writeScript(path: "/home/ci/x.txt")
        XCTAssertEqual(write, "/bin/sh -c '" + inner.replacingOccurrences(of: "'", with: "'\\''") + "'")
    }

    func testTheWriteLineMakesTheDirectoryAndQuotesThePath() {
        XCTAssertEqual(CrewMachines.writeScript(path: "/home/ci/wooloo/.herdr/prompts/dev.txt"),
                       "mkdir -p -- '/home/ci/wooloo/.herdr/prompts' && cat > '/home/ci/wooloo/.herdr/prompts/dev.txt'")
        XCTAssertEqual(CrewMachines.writeScript(path: "/it's/a b/x.txt"), #"mkdir -p -- '/it'\''s/a b' && cat > '/it'\''s/a b/x.txt'"#)
    }

    // MARK: Whether a role runs on a machine

    private func answer(_ output: String, code: Int? = 0, truncated: Bool = false, timedOut: Bool = false) -> CrewMachines.Exec {
        .init(code: code, stdout: output, stderr: "", truncated: truncated, timedOut: timedOut)
    }

    private func presence(_ answer: CrewMachines.Exec?, listed: [CrewMachines.Listed] = []) -> CrewMachines.Presence {
        CrewMachines.presence(of: "fx-dev", on: "build-box", answer: answer, listed: listed)
    }

    private func listed(_ address: String, tab: String?, live: Bool = true) -> CrewMachines.Listed {
        .init(address: address, isLive: live, tab: tab)
    }

    func testTheMachineIsAskedForTheTerminalsOfTheCrewAndNotOfARole() {
        let line = CrewMachines.terminalsLine(crew: "it's-1")
        XCTAssertEqual(line, CrewMachines.posix(#"hc --json ls --label 'crew.project=it'\''s-1'"#))
        XCTAssertFalse(line.contains("crew.tab"), line)
    }

    func testTheTerminalsAMachineLists() {
        XCTAssertEqual(CrewMachines.liveTerminals(in: "{\"hidden_finished\":0,\"terminals\":[]}\n"), [])
        XCTAssertEqual(CrewMachines.liveTerminals(in: #"{"terminals":[{"address":"t4","state":"live"},{"address":"t5","state":"finished"}]}"#), ["t4"])
        XCTAssertEqual(CrewMachines.liveTerminals(in: #"{"terminals":[{"address":"t4"}]}"#), ["t4"], "a row with no state is not a finished one")
        XCTAssertEqual(CrewMachines.liveTerminals(in: "Welcome to {box}\n{ not json\n{\n \"terminals\": [\n{\"address\":\"t4\"}]\n}\n"), ["t4"],
                       "a banner before the JSON, and JSON on several lines")
        for output in ["", "\n", "Permission denied\n", "[]", "{}", "{\"terminals\":null}", "{\"terminals\":{}}", "{\"terminals\":[{\"address\":\"t4\"}",
                       "{\"terminals\":[{}]}", "{\"terminals\":[7]}", "{\"terminals\":[{\"address\":\"\"}]}", "{\"error\":\"no core\"}"] {
            XCTAssertNil(CrewMachines.liveTerminals(in: output), output)
        }
    }

    func testARoleIsAbsentOnlyWhenItsMachineSaysSo() {
        let none = "{\"hidden_finished\":0,\"terminals\":[]}\n", one = #"{"terminals":[{"address":"t4","state":"live"}]}"#
        XCTAssertEqual(presence(answer(none)), .absent)
        XCTAssertEqual(presence(answer(#"{"terminals":[{"address":"mac/t4","state":"live"}]}"#)), .absent, "a terminal the machine mirrors is another machine's")
        XCTAssertEqual(presence(answer(one)), .unlisted)
        for silent in [nil, answer(none, timedOut: true), answer("", code: nil, timedOut: true)] {
            XCTAssertEqual(presence(silent), .unknown(.unanswered))
        }
        for unusable in [answer(none, code: 1), answer("", code: 127), answer(none, code: nil), answer(none, truncated: true), answer("")] {
            XCTAssertEqual(presence(unusable), .unknown(.unusable), "it answered")
        }
    }

    func testATerminalListedAsAnotherRolesIsNotThisRole() {
        let one = #"{"terminals":[{"address":"t4","state":"live"}]}"#
        let two = #"{"terminals":[{"address":"t4","state":"live"},{"address":"t5","state":"live"}]}"#
        let other = listed("build-box/t4", tab: "fx-old")
        XCTAssertEqual(presence(answer(one), listed: [other]), .absent)
        XCTAssertEqual(presence(answer(two), listed: [other]), .unlisted, "that one is known, and there is one more")
        for row in [listed("build-box/t4", tab: nil), listed("build-box/t4", tab: ""), listed("build-box/t4", tab: "fx-old", live: false),
                    listed("build-box/t4", tab: "fx-dev"), listed("other-box/t4", tab: "fx-old"), listed("t4", tab: "fx-old")] {
            XCTAssertEqual(presence(answer(one), listed: [row]), .unlisted, "\(row)")
        }
    }

    func testAMachineThatIsNotConnectedCannotBeAsked() {
        let down = CrewMachines.Machine(name: "build-box", state: "unreachable", why: "refused")
        XCTAssertEqual(CrewMachines.doubt(about: "build-box", in: nil), .machinesUnreadable)
        XCTAssertEqual(CrewMachines.doubt(about: "build-box", in: [.init(name: "other", state: "connected")]), .unknownMachine)
        XCTAssertEqual(CrewMachines.doubt(about: "build-box", in: [down]), .notConnected(state: "unreachable", why: "refused"))
        XCTAssertNil(CrewMachines.doubt(about: "build-box", in: [.init(name: "build-box", state: "connected")]))
    }

    func testAMachineIsTheOneOfThePlacementByTheIdOfItsCoreAndNotByItsName() throws {
        let placed = try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/x")
        func another(_ id: String?, noted: String?) throws -> Bool {
            let placement = try XCTUnwrap(try placed.launched(try XCTUnwrap(placed.placement(on: "build-box")), on: "build-box", by: "main", core: noted).placement(on: "build-box"))
            return CrewMachines.isAnother("build-box", than: placement, in: [.init(name: "build-box", state: "connected", id: id)])
        }
        XCTAssertFalse(try another("c1", noted: "c1"))
        XCTAssertTrue(try another("c2", noted: "c1"))
        XCTAssertTrue(try another(nil, noted: "c1"), "one that gives no id may be any")
        XCTAssertFalse(try another("c2", noted: nil), "nothing was noted to compare with")
    }

    // MARK: What reads a terminal

    func testAProgramInTheShellsGroupReadsTheTerminalOnlyInLineMode() {
        func reads(_ mode: String, _ readers: String, code: Int = 0) -> [CrewMachines.Reader]? {
            CrewMachines.readers(.init(code: code, stdout: "speed 38400 baud; rows 40;\nisig \(mode) iexten -echo\nreaders\n\(readers)", stderr: "",
                                            truncated: false, timedOut: false))
        }
        XCTAssertEqual(reads("icanon", "57 ssh-add\n"), [.init(pid: "57", name: "ssh-add")], "the passphrase that bash's profile asks for")
        XCTAssertEqual(reads("icanon", "57 /Applications/My Tools/ask me\n58\n"), [.init(pid: "57", name: "ask me"), .init(pid: "58", name: "a program")],
                       "a Mac gives the path, which may have spaces")
        XCTAssertEqual(reads("-icanon", "57 sleep\n"), [], "the shell is at its prompt")
        XCTAssertEqual(reads("icanon", ""), [], "a shell with no line editor, alone")
        XCTAssertNil(reads("icanon", "57\n", code: 1))
        XCTAssertNil(reads("", ""))
        XCTAssertNil(CrewMachines.readers(.init(code: 0, stdout: "", stderr: "", truncated: false, timedOut: false)))
    }

    /// A list that could not be read is not an empty one, and the mode is told all the same.
    func testAListThatCouldNotBeReadHidesWhatReadsOnlyInLineMode() {
        func answer(_ mode: String, _ end: String = "unread\n", code: Int = 0) -> CrewMachines.Exec {
            .init(code: code, stdout: "speed 38400 baud; rows 40;\nisig \(mode)\n\(end)", stderr: "", truncated: false, timedOut: false)
        }
        XCTAssertNil(CrewMachines.readers(answer("icanon -echo")))
        XCTAssertTrue(CrewMachines.hidesReaders(answer("icanon -echo")))
        XCTAssertEqual(CrewMachines.mode(answer("icanon -echo")), .line)
        XCTAssertEqual(CrewMachines.mode(answer("-icanon echo")), .key)
        XCTAssertEqual(CrewMachines.readers(answer("-icanon -echo")), [], "at its prompt nothing else matters")
        XCTAssertFalse(CrewMachines.hidesReaders(answer("-icanon -echo")))
        XCTAssertFalse(CrewMachines.hidesReaders(answer("icanon echo", "readers\n")), "a list with nothing in it")
        XCTAssertFalse(CrewMachines.hidesReaders(answer("icanon echo", code: 1)), "it told nothing at all")
        XCTAssertEqual(CrewMachines.inUse(answer("-icanon -echo"), argv: ["-zsh"]), "what its shell is doing could not be read", "a terminal is never ended on it")
    }

    func testTheModeOfATerminalTellsAPromptFromAQuestion() {
        func mode(_ flags: String) -> CrewMachines.Mode? {
            CrewMachines.mode(.init(code: 0, stdout: "speed 38400 baud; rows 40;\nlflags: \(flags) isig iexten echoe -echok echoke -echonl\nreaders\n", stderr: "",
                                    truncated: false, timedOut: false))
        }
        XCTAssertEqual(mode("icanon echo"), .line)
        XCTAssertEqual(mode("icanon -echo"), .line, "a passphrase")
        XCTAssertEqual(mode("-icanon -echo"), .prompt)
        XCTAssertEqual(mode("-icanon echo"), .key)
        XCTAssertNil(mode(""))
    }

    /// Every start rests on this: the shells of this system, interactive on a real terminal, at their prompt and asking for one key.
    func testAShellAtItsPromptAndOneThatAsksForAKeyOnARealTerminal() throws {
        XCTAssertEqual(try mode(of: "/bin/bash", files: ":", until: .prompt), .prompt)
        XCTAssertEqual(try mode(of: "/bin/bash", files: "read -n 1 x", until: .key), .key)
        XCTAssertEqual(try mode(of: "/bin/bash", files: "read x", until: .line), .line)
        for zsh in ["/bin/zsh", "/usr/bin/zsh"] where FileManager.default.isExecutableFile(atPath: zsh) {
            XCTAssertEqual(try mode(of: zsh, files: ":", until: .prompt), .prompt)
            XCTAssertEqual(try mode(of: zsh, files: "read -k 1 x", until: .key), .key)
            XCTAssertEqual(try mode(of: zsh, files: "read -q x", until: .key), .key)
        }
        for tcsh in ["/bin/tcsh", "/usr/bin/tcsh"] where FileManager.default.isExecutableFile(atPath: tcsh) {
            XCTAssertEqual(try mode(of: tcsh, files: "set x", until: .prompt), .prompt)
        }
        #if os(macOS)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: "/bin/zsh"), "the shell of a Mac")
        #endif
    }

    /// The mode of a terminal where `shell` is interactive and its startup file runs `files`: `until` as soon as it is, else the last one told.
    private func mode(of shell: String, files: String, until: CrewMachines.Mode) throws -> CrewMachines.Mode? {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("wooloo-shell-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let bash = shell.hasSuffix("bash"), file = home.appendingPathComponent("pid")
        let startup = home.appendingPathComponent(bash ? ".bashrc" : shell.hasSuffix("zsh") ? ".zshrc" : ".tcshrc")
        try "echo $$ > \"$F\"\n\(files)\n".write(to: startup, atomically: true, encoding: .utf8)
        return try onATerminal([shell] + (bash ? ["--rcfile", startup.path, "-i"] : ["-i"]), file: file,
                               environment: ["HOME": home.path, "ZDOTDIR": home.path, "TERM": "xterm-256color"]) { pid in
            let deadline = Date().addingTimeInterval(10)
            var told: CrewMachines.Mode?
            repeat {
                told = CrewMachines.mode(try self.ask(pid))
                if told == until { return told }
                Thread.sleep(forTimeInterval: 0.05)
            } while Date() < deadline
            return told
        }
    }

    func testOnlyAShellThatEditsItsLineTellsThatItIsAtItsPrompt() {
        for shell in [["/bin/zsh", "-l"], ["-zsh"], ["bash", "-l"], ["/usr/bin/fish"], ["-tcsh"]] { XCTAssertTrue(CrewMachines.editsItsLine(shell), "\(shell)") }
        for other in [["/bin/sh", "-l"], ["-sh"], ["dash"], ["node", "/bin/zsh"], [], nil] { XCTAssertFalse(CrewMachines.editsItsLine(other), "\(other ?? [])") }
    }

    /// A person runs it in any shell and in any window, also one of another core's terminals.
    func testACommandForAPersonNamesTheSession() throws {
        XCTAssertEqual(CrewMachines.advised("kill box/t1", session: "main"), "`env -u HC_SOCKET HC_SESSION=main hc kill box/t1`")
        for session in ["main", "my core", "it's", "$HOME;x"] {
            let line = CrewMachines.advised("kill box/t1", session: session).dropFirst().dropLast()
            XCTAssertTrue(line.hasSuffix(" hc kill box/t1"))
            let run = Process(), output = Pipe()
            run.executableURL = URL(fileURLWithPath: "/bin/sh")
            run.arguments = ["-c", String(line).replacingOccurrences(of: " hc kill", with: " /bin/sh -c 'printf %s \"${HC_SOCKET-none} $HC_SESSION $1\"' - ")]
            run.environment = ["HC_SOCKET": "/another", "HC_SESSION": "another", "PATH": "/usr/bin:/bin"]
            run.standardOutput = output
            try run.run()
            XCTAssertEqual(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "none \(session) box/t1")
            run.waitUntilExit()
        }
    }

    func testEveryProgramThatMayReadIsNamedUpToThree() {
        let readers = ["sleep", "ssh-add", "gpg", "su", "cat"].enumerated().map { CrewMachines.Reader(pid: String($0.offset + 1), name: $0.element) }
        XCTAssertEqual(CrewMachines.named(Array(readers.prefix(1))), "`sleep` (pid 1)")
        XCTAssertEqual(CrewMachines.named(Array(readers.prefix(2))), "`sleep` (pid 1) or `ssh-add` (pid 2)")
        XCTAssertEqual(CrewMachines.named(Array(readers.prefix(3))), "`sleep` (pid 1), `ssh-add` (pid 2) or `gpg` (pid 3)")
        XCTAssertEqual(CrewMachines.named(readers), "`sleep` (pid 1), `ssh-add` (pid 2), `gpg` (pid 3) and 2 more")
    }

    /// The line itself, run on this system's `ps` and `stty` against a real terminal. `script` runs a shell without job control there.
    func testTheLineTellsWhatReadsARealTerminal() throws {
        // Each program notes its shell's pid, and only then becomes what it is: the line is not run before it is there.
        let member = "sh -c 'echo $PPID > \"$1\"; exec $2' - \"$F\""
        XCTAssertEqual(try readers("stty icanon; \(member) cat; :"), ["cat"], "a program in front")
        XCTAssertEqual(try readers("stty icanon; \(member) 'cat /dev/tty' < /dev/null; :"), ["cat"], "one that asks through /dev/tty, as ssh-add does")
        XCTAssertEqual(try readers("stty -icanon; \(member) cat; :"), [], "the terminal is not in line mode")
        XCTAssertEqual(try readers("stty icanon; \(member) 'sleep 60' & read -r x"), ["sleep"],
                       "left in the background by a shell in line mode: nothing here tells it from a program that asks through /dev/tty")
    }

    /// A job in its own process group, which the question before a launch leaves out, counts before a terminal is ended.
    func testAJobInTheBackgroundOfARealTerminalMeansThatItIsInUse() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("wooloo-terminal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let script = "stty icanon; set -m; sh -c 'echo $PPID > \"$1\"; exec sleep 20' - \"$F\" & read -r x"
        try onATerminal(["/bin/bash", "--noprofile", "--norc", "-c", script], file: file) { shell in
            XCTAssertEqual(try CrewMachines.readers(self.ask(shell)), [])
            let used = try XCTUnwrap(CrewMachines.inUse(self.ask(shell, CrewMachines.occupantsLine), argv: ["/bin/sh"]))
            XCTAssertNotNil(used.range(of: "^`sleep` \\(pid [0-9]+\\) runs in its terminal$", options: .regularExpression), used)
        }
    }

    /// The helper of a prompt theme, detached from the shell and still on its terminal, is nobody's work.
    func testAProcessThatTheFilesDetachedDoesNotKeepATerminalInUse() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("wooloo-terminal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        // The subshell ends, so the program is no longer below the shell; the pid is noted once it is so.
        let script = "stty icanon; (sleep 20 &); echo $$ > \"$F\"; read -r x"
        try onATerminal(["/bin/bash", "--noprofile", "--norc", "-c", script], file: file) { shell in
            XCTAssertEqual(try CrewMachines.readers(self.ask(shell)).map { $0.map(\.name) }, ["sleep"], "it is on the terminal")
            XCTAssertNil(CrewMachines.inUse(try self.ask(shell, CrewMachines.occupantsLine), argv: ["/bin/sh"]))
        }
    }

    /// A list that could not be read is not an empty one: the terminal would be ended with the job that nobody saw.
    func testAProcessListThatFailsNeverMeansThatATerminalIsFree() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wooloo-ps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let real = try XCTUnwrap(["/bin/ps", "/usr/bin/ps"].first { FileManager.default.isExecutableFile(atPath: $0) })
        // Only this test's own line sees it: a `ps` that answers about one process, and lists all of them as `$LIST` says.
        let stub = folder.appendingPathComponent("ps")
        try "#!/bin/sh\ncase $1 in -ax) eval \"$LIST\";; *) exec \(real) \"$@\";; esac\n".write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let file = folder.appendingPathComponent("pid")
        let script = "stty icanon; set -m; sh -c 'echo $PPID > \"$1\"; exec sleep 20' - \"$F\" & read -r x"
        try onATerminal(["/bin/bash", "--noprofile", "--norc", "-c", script], file: file) { shell in
            func used(_ list: String) throws -> String? {
                let answer = try self.ask(shell, CrewMachines.occupantsLine, environment: ["PATH": folder.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "LIST": list])
                return CrewMachines.inUse(answer, argv: ["/bin/sh"])
            }
            let whole = "exec \(real) \"$@\""
            XCTAssertEqual(try used(whole)?.contains("`sleep`"), true, "the stub passes a list on")
            let unread = "what its shell is doing could not be read"
            XCTAssertEqual(try used("exit 1"), unread, "it fails")
            XCTAssertEqual(try used("\(real) \"$@\" | head -n 1; exit 1"), unread, "it fails half way")
            XCTAssertEqual(try used("exit 0"), unread, "an empty list")
            XCTAssertEqual(try used("echo '1 0 ?? Ss launchd'"), unread, "a list without the shell")

            // The question before a line is typed: the job is in another group, so a list that was read names nobody.
            func hides(_ list: String) throws -> Bool {
                let answer = try self.ask(shell, environment: ["PATH": folder.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "LIST": list])
                XCTAssertEqual(CrewMachines.mode(answer), .line, "\(list): \(answer.stdout)")
                return CrewMachines.hidesReaders(answer)
            }
            XCTAssertFalse(try hides(whole))
            for list in ["exit 1", "\(real) \"$@\" | head -n 1; exit 1", "exit 0", "echo '1 1 Ss launchd'"] { XCTAssertTrue(try hides(list), list) }
        }
    }

    func testAShellIsFreeOnlyAtItsPromptWithNothingElseThere() {
        func used(_ flags: String, _ others: String = "", argv: [String] = ["-zsh"]) -> String? {
            CrewMachines.inUse(.init(code: 0, stdout: "speed 38400 baud;\nisig \(flags)\nreaders\n\(others)", stderr: "", truncated: false, timedOut: false), argv: argv)
        }
        XCTAssertNil(used("-icanon -echo"))
        XCTAssertNil(used("icanon echo", argv: ["/bin/sh", "-l"]), "the prompt of a shell that never edits its line")
        XCTAssertEqual(used("icanon echo"), "its shell is not at its prompt")
        XCTAssertEqual(used("-icanon echo"), "its shell is asking something and waits for a key")
        XCTAssertEqual(used("-icanon -echo", "77 /usr/bin/vim\n"), "`vim` (pid 77) runs in its terminal")
        XCTAssertEqual(used("-icanon -echo", "77 vim\n78 make\n79 cc\n"), "`vim` (pid 77) and 2 more run in its terminal")
        XCTAssertEqual(used(""), "what its shell is doing could not be read")
        XCTAssertEqual(CrewMachines.inUse(nil, argv: ["-zsh"]), "what its shell is doing could not be read")
    }

    /// The names that the line gives for a terminal where `/bin/bash` runs `script`.
    private func readers(_ script: String) throws -> [String] {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("wooloo-terminal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        return try onATerminal(["/bin/bash", "--noprofile", "--norc", "-c", script], file: file) { shell in
            let answer = try self.ask(shell)
            return try XCTUnwrap(CrewMachines.readers(answer), "not told: \(answer.stdout)").map(\.name)
        }
    }

    /// Runs `command` on a terminal of its own and gives `body` the pid that it writes to `file` (`$F`).
    private func onATerminal<Value>(_ command: [String], file: URL, environment: [String: String] = [:], _ body: (Int64) throws -> Value) throws -> Value {
        let terminal = Process(), input = Pipe()
        terminal.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        #if os(macOS)
        terminal.arguments = ["-q", "/dev/null"] + command
        #else
        terminal.arguments = ["-q", "-c", "exec " + command.map(CrewPlanner.shellWord).joined(separator: " "), "/dev/null"]
        #endif
        terminal.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "F": file.path, "SHELL": "/bin/bash"].merging(environment) { $1 }
        terminal.standardInput = input
        terminal.standardOutput = FileHandle.nullDevice
        terminal.standardError = FileHandle.nullDevice
        try terminal.run()
        var shell: Int64?
        defer {
            if let shell { kill(-pid_t(shell), SIGKILL) }
            terminal.terminate()
            terminal.waitUntilExit()
        }
        let deadline = Date().addingTimeInterval(10)
        while shell == nil, Date() < deadline {
            shell = (try? String(contentsOf: file, encoding: .utf8)).flatMap { $0.hasSuffix("\n") ? Int64($0.dropLast()) : nil }
            if shell == nil { Thread.sleep(forTimeInterval: 0.05) }
        }
        return try body(try XCTUnwrap(shell, "the terminal's shell did not start"))
    }

    private func ask(_ shell: Int64, _ line: (Int64) -> String = CrewMachines.inputLine, environment: [String: String]? = nil) throws -> CrewMachines.Exec {
        let asked = Process(), output = Pipe()
        asked.executableURL = URL(fileURLWithPath: "/bin/sh")
        asked.arguments = ["-c", line(shell)]
        if let environment { asked.environment = environment }
        asked.standardOutput = output
        try asked.run()
        let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        asked.waitUntilExit()
        return CrewMachines.Exec(code: Int(asked.terminationStatus), stdout: said, stderr: "", truncated: false, timedOut: false)
    }
}
