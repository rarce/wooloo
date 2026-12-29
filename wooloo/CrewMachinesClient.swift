import Foundation

/// The calls of `CrewMachines` on a core connection. Blocking: call them inside `BlockingWork`.
extension CrewMachines {
    /// `machine.list`: the machines this core knows and whether each is connected.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func list(on connection: CoreConnection, timeout: TimeInterval = 10) throws -> [Machine] {
        try connection.call("machine.list", [:], as: MachineList.self, timeout: timeout).machines
    }

    /// `server.status`'s version: the hub's core.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func hubVersion(on connection: CoreConnection) throws -> String {
        try connection.call("server.status", [:], as: Status.self).version
    }

    /// `machine.exec on:<machine>`: runs `line` through the machine's shell, in its home directory, and waits for it. Nil is the core's own machine.
    /// The answer of a machine that hangs is waited for `limit` seconds, 10 more than the line has by default.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func exec(on connection: CoreConnection, machine: String?, line: String, timeout: TimeInterval = 20, limit: TimeInterval? = nil) throws -> Exec {
        var parameters: [String: Any] = ["line": line, "timeout": timeout]
        if let machine { parameters["on"] = machine }
        let reply = try connection.call("machine.exec", parameters,
                                        as: ExecReply.self, timeout: limit ?? timeout + 10)
        return reply.exec
    }

    /// Writes `text` to `path` on `machine` (creating its directory), through the shell of `machine.exec` with the text as stdin.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func write(on connection: CoreConnection, machine: String, path: String, text: String) throws -> Exec {
        let reply = try connection.call("machine.exec", ["on": machine, "line": writeLine(path: path), "timeout": 20.0,
                                                         "input": Data(text.utf8).base64EncodedString()],
                                        as: ExecReply.self, timeout: 30)
        return reply.exec
    }

    /// Whether the role of `placement` runs on `machine`, for a role that `listed` (the terminals this core lists) does not show there.
    /// `machines` is what `machine.list` said, nil when it could not be read. A machine that is not connected is not asked.
    /// With `limit`, one that has not answered in that many seconds is `unanswered`.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func presence(of placement: CrewHosts.Placement, crew: String, on machine: String, machines: [Machine]?, listed: [Listed], limit: TimeInterval? = nil,
                         connection: CoreConnection) -> Presence {
        if let now = newName(of: placement, placedOn: machine, in: machines) { return .unknown(.renamed(now)) }
        if let doubt = doubt(about: machine, in: machines) { return .unknown(doubt) }
        if isAnother(machine, than: placement, in: machines) { return .unknown(.anotherMachine) }
        return presence(of: placement.role, on: machine,
                        answer: try? exec(on: connection, machine: machine, line: terminalsLine(crew: crew), timeout: min(10, limit ?? 10), limit: limit),
                        listed: listed)
    }

    /// The same for several placements, each on a machine of its own, all asked at once: they have until `deadline` (`systemUptime`) in all.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func presences(of placed: [(machine: String, placement: CrewHosts.Placement)], crew: String, machines: [Machine]?, listed: [Listed],
                          deadline: TimeInterval, connection: CoreConnection) -> [String: Presence] {
        let answers = Answers(), group = DispatchGroup()
        for (machine, placement) in placed {
            group.enter()
            // A thread for each, as `BlockingWork` has: a machine that hangs must not hold another's answer.
            Thread {
                let left = max(0.1, deadline - ProcessInfo.processInfo.systemUptime)
                answers.set(machine, presence(of: placement, crew: crew, on: machine, machines: machines, listed: listed, limit: left, connection: connection))
                group.leave()
            }.start()
        }
        group.wait()
        return answers.all
    }

    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [String: Presence] = [:]
        func set(_ machine: String, _ presence: Presence) { lock.withLock { held[machine] = presence } }
        var all: [String: Presence] { lock.withLock { held } }
    }

    /// The version of the machine's `claude`; nil when it can't be told.
    static func claudeVersion(on connection: CoreConnection, machine: String) -> String? {
        guard let answer = try? exec(on: connection, machine: machine, line: claudeVersionLine, timeout: 10), answer.succeeded else { return nil }
        return answer.stdout.split(whereSeparator: \.isNewline).first.map(String.init)
    }

    /// Asks `machine` about `root`: nil when the answer cannot be told (it did not run, or printed something else).
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func probe(on connection: CoreConnection, machine: String, root: String) throws -> Probe? {
        let result = try exec(on: connection, machine: machine, line: probeLine(root: root))
        guard result.succeeded else { return nil }
        return probe(from: result.stdout)
    }
}
