import Foundation
@testable import wooloo

/// An in-memory herdr-core. Each `connect()` is one client connection: it answers `hello` in
/// plain mode, then framed JSON-RPC calls, and can push events on its subscription channel.
/// Connections share the core's terminals, screens and the record of calls.
final class FakeCore: @unchecked Sendable {
    struct Call { let method: String; let params: [String: Any] }

    let lock = NSLock()
    var version = "0.1.21"
    /// The core id `hello` reports.
    var coreID = "0123456789abcdef"
    /// What `hello` advertises; without `resize_notifications`, observers get no RESIZE frames.
    var features = ["framed", "automatic_input", "resize_notifications"]
    var methods: [String] = Array(CoreProtocol.requiredMethods) + ["hello", "rpc.discover"]
    var terminals: [CoreTerminal] = []
    var screens: [String: String] = [:]
    var attachOutput = Data()
    /// Additional DATA frames delivered with the attach reply, preserving wire boundaries.
    var attachOutputChunks: [Data] = []
    var initialPaintLimit: Int?
    var droppedPaintBytes = 0
    var initialPaint: Data?
    var initialPaintForAttach: (([String: Any]) -> Data?)?
    /// How long each write to the core takes.
    var writeDelay: TimeInterval = 0
    var greeting: [String] = []
    var handshakeFrames: [CoreFrame] = []
    /// Answers to calls by method; a nil answer is a JSON-RPC error.
    var overrides: [String: ([String: Any]) -> Any?] = [:]
    /// A `terminal.attach` asking for more history than this is refused, as a core with a limit would (#483).
    var refusesHistoryAbove: Int?
    /// Terminals whose `terminal.attach` is refused.
    var refusedAttaches: Set<String> = []
    /// The size another viewer gave a terminal: an attach that says `resumed` leaves it, and any other active one takes it back.
    var sizeByAnotherViewer: [String: (cols: Int, rows: Int)] = [:]
    var calls: [Call] = []
    var trace: [String] = []
    /// Methods whose replies wait for `FakeCoreServer.releaseReplies()`, as from a slow core.
    var heldReplies: Set<String> = []
    var holdReplyIf: ((Call) -> Bool)?
    /// Like `holdReplyIf`, for a reply on one connection only. Called under the core's lock.
    var holdReplyOnIf: ((FakeCoreServer, Call) -> Bool)?
    /// Calls that are carried out, but whose reply is over the limit of a frame (`CoreFrame.maximumPayload`): the client ends the connection.
    var repliesTooLarge: ((Call) -> Bool)?
    /// Facts `CoreTerminal` does not model, by address, merged into `terminal.get` and
    /// `terminal.list` answers: `pid`, `foreground` (`pid`, `argv`, `cwd`), `status`, `status_ms`.
    var facts: [String: [String: Any]] = [:]
    /// With `tracksShells`, `terminal.run` gives each new terminal a shell in front (its
    /// foreground pid equals its pid), as agents' launchers expect. Off, `terminal.run` answers as
    /// it always has.
    var tracksShells = false
    /// What `terminal.send` typed, by address, in order.
    var sent: [String: [String]] = [:]
    /// Typing a line whose program is in this set at a shell in front simulates that agent: it
    /// comes to the foreground and reports `agentReadyState` with the app it reports, and
    /// `status_ms` advances. Programs map to their OSC 7501 app.
    var agentApps = ["claude": "claude-code"]
    var agentReadyState = "idle"
    /// Child records the simulated agent reports besides its root (core 0.1.23 and later list them).
    var agentReadyRecords: [String: Any]?
    /// `claude --resume <id>` of these ids exits at once: its shell stays in front.
    var lostConversations: Set<String> = []
    /// Typing `/exit` at an agent in front does nothing: a Claude that does not exit.
    var ignoresExit = false
    /// `exec` typed at a shell changes nothing.
    var ignoresExec = false
    /// What is in front once an `exec`ed shell has read its startup files (one that ends in `exec fish`); nil for the shell itself.
    var startupExec: [String]?
    /// How long an `exec`ed shell takes to read its startup files: what is typed meanwhile is read after them.
    var shellStartup: TimeInterval = 0
    /// The same for the shell of each new terminal (`terminal.run`), whose mode the fake then tells: in line mode until it is at its prompt.
    var newShellStartup: TimeInterval = 0
    /// Other processes on a terminal, by address, that `CrewMachines.occupantsLine` lists ("1201 vim"), whatever is in front.
    var occupants: [String: [String]] = [:]
    /// What was typed before the shell was at its prompt.
    var typedAhead: [String] = []
    /// What the shell of each new terminal does before its prompt, in order; then it reads what was typed ahead. The fake tells its mode.
    enum StartupPhase { case computes(TimeInterval), runs(TimeInterval), asksForKey }
    var startupPhases: [StartupPhase] = []
    private var phases: [String: (left: [StartupPhase], since: Date, shell: [String: Any])] = [:]
    /// What answered a shell that asks for a key: the first character of what was typed, by the person (`pressKey`) or by wooloo.
    var keysTyped: [String] = []
    /// A program that the startup files of an `exec`ed shell run in front for `shellStartup`, such as one that asks for a passphrase.
    var startupProgram: [String]?
    /// The shell runs it in its own process group, as bash and fish do: core says that the shell is in front, and only the terminal's mode and
    /// its processes tell.
    var startupProgramIsHidden = false
    /// The machine's `ps` can't list its processes, though the terminal's mode is told.
    var processListFails = false
    /// What was typed while such a program was in front, which it reads as its answer.
    var typedAtPrograms: [String] = []
    /// By address: when such a program ends, and the shell that is in front then.
    private var programs: [String: (until: Date, shell: [String: Any])] = [:]
    /// Shells that take `-l` only alone, as tcsh does: one started with more ends, and its terminal with it.
    var shellRefusesMoreThanLogin = false
    /// By address: the crew instance in the environment of the shell in front, when it was `exec`ed with one.
    var shellInstances: [String: String] = [:]
    /// By address: lines typed before the shell reads, and when it does.
    var unread: [String: (until: Date, lines: [String])] = [:]
    /// Called, under the core's lock, once `/exit` has ended an agent.
    var afterExit: (() -> Void)?
    /// Called, under the core's lock, after each `terminal.get` is answered, with the address.
    var afterGet: ((String) -> Void)?
    /// `terminal.list` leaves out what `terminal.get` adds (the foreground and its argv).
    var listOmitsFacts = false
    /// A `terminal.send` is held before it types, as herdr-core does behind a person's unsent draft, until
    /// the client cancels it (`$/cancelRequest`) or the connection closes (then nothing is typed).
    var holdsSends = false
    enum Cancellation {
        /// Core does not answer a cancel.
        case ignored
        /// The send had not typed: core replies with the error `cancelled`.
        case cancelsTheSend
        /// The send was already being typed: it finishes and replies as usual.
        case letsTheSendFinish
    }
    var cancellation = Cancellation.cancelsTheSend
    /// `terminal.send` to these addresses is refused with the error kind named: nothing is typed.
    var refusedSends: [String: String] = [:]
    /// The message of every error, which for a call about a terminal on a machine may be the machine's own words.
    var errorMessage: String?
    /// Events go on after the client closed their channel, as the ones already on their way do.
    var eventsOutliveTheirClose = false
    /// What `terminal.get` answers instead of the terminal's own facts, by the address asked for: the list keeps showing those.
    var factsInGet: [String: [String: Any]] = [:]
    private var statusClock: UInt64 = 0
    /// Documents by name: the value (nil when deleted or never written) and its version.
    var documents: [String: (value: Any?, version: Int)] = [:]
    /// What `machine.list` says (`MachineView`: at least `name`, `state` and `version`). A machine without an `id` is given `core-of-<name>`, and
    /// one whose `id` is null has none.
    var machines: [[String: Any]] = []
    /// What `machine.exec` answers for its params: the exit code and the output (the fake never runs a shell).
    var machineExec: (([String: Any]) -> (code: Int, stdout: String, stderr: String))?
    /// The `foreground.cwd` a terminal started `on` a machine reports, by machine: the process's physical directory,
    /// which is the run's `cwd` unless a link was written there.
    var reportedCwd: [String: String] = [:]
    /// Machines whose line is down: as core 0.1.23 does, `machine.list` says so, `terminal.list` leaves their terminals out with no
    /// error, and neither `terminal.get` nor `machine.exec` reaches them.
    var unreachableMachines: Set<String> = []
    /// Machines that `machine.list` calls connected and whose terminals `terminal.list` leaves out with no error, as core 0.1.23 does with
    /// one that did not answer within 3 s. `machine.exec` still answers for them (`terminalsAnswer` replaces the answer).
    var slowMachines: Set<String> = []
    /// Machines whose line drops after `terminal.list` showed their terminals: `terminal.get` cannot read them.
    var lostMachines: Set<String> = []
    /// What a machine says to `hc --json ls`, by machine; without an entry it lists its own live terminals with the labels asked for.
    var terminalsAnswer: [String: (code: Int, stdout: String, stderr: String)] = [:]
    private(set) var connections: [FakeCoreServer] = []

