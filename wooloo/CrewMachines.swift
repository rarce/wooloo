import Foundation

/// What a crew asks herdr-core about the machines it knows (`docs/crew-remote-hosts.md` §8, tasks 2.1–2.2):
/// the machines `machine.list` shows, what `machine.exec` answers, and the one shell line that asks a machine
/// whether a role can run there. Pure: nothing here talks to a core (`CrewMachinesClient` does).
enum CrewMachines {
    /// The words core has for a machine's state.
    static let states: Set<String> = ["connecting", "connected", "needs_login", "needs_update", "unreachable", "blocked", "inbound_only"]

    /// One entry of `machine.list`, of what the plan reads. Core's other fields are ignored.
    struct Machine: Decodable, Equatable, Sendable {
        let name: String
        /// One of `states`.
        let state: String
        /// The machine's `hc` version when last seen; absent or empty is "cannot tell".
        let version: String?
        /// Why it is not connected, when core says. It may be the machine's own words: the plan shows it to a person, on one line,
        /// and `wooloo-crew`, whose reader is a role, never does.
        let why: String?
        /// The permanent id of the machine's own core, which its name is not: names belong to the core that lists them.
        let id: String?

        init(name: String, state: String, version: String? = nil, why: String? = nil, id: String? = nil) {
            self.name = name
            self.state = state
            self.version = version
            self.why = why.map { CrewStarHealth.shown($0, limit: 200) }.flatMap { $0.isEmpty ? nil : $0 }
            self.id = id
        }

        private enum CodingKeys: String, CodingKey { case name, state, version, why, id }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(name: try values.decode(String.self, forKey: .name), state: try values.decode(String.self, forKey: .state),
                      version: try values.decodeIfPresent(String.self, forKey: .version), why: try values.decodeIfPresent(String.self, forKey: .why),
                      id: try values.decodeIfPresent(String.self, forKey: .id))
        }

        var isConnected: Bool { state == "connected" }

