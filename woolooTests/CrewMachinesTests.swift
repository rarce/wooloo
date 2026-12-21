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
        XCTAssertEqual(list.machines[0], CrewMachines.Machine(name: "build-box", state: "connected", version: "0.1.23"))
        XCTAssertTrue(list.machines[0].isConnected)
        XCTAssertEqual(list.machines[1].why, "connection refused")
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

    // MARK: What reads a terminal

    func testAProgramInTheShellsGroupReadsTheTerminalOnlyInLineMode() {
        func reads(_ mode: String, _ rows: String, code: Int = 0) -> Bool? {
            CrewMachines.programReads(.init(code: code, stdout: "speed 38400 baud; rows 40;\nisig \(mode) iexten -echo\nprocesses\n\(rows)\n", stderr: "",
                                            truncated: false, timedOut: false), shell: 41)
        }
        let shell = "    1     1 Ss\n   41    41 Ss+"
        XCTAssertEqual(reads("icanon", shell + "\n   57    41 S+"), true, "the passphrase that bash's profile asks for")
        XCTAssertEqual(reads("-icanon", shell + "\n   57    41 S+"), false, "left in the background, and the shell is at its prompt")
        XCTAssertEqual(reads("icanon", shell), false, "a shell with no line editor of its own")
        XCTAssertEqual(reads("icanon", shell + "\n   57    41 Z+"), false, "ended")
        XCTAssertEqual(reads("icanon", shell + "\n   57    57 S"), false, "in a group of its own")
        XCTAssertNil(reads("icanon", shell, code: 1))
        XCTAssertNil(reads("", shell))
        XCTAssertNil(CrewMachines.programReads(.init(code: 0, stdout: "", stderr: "", truncated: false, timedOut: false), shell: 41))
    }
}
