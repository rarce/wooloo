import Foundation

/// The confirmations of a crew's sensitive Claude options, kept on this Mac and outside the
/// repository: one file per crew holding the fingerprint of the options the person accepted. A
/// start whose options differ from it asks again; one without sensitive options forgets it, so that
/// returning to options accepted earlier asks too.
struct CrewClaudeAcceptance: Sendable {
    /// The fingerprint accepted for the crew, nil for none or a record that cannot be read.
    var accepted: @Sendable (_ crew: String) -> String?
    var record: @Sendable (_ crew: String, _ root: String, _ fingerprint: String) throws -> Void
    var clear: @Sendable (_ crew: String) throws -> Void

    /// Where the records of the app are kept below the support root.
    static func directory(in supportRoot: URL) -> URL {
        supportRoot.appendingPathComponent("crew/accepted-claude-options", isDirectory: true)
    }

    /// Checks a start against the registry, and records the confirmation the person just gave.
    ///
    /// Options that set nothing sensitive forget any confirmation. Otherwise a start must present a
    /// preview token (it covers the fingerprint, so the plan the person read is the one that starts),
    /// and the options must be the accepted ones, or `confirmed` must be their fingerprint.
    func authorize(_ options: CrewClaudeOptions, crew: String, root: String, confirmed: String?,
                   preview: String?) throws {
        try authorize(fingerprint: options.fingerprint, sensitive: options.hasSensitive, crew: crew, root: root,
                      confirmed: confirmed, preview: preview)
    }

    /// A restart relaunches what the crew was started with, so it needs no preview: options that set nothing sensitive
    /// restart as they are (and forget nothing), and sensitive ones must be the accepted ones, as at a start.
    func authorizeRestart(_ options: CrewClaudeOptions, crew: String) throws {
        guard let fingerprint = options.fingerprint, options.hasSensitive, accepted(crew) != fingerprint else { return }
        throw CrewPlanner.Failure(
            "The Claude options of this crew need your confirmation before its roles are restarted. Press Bring Up and confirm them.")
    }

    /// The same for the fingerprint of options a plan was made from, and whether any is sensitive.
    func authorize(fingerprint: String?, sensitive: Bool, crew: String, root: String, confirmed: String?,
                   preview: String?) throws {
        guard let fingerprint else {
            try clear(crew)
            return
        }
        guard preview != nil else {
            throw CrewPlanner.Failure("Preview the crew before starting it: its Claude options are part of the plan.")
        }
        guard sensitive else {
            try clear(crew)
            return
        }
        if accepted(crew) == fingerprint { return }
        guard confirmed == fingerprint else {
            throw CrewPlanner.Failure(
                "The Claude options of this crew need your confirmation before it starts. Preview it again and confirm them.")
        }
        try record(crew, root, fingerprint)
    }

    // MARK: Files

    /// A registry in `directory`, with each file private to this user.
    static func files(in directory: URL, now: @escaping @Sendable () -> Date = { Date() }) -> CrewClaudeAcceptance {
        CrewClaudeAcceptance(
            accepted: { crew in Self.read(crew, in: directory) },
            record: { crew, root, fingerprint in try Self.write(crew, root: root, fingerprint: fingerprint, in: directory, now: now()) },
            clear: { crew in try Self.remove(crew, in: directory) })
    }

    /// The same registry, read and never written: for a check that must leave the records to the start.
    var readOnly: CrewClaudeAcceptance {
        CrewClaudeAcceptance(accepted: accepted, record: { _, _, _ in }, clear: { _ in })
    }

    /// A registry that remembers nothing and records nothing.
    static let none = CrewClaudeAcceptance(accepted: { _ in nil }, record: { _, _, _ in }, clear: { _ in })

    private struct Record: Codable {
        let version: Int
        let root: String
        let fingerprint: String
        let accepted: String
    }

    static let maxBytes = 4 << 10

    /// A crew id is `crew-` and hex: nothing else becomes part of a path.
    static func valid(crew: String) -> Bool {
        crew.hasPrefix("crew-") && crew.utf8.count <= 40
            && crew.dropFirst(5).utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) } && crew.utf8.count > 5
    }

    private static func path(_ crew: String, in directory: URL) -> String? {
        valid(crew: crew) ? directory.appendingPathComponent("\(crew).json").path : nil
    }

    private static func read(_ crew: String, in directory: URL) -> String? {
        guard let path = path(crew, in: directory) else { return nil }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size <= maxBytes else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0 { return nil }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
            if data.count > maxBytes { return nil }
        }
        guard let record = try? JSONDecoder().decode(Record.self, from: data), record.version == 1 else { return nil }
        return record.fingerprint
    }

    struct WriteFailure: LocalizedError, Equatable {
        let reason: String
        var errorDescription: String? { "Could not record the confirmation of the Claude options: \(reason)" }
    }

    private static func write(_ crew: String, root: String, fingerprint: String, in directory: URL, now: Date) throws {
        guard let path = path(crew, in: directory) else { throw WriteFailure(reason: "not a crew id") }
        try makeDirectories(directory.path)
        let format = ISO8601DateFormatter()
        format.timeZone = TimeZone(identifier: "UTC")
        let data = try JSONEncoder().encode(Record(version: 1, root: root, fingerprint: fingerprint, accepted: format.string(from: now)))
        let temporary = path + ".tmp-\(getpid())"
        // A temporary file left by a crashed start is replaced; a link is never followed.
        unlink(temporary)
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw WriteFailure(reason: String(cString: strerror(errno))) }
        var written = 0
        let ok = data.withUnsafeBytes { bytes -> Bool in
            while written < data.count {
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: written), data.count - written)
                if count <= 0 { return false }
                written += count
            }
            return fsync(descriptor) == 0
        }
        let failure = errno
        close(descriptor)
        guard ok, rename(temporary, path) == 0 else {
            let reason = String(cString: strerror(ok ? errno : failure))
            unlink(temporary)
            throw WriteFailure(reason: reason)
        }
    }

    private static func remove(_ crew: String, in directory: URL) throws {
        guard let path = path(crew, in: directory) else { return }
        if unlink(path) != 0, errno != ENOENT {
            throw WriteFailure(reason: String(cString: strerror(errno)))
        }
    }

    /// `directory` and what is missing above it, each new one private to this user. The location is
    /// this user's own, so a link in an existing part of the path is followed.
    private static func makeDirectories(_ directory: String) throws {
        var current = ""
        for part in directory.split(separator: "/", omittingEmptySubsequences: true) {
            current += "/" + part
            var status = stat()
            if lstat(current, &status) == 0 {
                guard status.st_mode & S_IFMT == S_IFDIR || status.st_mode & S_IFMT == S_IFLNK else {
                    throw WriteFailure(reason: "\(current) is not a directory")
                }
                continue
            }
            guard mkdir(current, 0o700) == 0 || errno == EEXIST else { throw WriteFailure(reason: String(cString: strerror(errno))) }
        }
    }
}