    // MARK: Records that outlive a kill (herdr-core's `kept`/`finished`, phase 2b)

    /// With it, `terminal.kill` leaves the terminal as a finished record, `terminal.rm` removes it (refused while it is live) and
    /// `terminal.list` shows finished ones only to `all: true`, as herdr-core does; and ids are given in order and never again
    /// (`Registry::create`: `next_id` only grows), where without it a new terminal is `t<count + 1>` as before.
    var keepsFinished = false
    var nextTerminalID = 1
    /// Called, under the lock, as each request is taken, before it is answered: a test changes the world between two steps of a start.
    var onCall: ((String, [String: Any]) -> Void)?
    /// A core whose `terminal.kill` ends the terminal but answers only with its address, not its record.
    var killAnswersWithoutTheRecord = false
    /// `terminal.get` of these addresses fails (a read that does not answer), whatever the terminal is.
    var failingGets: Set<String> = []
    /// `terminal.get` of these addresses is never answered: their machine hangs.
    var silentGets: Set<String> = []
    /// Takes the next id, counting the terminals the core already holds as before. Called under the lock.
    fileprivate func takeTerminalID() -> Int {
        nextTerminalID = max(nextTerminalID, terminals.count + 1)
        defer { nextTerminalID += 1 }
        return nextTerminalID
    }

    func connect() -> FakeCoreServer {
        let server = FakeCoreServer(core: self)
        lock.withLock { connections.append(server) }
        return server
    }

    func callsTo(_ method: String) -> [Call] { lock.withLock { calls.filter { $0.method == method } } }

    /// The terminal as the core answers `terminal.get`: its encoded record with `facts` merged.
    /// Called under the lock.
    fileprivate func raw(_ terminal: CoreTerminal) throws -> [String: Any] {
        var value = try JSONSerialization.jsonObject(with: JSONEncoder().encode(terminal)) as? [String: Any] ?? [:]
        for (key, fact) in facts[terminal.address] ?? [:] { value[key] = fact }
        return value
    }

