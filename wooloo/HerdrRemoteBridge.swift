import Foundation
import Darwin
import os

/// Private local sockets adapt Herdr's API and terminal stdio bridges to our existing
/// socket clients. Each accepted connection owns an SSH channel, never a remote shell pane.
/// Closing this attachment leaves the remote server, Spaces and agents running.
final class HerdrRemoteBridge: Sendable {
    let directory: URL
    var apiPath: String { directory.appendingPathComponent("api").path }
    var clientPath: String { directory.appendingPathComponent("client").path }
    private let queue = DispatchQueue(label: "dev.wooloo.remote-bridge")
    private let queueKey = DispatchSpecificKey<Bool>()
    private typealias Child = (process: Process, handle: FileHandle, errors: Pipe)
    private struct State: Sendable {
        var listeners: [DispatchSourceRead] = []
        var children: [UUID: Child] = [:]
        var requestChannels: [HerdrRemoteRequestChannel] = []
        var stopped = false
        var diagnostic = ""
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var lastError: String? {
        state.withLock { state in
            let text = state.diagnostic.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : String(text.suffix(2000))
        }
    }
    private let machine: HerdrMachineProfile
    private let executable: String

    init(machine: HerdrMachineProfile, sshExecutable: String = WorkspaceFiles.sshExecutable) throws {
        let endpoint = WorkspaceFiles.SSHEndpoint(machine.target)
        guard !endpoint.destination.isEmpty, !endpoint.destination.hasPrefix("-"),
              machine.session.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil else {
            throw WorkspaceFileError.message("Invalid remote host or session")
        }
        self.machine = machine
        executable = sshExecutable
        // UNIX socket paths must fit sun_path, even when the app's cache path is long.
        directory = URL(fileURLWithPath: "/tmp/wl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        queue.setSpecific(key: queueKey, value: true)
        do {
            // Listener setup, accepts and teardown share one lifecycle queue. No callback can
            // interleave with initialization or register a child after teardown starts.
            try queue.sync {
                try listen(at: apiPath, command: "remote-api-bridge")
                try listen(at: clientPath, command: "remote-client-bridge")
            }
        } catch {
            stop()
            throw error
        }
    }

    private func listen(at path: String, command: String) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.ENFILE) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8CString)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count <= capacity else { close(fd); throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes.map { UInt8(bitPattern: $0) })
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 16) == 0 else {
            let code = errno; close(fd); throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        chmod(path, 0o600)
        // Preserve the existing best-effort descriptor configuration.
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self, !self.state.withLock({ $0.stopped }) else { return }
            while true {
                let accepted = accept(fd, nil, nil)
                guard accepted >= 0 else { break }
                if command == "remote-api-bridge" { self.route(accepted) }
                else { self.attach(accepted, command: command) }
            }
        }
        source.setCancelHandler { close(fd) }
        state.withLock { $0.listeners.append(source) }
        source.resume()
    }

    private func attach(_ fd: Int32, command: String) {
        dispatchPrecondition(condition: .onQueue(queue))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Self.arguments(machine, command: command)
        process.standardInput = handle
        process.standardOutput = handle
        // SSH diagnostics must never enter either wire protocol.
        let errors = Pipe()
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self.state.withLock { state in
                state.diagnostic = String((state.diagnostic + String(decoding: data, as: UTF8.self)).suffix(4000))
            }
        }
        process.standardError = errors
        let id = UUID()
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            // Even an immediate exit is removed after attach has registered the child.
            self.queue.async { [weak self] in
                guard let self else { return }
                let child = self.state.withLock { $0.children.removeValue(forKey: id) }
                // Releasing a child's resources may close handles; do that after unlocking.
                withExtendedLifetime(child) {}
            }
        }
        do {
            try process.run()
            let child: Child = (process, handle, errors)
            let registered = state.withLock { state in
                guard !state.stopped else { return false }
                state.children[id] = child
                return true
            }
            if !registered { Self.stopChild(child) }
        } catch {
            try? handle.close()
        }
    }

    /// Reusable request channels per bridge. sshd allows about 10 sessions per connection; the
    /// event and terminal streams and fallbacks need the rest.
    static let requestChannelLimit = 2
    /// Requests larger than this use a channel of their own: the remote loop reads them with
    /// `read`, a byte at a time.
    static let pooledRequestLimit = 1 << 20
    private static let requestQueue = DispatchQueue(label: "dev.wooloo.remote-bridge.requests", attributes: .concurrent)

    /// An API connection carries one request. A one-shot request goes over an idle reusable
    /// channel, one round trip instead of a new SSH channel and a search for Herdr. An event
    /// subscription, a request that does not arrive at once or a large one keeps a channel of
    /// its own, as does any request when no reusable channel is idle.
    private func route(_ fd: Int32) {
        dispatchPrecondition(condition: .onQueue(queue))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        Self.requestQueue.async { [weak self] in
            guard let self else { close(fd); return }
            guard let line = Self.peekLine(fd, timeout: 0.5) else { return self.dedicated(fd) }
            guard !line.isEmpty else { close(fd); return }
            if Self.isSubscription(line) { return self.dedicated(fd) }
            guard let channel = self.idleChannel() else { return self.dedicated(fd) }
            switch channel.ask(line) {
            case .answer(let answer):
                self.release(channel)
                Self.consume(fd, count: line.count + 1)
                Self.reply(fd, answer)
                close(fd)
            case .notSent:
                self.discard(channel)
                self.dedicated(fd)
            case .lost:
                // The request may have run; it is never sent again.
                self.discard(channel)
                close(fd)
            }
        }
    }

    private func dedicated(_ fd: Int32) {
        queue.async { [weak self] in
            guard let self, !self.state.withLock({ $0.stopped }) else { close(fd); return }
            self.attach(fd, command: "remote-api-bridge")
        }
    }

    private func idleChannel() -> HerdrRemoteRequestChannel? {
        let (channel, isNew) = state.withLock { state -> (HerdrRemoteRequestChannel?, Bool) in
            guard !state.stopped else { return (nil, false) }
            if let idle = state.requestChannels.first(where: { $0.claim() }) { return (idle, false) }
            guard state.requestChannels.count < Self.requestChannelLimit else { return (nil, false) }
            let channel = HerdrRemoteRequestChannel(executable: executable,
                                                    arguments: Self.arguments(machine, command: nil)) { [weak self] text in
                self?.state.withLock { state in
                    state.diagnostic = String((state.diagnostic + text).suffix(4000))
                }
            }
            _ = channel.claim()
            state.requestChannels.append(channel)
            return (channel, true)
        }
        guard let channel else { return nil }
        if isNew, !channel.start() {
            discard(channel)
            return nil
        }
        // A bridge stopped while the channel started must not keep it.
        if state.withLock({ $0.stopped }) { channel.stop(); return nil }
        return channel
    }

    private func release(_ channel: HerdrRemoteRequestChannel) { channel.unclaim() }

    private func discard(_ channel: HerdrRemoteRequestChannel) {
        state.withLock { $0.requestChannels.removeAll { $0 === channel } }
        channel.stop()
    }

    /// The first line on `fd`, without consuming it; nil when none arrives within `timeout` or it
    /// is too large for a reusable channel; empty at end of input.
    static func peekLine(_ fd: Int32, timeout: TimeInterval) -> Data? {
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: pooledRequestLimit + 1)
        while true {
            let count = recv(fd, &buffer, buffer.count, MSG_PEEK)
            if count == 0 { return Data() }
            if count > 0 {
                if let newline = buffer[..<count].firstIndex(of: 0x0A) { return Data(buffer[..<newline]) }
                if count >= buffer.count { return nil }
            } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                return Data()
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return nil }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            // Poll returns at once while peeked bytes wait; sleep briefly between peeks then.
            if count > 0 { usleep(2_000) } else { _ = poll(&descriptor, 1, Int32(min(remaining, 0.1) * 1000) + 1) }
        }
    }

    static func isSubscription(_ line: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return true }
        return (object["method"] as? String) != nil ? object["method"] as? String == "events.subscribe" : true
    }

    private static func consume(_ fd: Int32, count: Int) {
        var buffer = [UInt8](repeating: 0, count: min(count, 65_536))
        var left = count
        while left > 0 {
            let read = recv(fd, &buffer, min(left, buffer.count), 0)
            if read > 0 { left -= read; continue }
            if read < 0 && (errno == EAGAIN || errno == EINTR) {
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if poll(&descriptor, 1, 1000) > 0 { continue }
            }
            return
        }
    }

    private static func reply(_ fd: Int32, _ answer: Data) {
        var data = answer
        data.append(0x0A)
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var sent = 0
            while sent < bytes.count {
                let count = send(fd, base.advanced(by: sent), bytes.count - sent, 0)
                if count > 0 { sent += count; continue }
                guard count < 0, errno == EAGAIN || errno == EINTR else { return }
                var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                guard poll(&descriptor, 1, 3000) > 0 else { return }
            }
        }
    }

    /// `command` nil runs the request loop: Herdr is found once, then each line on stdin is
    /// one request answered by one line on stdout.
    static func arguments(_ machine: HerdrMachineProfile, command: String?) -> [String] {
        let endpoint = WorkspaceFiles.SSHEndpoint(machine.target)
        var args = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5",
                    "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=2"] + herdrConnectionOptions
        if let port = endpoint.port { args += ["-p", port] }
        // Find Herdr on PATH or in common installation locations; never install software as
        // a side effect of selecting a machine. Shell quoting keeps profile data literal.
        let session = quote(machine.session)
        let run: String
        if let command {
            run = "exec \"$h\" --session \(session) \(command)"
        } else {
            // A bridge that prints nothing still gets an answer, so the reader never waits.
            run = """
                printf '%s\\n' \(quote(HerdrRemoteRequestChannel.banner))
                while IFS= read -r line; do
                    answer=$(printf '%s\\n' "$line" | "$h" --session \(session) remote-api-bridge 2>/dev/null)
                    if [ -n "$answer" ]; then printf '%s\\n' "$answer"
                    else printf '%s\\n' \(quote(HerdrRemoteRequestChannel.noAnswer)); fi
                done
                """
        }
        let script = executableDiscoveryScript(session: machine.session) + "\n" + run
        args += [endpoint.destination, "/bin/sh -c " + quote(script)]
        return args
    }

    /// Herdr traffic uses a compressed connection of its own, so terminal output never waits
    /// behind file and Git commands on the connection they share. Like theirs, it lasts a
    /// minute after its last channel, so reconnecting skips the handshake.
    static var herdrConnectionOptions: [String] {
        guard let directory = WorkspaceFiles.sshControlDirectory else { return ["-o", "Compression=yes"] }
        return ["-o", "ControlMaster=auto", "-o", "ControlPath=\(directory)/h-%C", "-o", "ControlPersist=60",
                "-o", "Compression=yes"]
    }

    /// `ssh … hc connect --session <session>` for a herdr-core session on `machine`, on the
    /// connection Herdr traffic has to itself (`herdrConnectionOptions`), never the one file and
    /// Git commands share. The script
    /// finds `hc` without installing anything, then prints `CoreTarget.banner` so a login's
    /// greeting cannot be mistaken for the protocol.
    static func coreArguments(_ machine: HerdrMachineProfile, session: String) -> [String] {
        let endpoint = WorkspaceFiles.SSHEndpoint(machine.target)
        var args = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5",
                    "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=2"] + herdrConnectionOptions
        if let port = endpoint.port { args += ["-p", port] }
        let script = coreDiscoveryScript + "\n"
            + "printf '%s\\n' \(quote(CoreTarget.banner))\n"
            + "exec \"$h\" connect --session \(quote(session))"
        args += [endpoint.destination, "/bin/sh -c " + quote(script)]
        return args
    }

    /// Finds herdr-core on PATH or in common installation locations, including the bundle the
    /// official installer keeps on a Mac; exit 127 when missing. Another program named `hc`
    /// (some window managers ship one) is skipped: herdr-core's `--version` says `hc X.Y.Z`,
    /// and starts no core.
    static let coreDiscoveryScript = """
        h=
        for candidate in "$(command -v hc 2>/dev/null)" "$(command -v herdr-core 2>/dev/null)" "$HOME/.local/bin/hc" "$HOME/.local/bin/herdr-core" /opt/homebrew/bin/hc /usr/local/bin/hc /home/linuxbrew/.linuxbrew/bin/hc "$HOME/.nix-profile/bin/hc" "/etc/profiles/per-user/${USER:-}/bin/hc" /run/current-system/sw/bin/hc "$HOME/.local/share/herdr-core/active/Herdr Core.app/Contents/MacOS/herdr-core"; do
            [ -n "$candidate" ] && [ -x "$candidate" ] || continue
            case "$("$candidate" --version </dev/null 2>/dev/null)" in
                "hc "[0-9]*) ;;
                *) continue ;;
            esac
            h=$candidate
            break
        done
        if [ -z "$h" ]; then
            printf '%s\\n' 'herdr-core (hc) is not installed on this host' >&2
            exit 127
        fi
        """

    /// Config validation must select the same compatible installation as the terminal bridge.
    static func executableDiscoveryScript(session: String) -> String {
        """
        h=$(command -v herdr 2>/dev/null) || h=
        found=false
        for candidate in "$h" "$HOME/.local/bin/herdr" /opt/homebrew/bin/herdr /usr/local/bin/herdr /home/linuxbrew/.linuxbrew/bin/herdr "$HOME/.cargo/bin/herdr" "$HOME/.local/share/mise/installs/herdr/\(HerdrRuntimePaths.version)/bin/herdr" "$HOME/.local/share/mise/installs/herdr/\(HerdrRuntimePaths.version)/herdr" "$HOME/.nix-profile/bin/herdr" /run/current-system/sw/bin/herdr /nix/var/nix/profiles/default/bin/herdr; do
            [ -x "$candidate" ] || continue
            capability=$("$candidate" --session \(quote(session)) remote-api-bridge --check </dev/null 2>/dev/null) || continue
            [ "$capability" = herdr-api-bridge-v1 ] || continue
            h=$candidate
            found=true
            break
        done
        if [ "$found" != true ]; then
            printf '%s\\n' 'A compatible Herdr is not installed on this host; prepare it in Manage Remote Hosts' >&2
            exit 127
        fi
        """
    }

    private static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func stop() {
        if DispatchQueue.getSpecific(key: queueKey) == true { stopOnQueue() }
        else { queue.sync { stopOnQueue() } }
    }

    private func stopOnQueue() {
        dispatchPrecondition(condition: .onQueue(queue))
        let resources = state.withLock { state -> ([DispatchSourceRead], [UUID: Child], [HerdrRemoteRequestChannel])? in
            guard !state.stopped else { return nil }
            state.stopped = true
            let resources = (state.listeners, state.children, state.requestChannels)
            state.listeners.removeAll()
            state.children.removeAll()
            state.requestChannels.removeAll()
            return resources
        }
        guard let (listeners, children, channels) = resources else { return }
        channels.forEach { $0.stop() }
        // Cancellation, process work and filesystem operations never run while holding state.
        // The listener's cancel handler remains the only owner that closes its descriptor.
        listeners.forEach { $0.cancel() }
        children.values.forEach(Self.stopChild)
        try? FileManager.default.removeItem(at: directory)
    }

    private static func stopChild(_ child: Child) {
        child.errors.fileHandleForReading.readabilityHandler = nil
        shutdown(child.handle.fileDescriptor, SHUT_RDWR)
        if child.process.isRunning { child.process.terminate() }
    }

    deinit { stop() }
}

