import Darwin
import Foundation
import os
import XCTest
@testable import wooloo

/// Real local listeners and child processes, with a fake SSH executable and no remote host.
@MainActor
final class HerdrRemoteBridgeTests: XCTestCase {
    private var root: URL!
    private let machine = HerdrMachineProfile(id: "fixture", label: "Fixture", target: "unused.test",
                                             session: "agents", enabled: true)

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/private/tmp/wooloo-bridge-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testBothRoutesPreserveBinaryBytesAndKeepBoundedDiagnosticsOffTheWire() async throws {
        let bridge = try HerdrRemoteBridge(machine: machine, sshExecutable: fakeSSH(diagnostics: true))
        defer { bridge.stop() }
        let api = try Client(path: bridge.apiPath)
        let terminal = try Client(path: bridge.clientPath)
        XCTAssertEqual(try api.read(count: 1), Data("A".utf8))
        XCTAssertEqual(try terminal.read(count: 1), Data("C".utf8))
        let payload = Data((0...255).map { UInt8($0) })
        try api.write(payload)
        XCTAssertEqual(try api.read(count: payload.count), payload, bridge.lastError ?? "No SSH diagnostics")
        try terminal.write(payload)
        XCTAssertEqual(try terminal.read(count: payload.count), payload, bridge.lastError ?? "No SSH diagnostics")
        try await waitUntil { bridge.lastError?.hasSuffix("DIAGNOSTIC-END") == true }
        let diagnostic = try XCTUnwrap(bridge.lastError)
        XCTAssertEqual(diagnostic.count, 2_000)
        XCTAssertTrue(diagnostic.hasSuffix("DIAGNOSTIC-END"))
        bridge.stop()
        XCTAssertTrue(try api.readToEOF().isEmpty, "stderr must not leak into the API stream")
        XCTAssertTrue(try terminal.readToEOF().isEmpty, "stderr must not leak into the terminal stream")
    }