    /// Records `text` typed into `address` and, at a shell in front, simulates an agent the
    /// line starts. Called under the lock.
    func type(_ text: String, into address: String) {
        sent[address, default: []].append(text)
        read(address)
        if case .asksForKey? = phases[address]?.left.first { pressKey(String(text.prefix(1)), in: address); return }
        if programs[address] != nil { typedAtPrograms.append(text); return }
        if unread[address] != nil { typedAhead.append(text) }
        if unread[address] != nil { unread[address]?.lines.append(text) } else { run(text, in: address) }
    }

    /// Answers what the shell of `address` asks, if it asks something. Called under the lock.
    func pressKey(_ key: String, in address: String) {
        guard var phase = phases[address], case .asksForKey? = phase.left.first else { return }
        keysTyped.append(key)
        phase.left.removeFirst()
        phase.since = Date()
        phases[address] = phase
        read(address)
    }

    /// Moves the shell of `address` through its startup files: what is in front changes with it, and past them it reads what was typed.
    private func advance(_ address: String) {
        guard var phase = phases[address] else { return }
        loop: while let first = phase.left.first {
            switch first {
            case .computes(let time), .runs(let time):
                let end = phase.since.addingTimeInterval(time)
                guard end <= Date() else { break loop }
                (phase.since, phase.left) = (end, Array(phase.left.dropFirst()))
            case .asksForKey: break loop
            }
        }
        var front = phase.shell
        if case .runs? = phase.left.first { front = ["pid": (phase.shell["pid"] as? Int ?? 0) + 7, "argv": ["sleep", "1"], "cwd": phase.shell["cwd"] ?? NSNull()] }
        facts[address]?["foreground"] = front
        phases[address] = phase.left.isEmpty ? nil : phase
        if phase.left.isEmpty { unread[address]?.until = .distantPast }
    }

    /// What `CrewMachines.inputLine` prints of a terminal whose shell runs such a program, or is at its prompt with a background one left.
    fileprivate func inputAnswer(_ params: [String: Any]) -> (code: Int, stdout: String, stderr: String)? {
        guard let line = params["line"] as? String, let machine = params["on"] as? String? else { return nil }
        for (address, fact) in facts {
            guard let pid = fact["pid"] as? Int, line == CrewMachines.occupantsLine(shell: Int64(pid)),
                  machine.map({ address.hasPrefix($0 + "/") }) ?? !address.contains("/") else { continue }
            read(address)
            var mode = unread[address] == nil ? "-icanon -echo" : "icanon -echo"
            if case .asksForKey? = phases[address]?.left.first { mode = "-icanon echo" }
            return (0, "speed 38400 baud;\nisig \(mode)\nreaders\n" + (occupants[address] ?? []).map { $0 + "\n" }.joined(), "")
        }
        guard startupProgramIsHidden || newShellStartup > 0 || !startupPhases.isEmpty else { return nil }
        for (address, fact) in facts {
            guard let pid = fact["pid"] as? Int, line == CrewMachines.inputLine(shell: Int64(pid)),
                  machine.map({ address.hasPrefix($0 + "/") }) ?? !address.contains("/") else { continue }
            read(address)
            if case .asksForKey? = phases[address]?.left.first { return (0, "speed 38400 baud;\nisig -icanon echo\nreaders\n", "") }
            if processListFails, startupProgramIsHidden {
                return (0, "speed 38400 baud;\nisig \(programs[address] == nil ? "-" : "")icanon -echo\nunread\n", "")
            }
            guard startupProgramIsHidden else { return (0, "speed 38400 baud;\nisig \(unread[address] == nil ? "-" : "")icanon -echo\nreaders\n", "") }
            return (0, "speed 38400 baud;\nisig \(programs[address] == nil ? "-" : "")icanon -echo\nreaders\n\(pid + 1) sleep\n\(pid + 2) /usr/bin/\(startupProgram?.first ?? "")\n", "")
        }
        return nil
    }

    /// The shell of `address` reads what was typed while it started, once it is past its startup files.
    fileprivate func read(_ address: String) {
        advance(address)
        if let program = programs[address], program.until <= Date() {
            programs[address] = nil
            facts[address]?["foreground"] = program.shell
        }
        guard let waiting = unread[address], waiting.until <= Date() else { return }
        unread[address] = nil
        for line in waiting.lines { run(line, in: address) }
    }

    /// A new terminal's shell starts to read its startup files, or a program that they run (`startupProgram`) is in front of it.
    fileprivate func startNewShell(_ address: String) {
        if !startupPhases.isEmpty, let shell = facts[address]?["foreground"] as? [String: Any] {
            phases[address] = (startupPhases, Date(), shell)
            unread[address] = (.distantFuture, [])
            advance(address)
            return
        }
        let until = Date().addingTimeInterval(newShellStartup)
        if startupProgram != nil, let shell = facts[address]?["foreground"] as? [String: Any] { programs[address] = (until, shell) } else { unread[address] = (until, []) }
    }

