import Foundation

/// What a crew asks herdr-core about the machines it knows (`docs/crew-remote-hosts.md` §8, tasks 2.1–2.2):
/// the machines `machine.list` shows, what `machine.exec` answers, and the one shell line that asks a machine
/// whether a role can run there. Pure: nothing here talks to a core (`CrewMachinesClient` does).
enum CrewMachines {
    /// One entry of `machine.list`, of what the plan reads. Core's other fields are ignored.
    struct Machine: Decodable, Equatable, Sendable {
        let name: String
        /// `connecting`, `connected`, `needs_login`, `needs_update`, `unreachable`, `blocked` or `inbound_only`.
        let state: String
        /// The machine's `hc` version when last seen; absent or empty is "cannot tell".
        let version: String?
        /// Why it is not connected, when core says.
        let why: String?

        init(name: String, state: String, version: String? = nil, why: String? = nil) {
            self.name = name
            self.state = state
            self.version = version
            self.why = why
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

    /// The shell script that asks about a role's place, with `root` quoted. It prints one `key=value` line for each fact
    /// and always exits zero, so that a missing program is an answer and not a failure to ask.
    static func probeScript(root: String) -> String {
        let quoted = quote(root)
        return "if hc --version >/dev/null 2>&1; then echo hc=1; else echo hc=0; fi; "
            + "if command -v claude >/dev/null 2>&1; then echo claude=1; else echo claude=0; fi; "
            + "if p=$(cd -- \(quoted) 2>/dev/null && pwd -P); then echo \"root=$p\"; else echo root-missing; fi; exit 0"
    }

    /// The line that asks what core's `foreground` cannot tell of the terminal whose shell is `shell`: its mode, and which other processes of the
    /// shell's group may read it. One `-o` for each column: the `ps` of a Mac takes what follows a `=` as the column's title, commas included.
    /// One whose input is known to be elsewhere is left out: a shell without job control gives its background programs `/dev/null`.
    static func inputLine(shell: Int64) -> String {
        posix("t=$(ps -o tty= -p \(shell) | tr -d ' ') && [ -n \"$t\" ] && stty -a < \"/dev/$t\" && echo readers && "
            + "ps -ax -o pid= -o pgid= -o stat= | while read -r p g s; do "
            + "[ \"$g\" = \(shell) ] && [ \"$p\" != \(shell) ] || continue; case $s in Z*) continue;; esac; "
            + "if [ -d /proc/self ]; then i=$(readlink \"/proc/$p/fd/0\" 2>/dev/null); "
            + "else i=$(PATH=$PATH:/usr/sbin lsof -nPw -a -p \"$p\" -d 0 -F n 2>/dev/null </dev/null | sed -n 's/^n//p'); fi; "
            + "case $i in ''|/dev/tty|\"/dev/$t\") echo \"$p\";; esac; done")
    }

    /// Whether a program that is not the shell reads that terminal while core says that the shell is in front. Bash and fish run what is in their
    /// startup files in their own process group, and core names a group by its leader. The terminal is then in line mode (`icanon`), which they
    /// turn off at their prompt. Nil when it was not told.
    static func programReads(_ answer: Exec) -> Bool? {
        let parts = answer.stdout.components(separatedBy: "\nreaders\n")
        guard answer.succeeded, parts.count == 2 else { return nil }
        let mode = parts[0].split { " ;\n\t".contains($0) }
        guard mode.contains("icanon") else { return mode.contains("-icanon") ? false : nil }
        return !parts[1].isEmpty
    }

    /// The shell line that writes its stdin to `path`, in a directory it creates, replacing what was there. Nothing of `path` reaches the
    /// shell unquoted.
    static func writeLine(path: String) -> String { posix(writeScript(path: path)) }

    static func writeScript(path: String) -> String {
        let directory = (path as NSString).deletingLastPathComponent
        return "mkdir -p -- \(quote(directory)) && cat > \(quote(path))"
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