    func testConcurrentRepeatedStopClosesActiveClientsAndRemovesSocketDirectory() throws {
        let bridge = try HerdrRemoteBridge(machine: machine, sshExecutable: fakeSSH(diagnostics: true))
        defer { bridge.stop() }
        let api = try Client(path: bridge.apiPath)
        let terminal = try Client(path: bridge.clientPath)
        XCTAssertEqual(try api.read(count: 1), Data("A".utf8))
        XCTAssertEqual(try terminal.read(count: 1), Data("C".utf8))
        DispatchQueue.concurrentPerform(iterations: 32) { index in
            if index.isMultiple(of: 2) { bridge.stop() }
            else { _ = bridge.lastError }
        }
        bridge.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: bridge.directory.path))
        XCTAssertTrue(try api.readToEOF().isEmpty)
        XCTAssertTrue(try terminal.readToEOF().isEmpty)
    }

    func testDeinitClosesAnActiveClientAndRemovesItsDirectory() async throws {
        var bridge: HerdrRemoteBridge? = try HerdrRemoteBridge(machine: machine, sshExecutable: fakeSSH())
        defer { bridge?.stop() }
        let isReleased = { [weak bridge] in bridge == nil }
        let directory = try XCTUnwrap(bridge?.directory)
        let client = try Client(path: XCTUnwrap(bridge?.apiPath))
        XCTAssertEqual(try client.read(count: 1), Data("A".utf8))
        bridge = nil
        try await waitUntil {
            isReleased() && !FileManager.default.fileExists(atPath: directory.path)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertTrue(try client.readToEOF().isEmpty)
    }

    func testImmediateChildExitReleasesEveryAcceptedConnection() throws {
        let bridge = try HerdrRemoteBridge(machine: machine, sshExecutable: "/usr/bin/true")
        defer { bridge.stop() }
        for path in [bridge.apiPath, bridge.clientPath, bridge.apiPath, bridge.clientPath] {
            let client = try Client(path: path)
            XCTAssertTrue(try client.readToEOF().isEmpty)
        }
    }

    func testMissingExecutableClosesEveryAcceptedConnection() throws {
        let bridge = try HerdrRemoteBridge(machine: machine, sshExecutable: root.appendingPathComponent("absent").path)
        defer { bridge.stop() }
        for path in [bridge.apiPath, bridge.clientPath, bridge.apiPath, bridge.clientPath] {
            let client = try Client(path: path)
            XCTAssertTrue(try client.readToEOF().isEmpty)
        }
    }

    func testRequestsReuseOneRemoteLoop() throws {
        let bridge = try HerdrRemoteBridge(machine: machine, sshExecutable: fakeRemote())
        defer { bridge.stop() }
        let pids = try (0..<3).map { _ in try answer(bridge, "session.snapshot")["pid"] as? Int }
        XCTAssertEqual(Set(pids).count, 1, "One loop answers every request in turn")
        XCTAssertEqual(channels(), ["loop"], "No channel of its own per request, and the login noise is skipped")
    }

    func testHerdrErrorAnswersPassUnchanged() throws {
        let bridge = try HerdrRemoteBridge(machine: machine, sshExecutable: fakeRemote())
        defer { bridge.stop() }
        // Start the loop first, as the patient client waits for it: `HerdrSocket.request` gives up
        // after 3 s, and a slow start of the fake must not decide this test. It then meets a warm
        // loop, which answers at once.
        _ = try answer(bridge, "session.snapshot")
        XCTAssertThrowsError(try HerdrSocket.request(path: bridge.apiPath, method: "refuse")) { error in
            guard case HerdrSocketError.refused(let code, let message) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(code, "denied")
            XCTAssertEqual(message, "refused here")
        }
    }

    func testRequestsBeyondTheIdleLoopsGetChannelsOfTheirOwn() throws {
        let bridge = try HerdrRemoteBridge(machine: machine, sshExecutable: fakeRemote())
        defer { bridge.stop() }
        let path = bridge.apiPath
        let results = OSAllocatedUnfairLock(initialState: [Bool]())
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            // An error reply, such as the bridge's own bridge_failed, is not an answer.
            let ok = (try? Self.patientResult(path: path, method: "slow"))?["method"] as? String == "slow"
            results.withLock { $0.append(ok) }
        }
        XCTAssertEqual(results.withLock { $0 }, [true, true, true, true])
        let used = channels()
        XCTAssertLessThanOrEqual(used.filter { $0 == "loop" }.count, HerdrRemoteBridge.requestChannelLimit)
        XCTAssertTrue(used.contains("dedicated"), "No request waits for a busy loop")
    }

    func testALostRequestIsNotResentAndItsLoopIsReplaced() throws {
        let bridge = try HerdrRemoteBridge(machine: machine, sshExecutable: fakeRemote())
        defer { bridge.stop() }
        // The patient client returns only once the bridge has answered or given up: a lost request
        // closes the connection after its loop is discarded, so the client sees the end of input.
        XCTAssertThrowsError(try Self.patientRequest(path: bridge.apiPath, method: "die")) { error in
            XCTAssertEqual(error as? TestError, .unexpectedEOF, "The bridge closes a lost request, it does not answer")
        }
        XCTAssertEqual(channels(), ["loop"], "A request that may have run is never sent again")
        XCTAssertEqual(try answer(bridge, "ping")["method"] as? String, "ping")
        XCTAssertEqual(channels(), ["loop", "loop"])
    }

    func testEventSubscriptionsKeepAChannelOfTheirOwn() throws {
        let bridge = try HerdrRemoteBridge(machine: machine, sshExecutable: fakeRemote())
        defer { bridge.stop() }
        XCTAssertEqual(try answer(bridge, "events.subscribe")["dedicated"] as? Bool, true)
        XCTAssertEqual(channels(), ["dedicated"])
    }

    func testRequestLoopArgumentsUseTheCompressedHerdrConnection() {
        let args = HerdrRemoteBridge.arguments(machine, command: nil)
        XCTAssertTrue(args.contains("Compression=yes"))
        if let directory = WorkspaceFiles.sshControlDirectory {
            XCTAssertTrue(args.contains("ControlPath=\(directory)/h-%C"))
        }
        XCTAssertTrue(args.last?.contains(HerdrRemoteRequestChannel.banner) == true)
        XCTAssertTrue(args.last?.contains("remote-api-bridge 2>/dev/null") == true)
    }

    private func answer(_ bridge: HerdrRemoteBridge, _ method: String) throws -> [String: Any] {
        try Self.patientResult(path: bridge.apiPath, method: method)
    }

    /// The `result` of the bridge's reply; a reply without one, such as an error, throws.
    nonisolated private static func patientResult(path: String, method: String) throws -> [String: Any] {
        let line = try patientRequest(path: path, method: method)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
        return try XCTUnwrap(object["result"] as? [String: Any])
    }

    /// A client that outwaits the bridge. `HerdrSocket.request` gives up after 3 s, but the bridge
    /// may spend `startTimeout` starting a request loop (the fake is `/usr/bin/python3`, slow to
    /// launch on a busy runner) and `answerTimeout` on the answer. A shorter client returns
    /// while the bridge is still working, and the test then reads side effects that have not
    /// happened yet. This one returns when the bridge has replied or closed the connection, and
    /// adds no delay when things go well.
    nonisolated private static func patientRequest(path: String, method: String) throws -> Data {
        let client = try Client(path: path)
        let request: [String: Any] = ["id": UUID().uuidString, "method": method, "params": [String: Any]()]
        try client.write(JSONSerialization.data(withJSONObject: request) + Data([0x0A]))
        return try client.readLine(timeout: .seconds(HerdrRemoteRequestChannel.startTimeout
            + HerdrRemoteRequestChannel.answerTimeout + 5))
    }

    private func channels() -> [String] {
        let text = (try? String(contentsOf: root.appendingPathComponent("channels.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    /// A host whose request loop answers each line with its method and its process, as Herdr
    /// would through `remote-api-bridge`; a dedicated API channel answers one request.
    private func fakeRemote() throws -> String {
        let executable = root.appendingPathComponent("ssh-\(UUID().uuidString).py")
        let log = root.appendingPathComponent("channels.log").path
        let script = """
        #!/usr/bin/python3
        import json, os, sys, time
        os.set_blocking(0, True)
        os.set_blocking(1, True)
        banner = \(String(reflecting: HerdrRemoteRequestChannel.banner))
        def answer(request, extra):
            method = request['method']
            if method == 'refuse':
                reply = {'id': request['id'], 'error': {'code': 'denied', 'message': 'refused here'}}
            else:
                reply = {'id': request['id'], 'result': dict(method=method, pid=os.getpid(), **extra)}
            sys.stdout.write(json.dumps(reply) + '\\n')
            sys.stdout.flush()
        loop = banner in sys.argv[-1]
        with open(\(String(reflecting: log)), 'a') as f: f.write(('loop' if loop else 'dedicated') + '\\n')
        if loop:
            sys.stdout.write('Welcome to the host\\n' + banner + '\\n')
            sys.stdout.flush()
            for line in sys.stdin:
                request = json.loads(line)
                if request['method'] == 'die': sys.exit(0)
                if request['method'] == 'slow': time.sleep(1)
                answer(request, {})
        else:
            answer(json.loads(sys.stdin.readline()), {'dedicated': True})
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return executable.path
    }

    /// The real bridge still creates a Process per accepted socket and supplies its SSH arguments.
    /// Store integration tests separately exercise the remote shell and capability discovery.
    private func fakeSSH(diagnostics: Bool = false) throws -> String {
        let executable = root.appendingPathComponent("ssh-\(UUID().uuidString).py")
        let script = """
        #!/usr/bin/python3
        import os, sys
        # Darwin accept inherits the listener's O_NONBLOCK. This fake child uses blocking stdio.
        os.set_blocking(0, True)
        os.set_blocking(1, True)
        def write_all(fd, data):
            while data:
                count = os.write(fd, data)
                if count <= 0: raise RuntimeError('short write')
                data = data[count:]
        if \(diagnostics ? "True" : "False"):
            write_all(2, b'x' * 6000 + b'\\nDIAGNOSTIC-END\\n')
        write_all(1, b'C' if 'remote-client-bridge' in sys.argv[-1] else b'A')
        while True:
            data = os.read(0, 65536)
            if not data: break
            write_all(1, data)
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return executable.path
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TestError.timeout }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private enum TestError: Error, Equatable {
        case timeout
        case unexpectedEOF
    }

    /// Owns its fd even when a test assertion throws. Every I/O loop has one monotonic deadline,
    /// tolerates short transfers/EINTR and leaves no blocking read on XCTest's thread.
    private final class Client {
        private let fd: Int32

        init(path: String) throws {
            let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
            guard socketFD >= 0 else { throw POSIXError(.EMFILE) }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8CString)
            guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
                close(socketFD)
                throw POSIXError(.ENAMETOOLONG)
            }
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                buffer.copyBytes(from: bytes.map { UInt8(bitPattern: $0) })
            }
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard result == 0 else {
                let code = errno
                close(socketFD)
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            var noSignal: Int32 = 1
            setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            guard fcntl(socketFD, F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(socketFD, F_SETFL, O_NONBLOCK) == 0 else {
                let code = errno
                close(socketFD)
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            fd = socketFD
        }

        deinit { close(fd) }

        func write(_ data: Data) throws {
            let deadline = ContinuousClock.now + .seconds(5)
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    try ready(POLLOUT, until: deadline)
                    let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                    if count > 0 { offset += count }
                    else if count < 0 && [EAGAIN, EWOULDBLOCK, EINTR].contains(errno) { continue }
                    else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                }
            }
        }

        func read(count: Int) throws -> Data {
            try receive(count: count)
        }

        func readToEOF() throws -> Data {
            try receive(count: nil)
        }

        /// The first line, without its newline; the end of input before one throws `unexpectedEOF`.
        func readLine(timeout: Duration) throws -> Data {
            let deadline = ContinuousClock.now + timeout
            var result = Data()
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                try ready(POLLIN, until: deadline)
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count > 0 {
                    result.append(contentsOf: buffer.prefix(count))
                    if let newline = result.firstIndex(of: 0x0A) { return Data(result[..<newline]) }
                } else if count == 0 { throw TestError.unexpectedEOF }
                else if [EAGAIN, EWOULDBLOCK, EINTR].contains(errno) { continue }
                else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
        }

        private func receive(count expected: Int?) throws -> Data {
            let deadline = ContinuousClock.now + .seconds(5)
            var result = Data()
            var buffer = [UInt8](repeating: 0, count: 8192)
            while expected == nil || result.count < expected! {
                try ready(POLLIN, until: deadline)
                let capacity = expected.map { min(buffer.count, $0 - result.count) } ?? buffer.count
                let count = Darwin.read(fd, &buffer, capacity)
                if count > 0 { result.append(contentsOf: buffer.prefix(count)) }
                else if count == 0 {
                    if expected != nil { throw TestError.unexpectedEOF }
                    return result
                } else if [EAGAIN, EWOULDBLOCK, EINTR].contains(errno) { continue }
                else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            return result
        }

        private func ready(_ events: Int32, until deadline: ContinuousClock.Instant) throws {
            while ContinuousClock.now < deadline {
                var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
                let count = poll(&descriptor, 1, 100)
                if count > 0 { return } // HUP/ERR are resolved by the next read/write.
                if count < 0 && errno != EINTR {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
            throw TestError.timeout
        }
    }
}