    private func run(_ text: String, in address: String) {
        var fact = facts[address] ?? [:]
        let pid = fact["pid"] as? Int
        let foreground = fact["foreground"] as? [String: Any]
        // `/exit` ends the agent in front: the shell is in front again and the status is gone.
        if text == "/exit" {
            if let pid, let front = foreground?["pid"] as? Int, front != pid, !ignoresExit {
                fact["foreground"] = ["pid": pid, "argv": ["/bin/zsh", "-l"], "cwd": foreground?["cwd"] ?? NSNull()]
                fact["status"] = nil
                fact["records"] = nil
                statusClock += 1
                fact["status_ms"] = statusClock
                facts[address] = fact
                afterExit?()
            }
            return
        }
        guard let pid, foreground?["pid"] as? Int == pid else { return }
        let words = Self.shellWords(text)
        // `exec` of another shell keeps the pid; the record's `argv` stays what core started.
        if words.first == "exec" {
            if ignoresExec { return }
            if shellRefusesMoreThanLogin, words.last != "-l", words.last?.hasSuffix("\" -l") != true {
                if let index = terminals.firstIndex(where: { $0.address == address }) { terminals.remove(at: index) }
                facts[address] = nil
                return
            }
            let shell = words.contains("/bin/sh") ? ["/bin/bash", "-l"] : Array(words.drop { $0 != "CREW_HOST=herdr-core" }.dropFirst())
            fact["foreground"] = ["pid": pid, "argv": startupExec ?? shell, "cwd": foreground?["cwd"] ?? NSNull()]
            if let startupProgram, let shell = fact["foreground"] as? [String: Any] {
                programs[address] = (Date().addingTimeInterval(shellStartup), shell)
                if !startupProgramIsHidden { fact["foreground"] = ["pid": pid + 1, "argv": startupProgram, "cwd": foreground?["cwd"] ?? NSNull()] }
            }
            facts[address] = fact
            shellInstances[address] = words.first { $0.hasPrefix("WOOLOO_CREW_INSTANCE=") }.map { String($0.dropFirst(21)) }
            if shellStartup > 0, startupProgram == nil { unread[address] = (Date().addingTimeInterval(shellStartup), []) }
            return
        }
        // The launcher's check of the shell: it labels the terminal with the shell's pid when the shell has the instance.
        if words.contains(where: { $0.contains("crew.shell=") }), let instance = words.last {
            let answer = shellInstances[address] == instance ? String(pid) : "none"
            if let index = terminals.firstIndex(where: { $0.address == address }) { relabel(index, ["crew.shell": answer]) }
            return
        }
        guard let program = words.first.map({ ($0 as NSString).lastPathComponent }), let app = agentApps[program] else { return }
        if let index = words.firstIndex(of: "--resume"), index + 1 < words.count,
           lostConversations.contains(words[index + 1]) { return }
        statusClock += 1
        fact["foreground"] = ["pid": pid + 1, "argv": words, "cwd": foreground?["cwd"] ?? NSNull()]
        fact["status"] = ["app": app, "state": agentReadyState]
        fact["records"] = agentReadyRecords
        fact["status_ms"] = statusClock
        facts[address] = fact
    }

    func relabel(_ index: Int, _ labels: [String: String]) {
        let old = terminals[index]
        var merged = old.labels
        for (key, value) in labels { merged[key] = value.isEmpty ? nil : value }
        terminals[index] = CoreTerminal(address: old.address, argv: old.argv, cols: old.cols, rows: old.rows, cwd: old.cwd, labels: merged,
                                        name: old.name, state: old.state, status: old.status, title: old.title, turn: old.turn)
    }

    /// Splits a line as a POSIX shell splits words: single and double quotes and backslashes.
    static func shellWords(_ line: String) -> [String] {
        var words: [String] = [], word = "", inWord = false
        var quote: Character?, escaped = false
        for character in line {
            if escaped { word.append(character); escaped = false; inWord = true; continue }
            switch (quote, character) {
            case (nil, "\\"), ("\"", "\\"): escaped = true
            case (nil, "'"), (nil, "\""): quote = character; inWord = true
            case ("'", "'"), ("\"", "\""): quote = nil
            case (nil, " "), (nil, "\t"), (nil, "\n"):
                if inWord { words.append(word); word = ""; inWord = false }
            default: word.append(character); inWord = true
            }
        }
        if inWord { words.append(word) }
        return words
    }

    /// The terminals `terminal.list` shows. Called under the lock.
    fileprivate func listed(all: Bool) -> [CoreTerminal] {
        terminals.filter { terminal in
            let machine = terminal.address.firstIndex(of: "/").map { String(terminal.address[..<$0]) }
            return !(machine.map { unreachableMachines.contains($0) || slowMachines.contains($0) } ?? false)
                && (!keepsFinished || all || terminal.state == "live")
        }
    }

    /// What `machine`'s own core prints for `hc --json ls [--label k=v]…` in `line`, nil for another line: its addresses have no
    /// machine and its rows no labels. Called under the lock.
    fileprivate func terminalsSaid(by machine: String, to line: String) -> (code: Int, stdout: String, stderr: String)? {
        let outer = Self.shellWords(line)
        let words = outer.first == "/bin/sh" && outer.count == 3 ? Self.shellWords(outer[2]) : outer
        guard words.prefix(3) == ["hc", "--json", "ls"] else { return nil }
        if let answer = terminalsAnswer[machine] { return answer }
        let asked = words.indices.filter { words[$0] == "--label" && $0 + 1 < words.count }.map { words[$0 + 1] }
        let rows = terminals.filter { terminal in
            terminal.address.hasPrefix(machine + "/") && terminal.state == "live"
                && asked.allSatisfy { pair in terminal.labels.contains { "\($0.key)=\($0.value)" == pair } }
        }.map { "{\"address\":\"\($0.address.dropFirst(machine.count + 1))\",\"state\":\"live\"}" }
        return (0, "{\"hidden_finished\":0,\"terminals\":[" + rows.joined(separator: ",") + "]}\n", "")
    }

