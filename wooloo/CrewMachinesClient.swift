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
        if let doubt = doubt(about: machine, in: machines) { return .unknown(doubt) }
        if isAnother(machine, than: placement, in: machines) { return .unknown(.anotherMachine) }
        return presence(of: placement.role, on: machine,
                        answer: try? exec(on: connection, machine: machine, line: terminalsLine(crew: crew), timeout: min(10, limit ?? 10), limit: limit),
                        listed: listed)
    }

    /// Asks `machine` about `root`: nil when the answer cannot be told (it did not run, or printed something else).
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func probe(on connection: CoreConnection, machine: String, root: String) throws -> Probe? {
        let result = try exec(on: connection, machine: machine, line: probeLine(root: root))
        guard result.succeeded else { return nil }
        return probe(from: result.stdout)
    }
}
