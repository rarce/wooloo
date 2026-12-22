#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

/// Reading `wooloo-crew-hosts.json`, with nothing else of the store, so that the `wooloo-crew` helper compiles it. **Reading creates nothing and
/// takes no lock**; see `CrewHostsStore`, which writes it and which the planner uses.
enum CrewHostsFile {
    /// What is at `path`: nothing, a file that is the format, or something that cannot be read (a link, a directory, a
    /// file over the limit, one that is not exactly the format, or one that cannot be opened).
    enum Loaded: Equatable, Sendable {
        case missing
        case unreadable
        case hosts(CrewHosts)
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func load(path: String) -> Loaded {
        var status = stat()
        guard lstat(path, &status) == 0 else { return errno == ENOENT ? .missing : .unreadable }
        guard status.st_mode & S_IFMT == S_IFREG, Int(status.st_size) <= CrewHosts.maxFile,
              let data = FileManager.default.contents(atPath: path),
              let hosts = CrewHosts.decode(Array(data)) else { return .unreadable }
        return .hosts(hosts)
    }

    /// The hosts at `path`; absent when the file cannot be read.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func read(path: String) -> CrewHosts {
        if case .hosts(let hosts) = load(path: path) { return hosts }
        return CrewHosts()
    }
}