    func update(_ change: (FakeCore) -> Void) { lock.withLock { change(self) } }
}

final class FakeCoreServer: CoreTransport, @unchecked Sendable {
    let core: FakeCore
    init(core: FakeCore) {
        self.core = core
        // A remote script prints its greeting and banner before the protocol starts.
        for text in core.greeting { outgoing.append(Data((text + "\n").utf8)) }
    }

    private var lock: NSLock { core.lock }
    private let available = DispatchSemaphore(value: 0)
    private var outgoing = Data()
    private var incoming = Data()
    private var framed = false
    private var closed = false
    private var decoder = CoreFrameDecoder()
    private(set) var streamFrames: [CoreFrame] = []
    private(set) var credits: [UInt32: Int] = [:]
    /// Every CREDIT frame received, in order.
    private(set) var creditFrames: [(channel: UInt32, bytes: Int)] = []
    /// The most each `read` returns. A real core's output comes about one frame at a time; nil returns all there is.
    var readLimit: Int?
    /// Holds a stream's output back beyond what it was credited, as a real core does from the 256 KiB it starts with.
    var enforcesWindow = false
    private var windows: [UInt32: Int] = [:]
    private var backlog: [UInt32: [Data]] = [:]
    /// Given to the next stream opened instead of a new number, as a core does with one that is free again.
    var recycledChannel: UInt32?
    private var nextChannel: UInt32 = 1
    private(set) var eventsChannel: UInt32?
    private var eventsChannels: Set<UInt32> = []
    private var seq: UInt64 = 0
    var holdsEvents = false
    private var withheldEvents: [Data] = []

    func releaseEvents() {
        lock.withLock {
            holdsEvents = false
            for frame in withheldEvents { enqueue(frame) }
            withheldEvents = []
        }
    }

    // MARK: CoreTransport

    func read() throws -> Data {
        while true {
            let data = lock.withLock { () -> Data? in
                if !outgoing.isEmpty {
                    let taken = Data(outgoing.prefix(readLimit ?? outgoing.count))
                    outgoing = Data(outgoing.dropFirst(taken.count))
                    return taken
                }
                return closed ? Data() : nil
            }
            if let data { return data }
            available.wait()
        }
    }

    func write(_ data: Data) throws {
        // Outside the lock: a slow line holds up its writer, not the test that looks.
        let delay = core.lock.withLock { core.writeDelay }
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        try lock.withLock {
            guard !closed else { throw CoreProtocolError.closed }
            incoming.append(data)
            try process()
        }
    }

    /// Answers from what is queued, without waiting: a burst queued at once has no pauses, whatever the machine does.
    func hasInput(within seconds: TimeInterval) -> Bool { lock.withLock { closed || !outgoing.isEmpty } }

    var isClosed: Bool { lock.withLock { closed } }

    func close() {
        lock.withLock { closed = true }
        available.signal()
    }

    // MARK: Server side

    /// Pushes one event notification on the subscription channel.
    func emit(type: String?, terminal: String? = nil, data: [String: Any]? = nil) {
        lock.withLock { pushEvent(type: type, terminal: terminal, data: data) }
    }