/// A long-lived SSH channel running the request loop of `HerdrRemoteBridge.arguments(_:command:)`
/// with `command` nil: one JSON line in, one JSON line out. Herdr's API socket answers a single
/// request per connection, so the loop opens one per request on the host, where it is cheap.
final class HerdrRemoteRequestChannel: Sendable {
    static let banner = "wooloo-herdr-request-loop-v1"
    static let noAnswer = #"{"error":{"code":"bridge_failed","message":"Herdr did not answer"}}"#
    /// Starting includes the SSH handshake and the search for Herdr.
    static let startTimeout: TimeInterval = 15
    static let answerTimeout: TimeInterval = 10

    enum Outcome: Sendable {
        case answer(Data)
        /// Nothing was written: the request can go elsewhere.
        case notSent
        /// The request was written, but no answer came.
        case lost
    }

    private struct State: Sendable {
        var busy = false
        var stopped = false
        var buffer = Data()
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()

    init(executable: String, arguments: [String], diagnostic: @escaping @Sendable (String) -> Void) {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        // A loop that ended must fail the write, not signal the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            diagnostic(String(decoding: data, as: UTF8.self))
        }
    }

    /// Marks the channel busy; false when it already is or has stopped.
    func claim() -> Bool {
        state.withLock { state in
            guard !state.busy, !state.stopped else { return false }
            state.busy = true
            return true
        }
    }