        /// The version when core gave one.
        var knownVersion: String? { version.flatMap { $0.isEmpty ? nil : $0 } }
    }

    struct MachineList: Decodable, Sendable {
        let machines: [Machine]
    }

    /// `server.status`, of what the plan reads: the version of the hub's core.
    struct Status: Decodable, Sendable {
        let version: String
    }

    /// What a command run on a machine did (`machine.exec`): its output is base64 in the reply.
    struct Exec: Equatable, Sendable {
        let code: Int?
        let stdout: String
        let stderr: String
        let truncated: Bool
        let timedOut: Bool

        /// It ran to its end and exited zero, with all its output.
        var succeeded: Bool { code == 0 && !timedOut && !truncated }
    }

    /// The reply of `machine.exec` as core writes it.
    struct ExecReply: Decodable, Sendable {
        let code: Int?
        let stdout: String
        let stderr: String
        let truncated: Bool
        let timedOut: Bool

        enum CodingKeys: String, CodingKey { case code, stdout, stderr, truncated, timedOut = "timed_out" }

        /// Decoded text: output that is not valid base64 or UTF-8 is what it is not, so it becomes "".
        var exec: Exec {
            func text(_ base64: String) -> String { Data(base64Encoded: base64).map { String(decoding: $0, as: UTF8.self) } ?? "" }
            return Exec(code: code, stdout: text(stdout), stderr: text(stderr), truncated: truncated, timedOut: timedOut)
        }
    }

    // MARK: Asking a machine

    /// What one command on a machine found about a role's place there.
    struct Probe: Equatable, Sendable {
        /// `hc` runs there (`hc --version` exits zero).
        var hc: Bool
        /// What `cd -- <root> && pwd -P` printed: the physical path of the root; nil when it cannot be entered.
        var physicalRoot: String?
        /// `claude` is on the PATH of the shell core's `machine.exec` runs.
        var claude: Bool
    }

    /// `script` for the machine's shell as `/bin/sh -c`: `machine.exec` runs a `line` through the account's login shell, which
    /// may be fish or nushell, and the scripts below are POSIX.
    static func posix(_ script: String) -> String { "/bin/sh -c " + quote(script) }

    private static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The line to run on the machine: `probeScript` under `/bin/sh -c`.
    static func probeLine(root: String) -> String { posix(probeScript(root: root)) }

    /// The line that asks which `claude` the machine runs, found as `probeScript` finds it.
    static let claudeVersionLine = posix("claude --version")

    /// The shell script that asks about a role's place, with `root` quoted. It prints one `key=value` line for each fact
    /// and always exits zero, so that a missing program is an answer and not a failure to ask.
    static func probeScript(root: String) -> String {
        let quoted = quote(root)
        return "if hc --version >/dev/null 2>&1; then echo hc=1; else echo hc=0; fi; "
            + "if command -v claude >/dev/null 2>&1; then echo claude=1; else echo claude=0; fi; "
            + "if p=$(cd -- \(quoted) 2>/dev/null && pwd -P); then echo \"root=$p\"; else echo root-missing; fi; exit 0"
    }

    /// The line that asks what core's `foreground` cannot tell of the terminal whose shell is `shell`: its mode, and the other processes
    /// of the shell's group. One `-o` for each column: the `ps` of a Mac takes what follows a `=` as the column's title, commas included.
    /// Their input is not asked about: one that prompts through `/dev/tty` (`ssh`, `sudo`) may have it anywhere.
    ///
    /// "readers" comes before a list that was read whole, with the shell itself in it. When it was not, the line says "unread" and still tells the
    /// mode: a pipeline would hide the failure, and nothing listed would mean that no program reads there.
    static func inputLine(shell: Int64) -> String {
        posix("t=$(ps -o tty= -p \(shell) | tr -d ' ') && [ -n \"$t\" ] && stty -a < \"/dev/$t\" && "
            + "if l=$(ps -ax -o pid= -o pgid= -o stat= -o comm=) && printf '%s\\n' \"$l\" | grep -q '^ *\(shell) '; then echo readers; "
            + "printf '%s\\n' \"$l\" | while read -r p g s c; do "
            + "[ \"$g\" = \(shell) ] && [ \"$p\" != \(shell) ] || continue; case $s in Z*) continue;; esac; printf '%s %s\\n' \"$p\" \"$c\"; done; "
            + "else echo unread; fi")
    }

    /// The same question about the jobs of the shell, whatever their group: what someone runs there, in the background or suspended too. A process
    /// that is on the terminal and is not the shell's child was detached by the files, as a prompt's helper is (`gitstatusd` of
    /// powerlevel10k, which stays as long as the shell): counted, a terminal with such a prompt would never be free.
    ///
    /// The answer may end the terminal, so the list is read whole before "readers" says that there is one: a `ps` that fails, or gives a list
    /// without the shell itself, leaves the line without an answer. A pipeline would hide it, since its status is its last command's.
    static func occupantsLine(shell: Int64) -> String {
        posix("t=$(ps -o tty= -p \(shell) | tr -d ' ') && [ -n \"$t\" ] && l=$(ps -ax -o pid= -o ppid= -o tty= -o stat= -o comm=) && "
            + "printf '%s\\n' \"$l\" | grep -q '^ *\(shell) ' && stty -a < \"/dev/$t\" && echo readers && "
            + "printf '%s\\n' \"$l\" | while read -r p o y s c; do "
            + "[ \"$o\" = \(shell) ] && [ \"$y\" = \"$t\" ] || continue; case $s in Z*) continue;; esac; printf '%s %s\\n' \"$p\" \"$c\"; done")
    }

    /// Why the terminal of a shell in front, whose command line is `argv`, is not to be ended, from its answer to `occupantsLine`: nil when the
    /// shell is at its prompt with nothing else there. No answer is a doubt, and so a reason.
    static func inUse(_ answer: Exec?, argv: [String]?) -> String? {
        guard let answer, let mode = mode(answer), let others = processes(answer) else { return "what its shell is doing could not be read" }
        if let first = others.first {
            return named([first]) + (others.count == 1 ? " runs" : " and \(others.count - 1) more run") + " in its terminal"
        }
        switch mode {
        case .key: return "its shell is asking something and waits for a key"
        // A shell that never edits its line is at its prompt in this mode too.
        case .line: return editsItsLine(argv) ? "its shell is not at its prompt" : nil
        case .prompt: return nil
        }
    }

    /// A program that may be reading a terminal: its pid on the terminal's machine, and its name without the path that a Mac gives.
    struct Reader: Equatable, Sendable {
        let pid: String
        let name: String
    }

    /// What the mode of a terminal says of the shell in front.
    enum Mode: Equatable, Sendable {
        /// Lines are read whole: the shell is in its startup files, runs a line, or never edits its own.
        case line
        /// One key is read, and shown (`read -k` of zsh, `read -n` of bash): something is asked, and what is typed answers it.
        case key
        /// Nothing is shown but by whoever reads: a shell that edits its line, at its prompt (zsh, bash, fish and tcsh, measured).
        case prompt
    }

    /// Nil when it was not told.
    static func mode(_ answer: Exec) -> Mode? {
        guard answer.succeeded, let told = parts(answer)?.mode else { return nil }
        let mode = told.split { " ;\n\t".contains($0) }
        if mode.contains("icanon") { return .line }
        guard mode.contains("-icanon") else { return nil }
        return mode.contains("echo") ? .key : .prompt
    }

    /// Whether the shell of `argv` edits its line at the prompt, unless its files turn that off: `sh` may be one that never does.
    static func editsItsLine(_ argv: [String]?) -> Bool {
        guard let program = argv?.first?.split(separator: "/").last else { return false }
        return ["bash", "zsh", "fish", "tcsh", "csh"].contains(program.hasPrefix("-") ? program.dropFirst() : program)
    }

    /// `readers` as a sentence names them: all of them, since nothing tells which one reads, up to three.
    static func named(_ readers: [Reader]) -> String {
        let names = readers.prefix(3).map { "`\($0.name)` (pid \($0.pid))" }
        if readers.count > names.count { return names.joined(separator: ", ") + " and \(readers.count - names.count) more" }
        return names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " or " + names[names.count - 1]
    }

    /// The programs other than the shell that may read that terminal while core says that the shell is in front. Bash and fish run what is in their
    /// startup files in their own process group, and core names a group by its leader. The terminal is then in line mode (`icanon`), which they
    /// turn off at their prompt; one whose line editing is off, with a background program that the files left, looks the same. Nil when it was not told:
    /// the mode, or in line mode what else is there (`hidesReaders`).
    static func readers(_ answer: Exec) -> [Reader]? {
        guard let mode = mode(answer) else { return nil }
        return mode == .line ? processes(answer) : []
    }

    /// The terminal is in line mode and the processes could not be listed: a program may be reading it, and nothing says which.
    static func hidesReaders(_ answer: Exec) -> Bool { mode(answer) == .line && processes(answer) == nil }

    /// What `inputLine` or `occupantsLine` printed: what `stty` says, and the list, nil when it could not be read.
    private static func parts(_ answer: Exec) -> (mode: String, list: String?)? {
        let parts = answer.stdout.components(separatedBy: "\nreaders\n"), unread = "\nunread\n"
        if parts.count == 2 { return (parts[0], parts[1]) }
        return parts.count == 1 && answer.stdout.hasSuffix(unread) ? (String(answer.stdout.dropLast(unread.count)), nil) : nil
    }

    /// The processes that were listed, nil when they could not be.
    private static func processes(_ answer: Exec) -> [Reader]? {
        parts(answer)?.list?.split(separator: "\n").map { row in
            let columns = row.split(separator: " ", maxSplits: 1)
            let name = columns.count == 2 ? columns[1].split(separator: "/").last.map(String.init) : nil
            return Reader(pid: String(columns[0]), name: name ?? "a program")
        }
    }

    /// The shell line that writes its stdin to `path`, in a directory it creates, replacing what was there. Nothing of `path` reaches the
    /// shell unquoted.
    static func writeLine(path: String) -> String { posix(writeScript(path: path)) }

    static func writeScript(path: String) -> String {
        let directory = (path as NSString).deletingLastPathComponent
        return "mkdir -p -- \(quote(directory)) && cat > \(quote(path))"
    }

    // MARK: Whether a role runs on a machine

    /// What is known of a placed role that this core's list does not show on its machine. The list leaves out, with no error, the
    /// terminals of a machine that did not answer within 3 s, even one that `machine.list` calls connected, so "not in the list" says
    /// nothing: only the machine's own answer does (`openspec/changes/crew-remote-hosts/design.md`, H1).
    enum Presence: Equatable, Sendable {
        /// The machine answered: no live terminal of the crew, other than those the list shows as another role's. It says that the role
        /// does not run there, not that the machine is free. Only then may the role be started in a new terminal.
        case absent
        /// The machine has a live terminal of the crew that the list does not show, the role's or another's: `hc ls` rows do not say.
        case unlisted
        case unknown(Doubt)
    }

    /// Why nothing says whether a role runs on its machine.
    enum Doubt: Equatable, Sendable {
        /// `machine.list` could not be read.
        case machinesUnreadable
        case unknownMachine
        case notConnected(state: String, why: String?)
        /// The one that is called so now is not the one the role was launched on (its core has another id, or none): it is not asked.
        case anotherMachine
        /// The one that the role was launched on has this name now (`name(of:placedOn:in:)`): it is asked once the hosts file has it.
        case renamed(String)
        /// It is connected, and it did not answer in time: it is not asked anything else.
        case unanswered
        /// It answered, with a command that failed (a machine without `hc`, for one) or something that is not a list of terminals.
        case unusable
    }

    /// A terminal as this core's list shows it, of what `presence` reads.
    struct Listed: Equatable, Sendable {
        let address: String
        let isLive: Bool
        /// Its `crew.tab`: the role it was made for.
        let tab: String?
    }

    /// The line that asks a machine's own core for the crew's terminals. It asks by crew and not by role: a machine holds one role, so
    /// another live one there counts, and an answer filtered by role would not tell of it.
    static func terminalsLine(crew: String) -> String { posix("hc --json ls --label " + quote("crew.project=\(crew)")) }

    /// The addresses of the live terminals in what `terminalsLine` printed, nil when it does not say (not an object with a `terminals`
    /// array, or a row with no address). Lines before the JSON are a shell's banner. A row counts as live unless it says it finished.
    static func liveTerminals(in output: String) -> [String]? {
        var rest = Substring(output)
        while !rest.isEmpty {
            if rest.drop(while: \.isWhitespace).first == "{",
               let object = (try? JSONSerialization.jsonObject(with: Data(rest.utf8))) as? [String: Any], let rows = object["terminals"] as? [Any] {
                var live: [String] = []
                for row in rows {
                    guard let row = row as? [String: Any], let address = row["address"] as? String, !address.isEmpty else { return nil }
                    if row["state"] as? String != "finished" { live.append(address) }
                }
                return live
            }
            guard let newline = rest.firstIndex(where: \.isNewline) else { return nil }
            rest = rest[rest.index(after: newline)...]
        }
        return nil
    }

    /// Why `machine` cannot be asked, nil when it is connected.
    static func doubt(about machine: String, in machines: [Machine]?) -> Doubt? {
        guard let machines else { return .machinesUnreadable }
        guard let known = machines.first(where: { $0.name == machine }) else { return .unknownMachine }
        return known.isConnected ? nil : .notConnected(state: known.state, why: known.why)
    }

    /// Whether the machine that `placement`'s name stands for now is not the one its role was launched on, by the id of its core. False when no
    /// id was noted, or nothing is known of the machine (`doubt` says that).
    static func isAnother(_ machine: String, than placement: CrewHosts.Placement, in machines: [Machine]?) -> Bool {
        guard let core = placement.core, let known = machines?.first(where: { $0.name == machine }) else { return false }
        return known.id != core
    }

    /// What the machine that `placement`'s role was launched on is called now. **A machine is the id of its core, and its name is only a label**: the one
    /// with that id, whatever it is called. Without a noted id only the name says it. Nil when core lists no such machine: it was removed, its name
    /// leads to another one, or the list could not be read.
    static func name(of placement: CrewHosts.Placement, placedOn machine: String, in machines: [Machine]?) -> String? {
        guard let core = placement.core else { return machines?.first { $0.name == machine }?.name }
        let same = (machines ?? []).filter { $0.id == core }
        // Core can list one machine twice.
        return (same.first { $0.name == machine } ?? same.first(where: \.isConnected) ?? same.first)?.name
    }

    /// The name that the machine of `placement` has now, when it is not the one it was placed by.
    static func newName(of placement: CrewHosts.Placement, placedOn machine: String, in machines: [Machine]?) -> String? {
        name(of: placement, placedOn: machine, in: machines).flatMap { $0 == machine ? nil : $0 }
    }

    /// What a person does about it: no move, only the name is corrected (`CrewPlacementChange.save`).
    static func renamedAdvice(_ role: String, now: String) -> String { "place \(role) on \(now), in the same folder, to go on with it" }

    /// What the answer of `machine` to `terminalsLine` makes of `role` (nil: it could not be asked). A row with a `/` is a terminal of
    /// another machine that this one mirrors. A row that `listed` shows live as another role's is known, and is not this role.
    static func presence(of role: String, on machine: String, answer: Exec?, listed: [Listed]) -> Presence {
        guard let answer, !answer.timedOut else { return .unknown(.unanswered) }
        guard answer.succeeded, let live = liveTerminals(in: answer.stdout) else { return .unknown(.unusable) }
        let others = Set(listed.compactMap { terminal -> String? in
            guard terminal.isLive, let tab = terminal.tab, !tab.isEmpty, tab != role else { return nil }
            return terminal.address
        })
        return live.contains { !$0.contains("/") && !others.contains("\(machine)/\($0)") } ? .unlisted : .absent
    }

    /// What the probe's output says; nil when it does not say all three (a banner or an error is not an answer:
    /// the plan then cannot tell and does not start the role).
    static func probe(from output: String) -> Probe? {
        var hc: Bool?, claude: Bool?
        var root: String??
        for line in output.split(whereSeparator: \.isNewline).map(String.init) {
            switch line {
            case "hc=1": hc = true
            case "hc=0": hc = false
            case "claude=1": claude = true
            case "claude=0": claude = false
            case "root-missing": root = .some(nil)
            default:
                if line.hasPrefix("root=") { root = .some(String(line.dropFirst(5))) }
            }
        }
        guard let hc, let claude, let root else { return nil }
        return Probe(hc: hc, physicalRoot: root, claude: claude)
    }
}