    /// `emit` for a caller that already holds the core's lock.
    func pushEvent(type: String?, terminal: String?, data: [String: Any]? = nil) {
        do {
            guard !eventsChannels.isEmpty else { return }
            seq += 1
            var params: [String: Any] = ["seq": seq]
            if let type { params["type"] = type }
            if let terminal { params["terminal"] = terminal }
            if let data { params["data"] = data }
            let line = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "event", "params": params])
            for channel in eventsChannels {
                let frame = CoreFrame(channel: channel, kind: .data, payload: line + Data([0x0a])).encoded()
                if holdsEvents { withheldEvents.append(frame) } else { enqueue(frame) }
            }
        }
    }

    /// Tells an observer the terminal's size, as Core does with `resize_notifications`.
    func sendResize(cols: Int, rows: Int, on channel: UInt32) {
        lock.withLock { enqueue(CoreFrame.resize(cols: cols, rows: rows, channel: channel).encoded()) }
    }

    /// Sends a terminal's output on an attach channel.
    func send(_ data: Data, on channel: UInt32) {
        send([(channel, data)])
    }

    /// Sends output on several streams, or in several frames, with nothing read in between.
    func send(_ frames: [(channel: UInt32, data: Data)]) {
        lock.withLock {
            for frame in frames {
                if enforcesWindow {
                    backlog[frame.channel, default: []].append(frame.data)
                    sendBacklog(of: frame.channel)
                } else {
                    outgoing.append(CoreFrame(channel: frame.channel, kind: .data, payload: frame.data).encoded())
                }
            }
            available.signal()
        }
    }

    /// Sends what the stream's window allows, cutting the last frame to fit as herdr-core does.
    private func sendBacklog(of channel: UInt32) {
        var window = windows[channel] ?? 256 * 1024
        var waiting = backlog[channel] ?? [], sent = 0
        while window > 0, sent < waiting.count {
            let part = Data(waiting[sent].prefix(window))
            window -= part.count
            outgoing.append(CoreFrame(channel: channel, kind: .data, payload: part).encoded())
            if part.count < waiting[sent].count { waiting[sent] = Data(waiting[sent].dropFirst(part.count)) } else { sent += 1 }
        }
        waiting.removeFirst(sent)
        backlog[channel] = waiting
        windows[channel] = window
        available.signal()
    }

    /// Stream frames the client sent, read under the core's lock.
    func recordedFrames() -> [CoreFrame] { lock.withLock { streamFrames } }

    /// The channels `terminal.attach` handed out, in order.
    private(set) var attachChannels: [UInt32] = []

    private var withheld: [Data] = []
    /// The methods called on this connection, in order.
    private(set) var methods: [String] = []

    /// Sends the replies `FakeCore.heldReplies` kept back.
    func releaseReplies() {
        lock.withLock { for reply in withheld { enqueue(reply) }; withheld = [] }
    }

    /// Sends one of the replies that wait, by its place among them, and leaves the others.
    func releaseReply(_ index: Int) {
        lock.withLock { if withheld.indices.contains(index) { enqueue(withheld.remove(at: index)) } }
    }

    /// Ends a stream from the core's side.
    func closeChannel(_ channel: UInt32) {
        lock.withLock { enqueue(CoreFrame(channel: channel, kind: .close, payload: Data()).encoded()) }
    }

    private func enqueue(_ data: Data) {
        outgoing.append(data)
        available.signal()
    }

    private func process() throws {
        if !framed {
            guard let newline = incoming.firstIndex(of: 0x0a) else { return }
            let line = Data(incoming[incoming.startIndex..<newline])
            incoming = Data(incoming[(newline + 1)...])
            let request = try JSONSerialization.jsonObject(with: line) as? [String: Any] ?? [:]
            core.calls.append(FakeCore.Call(method: request["method"] as? String ?? "", params: request["params"] as? [String: Any] ?? [:]))
            let hello: [String: Any] = [
                "core": ["id": core.coreID, "name": "box"], "features": core.features,
                "framed": true, "generation": 1, "methods": core.methods, "version": core.version,
            ]
            enqueue(try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": request["id"] ?? 0,
                                                                "result": hello]) + Data([0x0a]))
            for frame in core.handshakeFrames { enqueue(frame.encoded()) }
            framed = true
            decoder.append(incoming)
            incoming = Data()
        } else {
            decoder.append(incoming)
            incoming = Data()
        }
        while let frame = try decoder.next() {
            if frame.channel == 0, frame.kind == .data { try answer(frame.payload) }
            else if frame.kind == .credit {
                let bytes = Int(frame.payload.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
                credits[frame.channel, default: 0] += bytes
                creditFrames.append((frame.channel, bytes))
                if enforcesWindow {
                    windows[frame.channel, default: 256 * 1024] += bytes
                    sendBacklog(of: frame.channel)
                }
            } else {
                if frame.kind == .close, !core.eventsOutliveTheirClose { eventsChannels.remove(frame.channel) }
                core.trace.append("frame:\(frame.channel):\(frame.kind)")
                streamFrames.append(frame)
            }
        }
    }

    /// The `terminal.send` calls held for a cancel, by request id.
    private var heldSends: [(id: Int, payload: Data)] = []

    private func answer(_ payload: Data, holding: Bool = true) throws {
        let request = try JSONSerialization.jsonObject(with: payload) as? [String: Any] ?? [:]
        let method = request["method"] as? String ?? ""
        let params = request["params"] as? [String: Any] ?? [:]
        core.calls.append(FakeCore.Call(method: method, params: params))
        methods.append(method)
        if method == "$/cancelRequest" {
            // A notification: it has no reply of its own.
            guard let id = params["id"] as? Int, let index = heldSends.firstIndex(where: { $0.id == id }) else { return }
            switch core.cancellation {
            case .ignored: break
            case .cancelsTheSend:
                heldSends.remove(at: index)
                let reply: [String: Any] = ["jsonrpc": "2.0", "id": id, "error": [
                    "code": -32000, "message": "send cancelled before typing", "data": ["kind": "cancelled"]]]
                enqueue(CoreFrame(channel: 0, kind: .data, payload: try JSONSerialization.data(withJSONObject: reply)).encoded())
            case .letsTheSendFinish:
                let held = heldSends.remove(at: index)
                try answer(held.payload, holding: false)
            }
            return
        }
        if method == "terminal.send", holding, core.holdsSends, let id = request["id"] as? Int {
            heldSends.append((id, payload))
            return
        }
        core.trace.append("call:\(method):\(params["history"] ?? "")")
        core.onCall?(method, params)
        if method == "terminal.get", let address = params["terminal"] as? String, core.silentGets.contains(address) { return }
        var errorKind = "refused"
        let result: Any?
        if let override = core.overrides[method] {
            result = override(params)
        } else {
            switch method {
            case "terminal.list":
                let shown = core.listed(all: params["all"] as? Bool == true)
                result = ["terminals": core.facts.isEmpty || core.listOmitsFacts ? try encoded(shown) : try shown.map(core.raw),
                          "hidden_finished": 0, "machines": []]
            case "terminal.get":
                if let address = params["terminal"] as? String, core.failingGets.contains(address) {
                    errorKind = "unavailable"
                    result = nil
                } else if let machine = (params["terminal"] as? String).flatMap({ address in address.firstIndex(of: "/").map { String(address[..<$0]) } }),
                   core.unreachableMachines.contains(machine) || core.lostMachines.contains(machine) {
                    errorKind = "unavailable"
                    result = nil
                } else if let address = params["terminal"] as? String, core.terminals.contains(where: { $0.address == address }) {
                    core.read(address)
                    let terminal = core.terminals.first { $0.address == address }!
                    let record = try core.raw(terminal)
                    result = record.merging(core.factsInGet[address] ?? [:]) { $1 }
                    core.afterGet?(terminal.address)
                } else {
                    errorKind = "not_found"
                    result = nil
                }
            case "terminal.send":
                let address = params["terminal"] as? String ?? ""
                let state = (core.facts[address]?["status"] as? [String: Any])?["state"] as? String
                if !core.terminals.contains(where: { $0.address == address && $0.state == "live" }) {
                    errorKind = "not_found"
                    result = nil
                } else if let kind = core.refusedSends[address] {
                    errorKind = kind
                    result = nil
                // `if` is `idle` or `working` (`IdleOrWorking` in the schema), whatever the status is.
                } else if let wanted = params["if"] as? String, !["idle", "working"].contains(wanted) {
                    errorKind = "invalid_params"
                    result = nil
                // herdr-core's order and kinds (`input.rs`): a blocked program first, then `if`.
                } else if state == "blocked", params["force"] as? Bool != true {
                    errorKind = "blocked"
                    result = nil
                } else if let wanted = params["if"] as? String, wanted != state {
                    errorKind = "status_mismatch"
                    result = nil
                } else {
                    core.type(params["text"] as? String ?? "", into: address)
                    result = ["terminal": address, "turn": 0]
                }
            case "events.subscribe":
                let channel = nextChannel
                if eventsChannel == nil { eventsChannel = channel }
                eventsChannels.insert(channel)
                nextChannel += 1
                // Core answers with what it has, and asks no machine: neither `unreachableMachines` nor `slowMachines` changes it.
                result = ["channel": channel, "seq": seq,
                          "terminals": core.facts.isEmpty || core.listOmitsFacts ? try encoded(core.terminals) : try core.terminals.map(core.raw)]
            case "terminal.read":
                result = ["text": core.screens[params["terminal"] as? String ?? ""] ?? "", "complete": true, "how": "screen"]
            case "terminal.run":
                // A terminal `on` a machine has that machine's address, `machine/tN`.
                let machine = params["on"] as? String
                let number = core.keepsFinished ? core.takeTerminalID() : core.terminals.count + 1
                let terminal = CoreTerminal(address: (machine.map { "\($0)/" } ?? "") + "t\(number)", argv: ["/bin/zsh"],
                                            cwd: params["cwd"] as? String ?? "/",
                                            labels: params["labels"] as? [String: String] ?? [:])
                core.terminals.append(terminal)
                let pid = 1000 * core.terminals.count
                let physical = machine.flatMap { core.reportedCwd[$0] } ?? terminal.cwd
                if core.tracksShells { core.facts[terminal.address] = ["pid": pid, "argv": params["argv"] ?? [], "foreground": ["pid": pid, "argv": ["/bin/zsh", "-l"], "cwd": physical]] }
                if core.newShellStartup > 0 || !core.startupPhases.isEmpty { core.startNewShell(terminal.address) }
                result = try encoded(terminal)
            case "machine.list":
                result = ["machines": core.machines.map { listed in
                    let machine = ["id": "core-of-\(listed["name"] ?? "")"].merging(listed) { $1 }
                    return core.unreachableMachines.contains(machine["name"] as? String ?? "")
                        ? machine.merging(["state": "unreachable", "why": "timed out"]) { $1 } : machine
                }]
            case "server.status": result = ["core": ["id": core.coreID, "name": "fake"], "version": core.version, "pid": 1, "uptime_ms": 1]
            case "machine.exec" where core.unreachableMachines.contains(params["on"] as? String ?? ""):
                errorKind = "unavailable"
                result = nil
            case "machine.exec":
                let answered = core.inputAnswer(params) ?? core.terminalsSaid(by: params["on"] as? String ?? "", to: params["line"] as? String ?? "") ?? core.machineExec?(params) ?? (code: 0, stdout: "", stderr: "")
                result = ["code": answered.code, "stdout": Data(answered.stdout.utf8).base64EncodedString(),
                          "stderr": Data(answered.stderr.utf8).base64EncodedString(), "truncated": false, "timed_out": false, "ms": 1]
            case "terminal.kill":
                if let index = core.terminals.firstIndex(where: { $0.address == params["terminal"] as? String }) {
                    // As herdr-core does, the answer is the terminal's own record, labels included.
                    let record = try core.raw(core.terminals[index])
                    if core.keepsFinished {
                        let old = core.terminals[index]
                        core.terminals[index] = CoreTerminal(address: old.address, argv: old.argv, cols: old.cols, rows: old.rows,
                                                             cwd: old.cwd, labels: old.labels, name: old.name, state: "finished",
                                                             status: nil, title: old.title, turn: old.turn)
                    } else {
                        core.terminals.remove(at: index)
                    }
                    result = core.killAnswersWithoutTheRecord ? ["address": params["terminal"] ?? ""] : record.merging(["address": params["terminal"] ?? ""]) { $1 }
                } else {
                    errorKind = "not_found"
                    result = nil
                }
            case "terminal.rm":
                if let index = core.terminals.firstIndex(where: { $0.address == params["terminal"] as? String }) {
                    if core.terminals[index].state == "live" {
                        errorKind = "live"
                        result = nil
                    } else {
                        core.terminals.remove(at: index)
                        result = ["removed": params["terminal"] ?? ""]
                    }
                } else {
                    errorKind = "not_found"
                    result = nil
                }
            case "terminal.attach" where (core.refusesHistoryAbove.map { ($0 < (params["history"] as? Int ?? 0)) } ?? false):
                result = nil
            case "terminal.attach" where core.refusedAttaches.contains(params["terminal"] as? String ?? ""):
                result = nil
            case "terminal.attach":
                let channel = recycledChannel ?? nextChannel
                if recycledChannel == nil { nextChannel += 1 }
                recycledChannel = nil
                windows[channel] = nil
                backlog[channel] = nil
                attachChannels.append(channel)
                let terminal = core.terminals.first { $0.address == params["terminal"] as? String }
                var facts = try terminal.map(encoded) as? [String: Any] ?? [:]
                if params["observe"] as? Bool != true, let address = terminal?.address {
                    if params["resumed"] as? Bool != true { core.sizeByAnotherViewer[address] = nil }
                    facts["cols"] = core.sizeByAnotherViewer[address]?.cols ?? params["cols"]
                    facts["rows"] = core.sizeByAnotherViewer[address]?.rows ?? params["rows"]
                }
                result = ["channel": channel, "terminal": facts,
                          "resize_notifications": params["resize_notifications"] as? Bool == true
                              && core.features.contains("resize_notifications"),
                          "automatic_input": true]
            case "terminal.keys": result = ["turn": 0, "status": NSNull()]
            case "doc.get":
                let document = core.documents[params["name"] as? String ?? ""]
                result = ["value": document?.value ?? NSNull(), "version": document?.version ?? 0]
            case "doc.set":
                let name = params["name"] as? String ?? ""
                let current = core.documents[name]?.version ?? 0
                guard params["version"] as? Int == current else {
                    let reply: [String: Any] = ["jsonrpc": "2.0", "id": request["id"] ?? 0,
                        "error": ["code": -32000, "message": "document \"\(name)\" is at version \(current)",
                                  "data": ["kind": "conflict"]]]
                    enqueue(CoreFrame(channel: 0, kind: .data, payload: try JSONSerialization.data(withJSONObject: reply)).encoded())
                    return
                }
                let value = params["value"].flatMap { $0 is NSNull ? nil : $0 }
                core.documents[name] = (value, current + 1)
                result = ["version": current + 1]
                for server in core.connections { server.pushEvent(type: "doc", terminal: nil) }
            case "terminal.label":
                if let address = params["terminal"] as? String, let labels = params["labels"] as? [String: String],
                   let index = core.terminals.firstIndex(where: { $0.address == address }) {
                    core.relabel(index, labels)
                }
                result = [:]
            default: result = [:]
            }
        }
        let reply: [String: Any] = result.map { ["jsonrpc": "2.0", "id": request["id"] ?? 0, "result": $0] }
            ?? ["jsonrpc": "2.0", "id": request["id"] ?? 0,
                "error": ["code": -32000, "message": core.errorMessage ?? "refused \(method)", "data": ["kind": errorKind]]]
        if result != nil, core.repliesTooLarge?(FakeCore.Call(method: method, params: params)) == true {
            closed = true
            available.signal()
            return
        }
        var frame = CoreFrame(channel: 0, kind: .data, payload: try JSONSerialization.data(withJSONObject: reply)).encoded()
        if method == "terminal.attach", let channel = (result as? [String: Any])?["channel"] as? UInt32 {
            let paint = core.initialPaintForAttach.map { $0(params) } ?? core.initialPaint
            var data = (paint ?? Data()) + core.attachOutput
            if let limit = core.initialPaintLimit, data.count > limit {
                core.droppedPaintBytes += data.count
                data = Data()
            }
            if !data.isEmpty { frame.append(CoreFrame(channel: channel, kind: .data, payload: data).encoded()) }
            for chunk in core.attachOutputChunks {
                frame.append(CoreFrame(channel: channel, kind: .data, payload: chunk).encoded())
            }
        }
        let call = FakeCore.Call(method: method, params: params)
        if core.heldReplies.contains(method) || core.holdReplyIf?(call) == true || core.holdReplyOnIf?(self, call) == true {
            withheld.append(frame)
        } else {
            enqueue(frame)
        }
    }

    private func encoded<Value: Encodable>(_ value: Value) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }
}