    func unclaim() { state.withLock { $0.busy = false } }

    /// Starts the loop and waits for its banner. Anything a login script prints comes before it.
    func start() -> Bool {
        do { try process.run() } catch { stop(); return false }
        let deadline = Date().addingTimeInterval(Self.startTimeout)
        while let line = readLine(until: deadline) {
            if line == Data(Self.banner.utf8) { return true }
        }
        stop()
        return false
    }

    func ask(_ request: Data) -> Outcome {
        guard !state.withLock({ $0.stopped }) else { return .notSent }
        var data = request
        data.append(0x0A)
        let fd = input.fileHandleForWriting.fileDescriptor
        var sent = 0
        let failed = data.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return true }
            while sent < bytes.count {
                let count = Darwin.write(fd, base.advanced(by: sent), bytes.count - sent)
                if count > 0 { sent += count; continue }
                if count < 0 && errno == EINTR { continue }
                return true
            }
            return false
        }
        if failed { return sent == 0 ? .notSent : .lost }
        guard let answer = readLine(until: Date().addingTimeInterval(Self.answerTimeout)) else { return .lost }
        return .answer(answer)
    }

    /// The next line of output, without its newline; nil at end of output or past `deadline`.
    private func readLine(until deadline: Date) -> Data? {
        let fd = output.fileHandleForReading.fileDescriptor
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            if let line = state.withLock({ state -> Data? in
                guard let newline = state.buffer.firstIndex(of: 0x0A) else { return nil }
                let line = Data(state.buffer[state.buffer.startIndex..<newline])
                state.buffer.removeSubrange(state.buffer.startIndex...newline)
                return line
            }) { return line }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0, !state.withLock({ $0.stopped }) else { return nil }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32(min(remaining, 0.25) * 1000) + 1)
            if ready < 0 && errno != EINTR { return nil }
            guard ready > 0 else { continue }
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count <= 0 { return nil }
            let received = Data(chunk[..<count])
            state.withLock { $0.buffer.append(received) }
        }
    }

    /// Ends the loop; a reader waiting on it sees the end of output.
    func stop() {
        let first = state.withLock { state -> Bool in
            defer { state.stopped = true }
            return !state.stopped
        }
        guard first else { return }
        errors.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    deinit { stop() }
}