extension FakeCore {
    /// A first picture as herdr-core 0.1.23 draws it: the history, one line feed more than the screen has rows, which would leave
    /// a blank row above the screen, and the screen, which `screen` fills from its first row. `alternate` is a full-screen
    /// program's screen in front of it.
    static func paint(history: [String], screen: [String], rows: Int = 24, alternate: String? = nil, finished: Bool = true) -> Data {
        var text = "\u{18}\u{1b}[!p\u{1b}[?2004l\u{1b}[H\u{1b}[2J"
        if !history.isEmpty {
            text += history.joined(separator: "\r\n") + "\r" + String(repeating: "\n", count: rows + 1) + "\u{1b}[H\u{1b}[2J"
        }
        text += screen.map { $0 + "\r\n" }.joined()
        if let alternate { text += "\u{1b}[?1049h\u{1b}[H" + alternate }
        return Data((text + (finished ? "\u{1b}[?9001l" : "")).utf8)
    }

    /// The picture of a terminal that printed `lines`: those that fit above the cursor's row are on the screen, and `history`
    /// of the others come with it.
    static func paint(lines: [String], history: Int, rows: Int = 24, alternate: String? = nil, finished: Bool = true) -> Data {
        paint(history: Array(lines.dropLast(rows - 1).suffix(history)), screen: lines.suffix(rows - 1), rows: rows,
              alternate: alternate, finished: finished)
    }
}
