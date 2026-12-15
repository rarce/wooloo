import Foundation

/// Reads and saves `.herdr/crew.toml` as herdr-crew does: under the project's lock, against the
/// revision the draft was made from, and replacing the file atomically without following
/// symlinks. The app still saves through the helper; this is the native path it will move to.
enum CrewManifestStore {
    struct Snapshot: Equatable, Sendable {
        /// Nil when there is no manifest.
        let text: String?
        /// What a save expects to find, the same value the helper reports.
        var revision: String? { text.map(CrewManifestStore.revision) }
    }

    struct Saved: Equatable, Sendable {
        let root: String
        let text: String
        let revision: String
        let manifest: CrewManifest
    }

    /// Largest manifest that is read.
    static let maxManifestBytes = 1 << 20

    /// FNV-1a of the bytes, in hex: a stable short key, not a cryptographic hash.
    static func revision(of text: String) -> String { CrewRoot.shortKey(text) }

    /// Saves `draft` for the project holding `directory`, expecting the manifest at `revision`,
    /// nil for none. `terminals` lists those of `session` and is called under the lock, so that
    /// no start can add a role's terminal meanwhile. Cancelling the task stops the wait for it.
    static func save(_ draft: CrewDraft, in directory: String, revision: String?, session: String,
                     terminals: @escaping @Sendable () throws -> [CoreTerminal],
                     board: @escaping CrewManifestTransition.BoardCheck,
                     stateDirectory: URL = CrewManifestTransition.stateDirectory(),
                     lockWait: TimeInterval = CrewProjectLock.wait) async throws -> Saved {
        let cancellation = ProcessCancellation()
        return try await withTaskCancellationHandler {
            // Unlimited: waiting for the lock must not hold one of this Mac's slots.
            try await BlockingWork.run(limited: false) {
                try saveBlocking(draft, in: directory, revision: revision, session: session, terminals: terminals,
                                 board: board, stateDirectory: stateDirectory, lockWait: lockWait,
                                 cancellation: cancellation)
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func saveBlocking(_ draft: CrewDraft, in directory: String, revision: String?, session: String,
                             terminals: () throws -> [CoreTerminal], board: CrewManifestTransition.BoardCheck,
                             stateDirectory: URL, lockWait: TimeInterval = CrewProjectLock.wait,
                             cancellation: ProcessCancellation? = nil) throws -> Saved {
        let root = try CrewManifest.mainRootBlocking(of: directory)
        let lock = try CrewProjectLock(root: root, wait: lockWait, cancellation: cancellation)
        defer { lock.release() }
        let current = try read(root: root)
        guard current.revision == revision else { throw CrewSaveError.changed }
        let rendering = try CrewManifestEditor.render(draft, over: current.text, root: root)
        if let problem = rendering.manifest.generatedPathProblem() { throw CrewSaveError.refused(problem.message) }
        if let old = rendering.previous {
            try CrewManifestTransition.check(from: old, to: rendering.manifest, terminals: try terminals(),
                                             session: session, stateDirectory: stateDirectory, board: board)
        }
        try replace(CrewManifest.file, root: root, expected: current.text, with: rendering.text)
        return Saved(root: root, text: rendering.text, revision: Self.revision(of: rendering.text),
                     manifest: rendering.manifest)
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func read(root: String) throws -> Snapshot {
        guard let data = try readFile(CrewManifest.file, root: root, limit: maxManifestBytes) else {
            return Snapshot(text: nil)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw CrewSaveError.refused("\(CrewManifest.file): stream did not contain valid UTF-8")
        }
        return Snapshot(text: text)
    }

    // MARK: Files below the checkout

    /// The content of the regular file at `relative` below `root`, nil when there is none. No
    /// component below the root may be a symlink.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func readFile(_ relative: String, root: String, limit: Int) throws -> Data? {
        guard let parent = try Directory.open(parentOf: relative, root: root, creating: false) else { return nil }
        defer { parent.close() }
        return try parent.read(limit: limit)
    }

    /// Replaces the file at `relative` with `text` if it still holds `expected`, nil for no file.
    /// A new temporary file is renamed over it, so a reader sees one content or the other, and
    /// each directory is opened from the one before, so a path swapped for a symlink meanwhile
    /// cannot redirect the write.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func replace(_ relative: String, root: String, expected: String?, with text: String) throws {
        guard let parent = try Directory.open(parentOf: relative, root: root, creating: true) else {
            throw CrewSaveError.refused("could not open the directory of \(relative)")
        }
        defer { parent.close() }
        try parent.replace(expected: expected.map { Data($0.utf8) }, with: Data(text.utf8))
    }

    /// Replaces the file at `relative` with `text` whatever it holds, as herdr-crew's `files::write`
    /// does for the files a start generates: the same directory walk and rename, but a content that
    /// is not text, or is large, cannot block it. A link or a file that is not a regular one still does.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func overwrite(_ relative: String, root: String, with text: String) throws {
        guard let parent = try Directory.open(parentOf: relative, root: root, creating: true) else {
            throw CrewSaveError.refused("could not open the directory of \(relative)")
        }
        defer { parent.close() }
        try parent.replace(expected: nil, with: Data(text.utf8), compare: false)
    }

    /// An open directory and the name of a file in it.
    private struct Directory {
        let descriptor: Int32
        let name: String
        /// For messages.
        let path: String

        func close() { _ = Darwin.close(descriptor) }

        private static func problem(_ action: String, _ path: String) -> CrewSaveError {
            let code = errno
            if code == ELOOP { return .refused("\(path) must not be a symlink") }
            return .refused("could not \(action) \(path): \(String(cString: strerror(code)))")
        }

        /// Opens the parent of `relative` one component at a time from the canonical root; nil
        /// when it is missing and not being created.
        static func open(parentOf relative: String, root: String, creating: Bool) throws -> Directory? {
            if let why = CrewManifest.relativePathProblem(relative) { throw CrewSaveError.refused("\(relative): \(why)") }
            guard let pointer = realpath(root, nil) else { throw problem("open", root) }
            var path = String(cString: pointer)
            free(pointer)
            var components = relative.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true)
                .map { String(decoding: $0, as: UTF8.self) }.filter { $0 != "." }
            let name = components.removeLast()
            let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            var descriptor = Darwin.open(path, flags)
            guard descriptor >= 0 else { throw problem("open", path) }
            for component in components {
                path += "/" + component
                var child = openat(descriptor, component, flags)
                if child < 0 && errno == ENOENT && creating {
                    if mkdirat(descriptor, component, 0o755) != 0 && errno != EEXIST {
                        let error = problem("create", path)
                        _ = Darwin.close(descriptor)
                        throw error
                    }
                    child = openat(descriptor, component, flags)
                }
                if child < 0 {
                    let code = errno
                    var status = stat()
                    // A symlink to a directory fails with ENOTDIR on some systems.
                    let link = fstatat(descriptor, component, &status, AT_SYMLINK_NOFOLLOW) == 0
                        && status.st_mode & S_IFMT == S_IFLNK
                    errno = link ? ELOOP : code
                    let error = problem("open", path)
                    _ = Darwin.close(descriptor)
                    if code == ENOENT && !creating { return nil }
                    throw error
                }
                _ = Darwin.close(descriptor)
                descriptor = child
            }
            return Directory(descriptor: descriptor, name: name, path: path + "/" + name)
        }

        func read(limit: Int) throws -> Data? {
            // Non-blocking, so that a FIFO in the file's place cannot hang the open.
            let file = openat(descriptor, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            if file < 0 {
                if errno == ENOENT { return nil }
                throw Self.problem("open", path)
            }
            defer { _ = Darwin.close(file) }
            var status = stat()
            guard fstat(file, &status) == 0 else { throw Self.problem("inspect", path) }
            guard status.st_mode & S_IFMT == S_IFREG else { throw CrewSaveError.refused("\(path) must be a regular file") }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1 << 16)
            while true {
                let count = Darwin.read(file, &buffer, buffer.count)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw Self.problem("read", path)
                }
                if count == 0 { return data }
                data.append(contentsOf: buffer[0..<count])
                if data.count > limit { throw CrewSaveError.refused("\(path) is larger than \(limit) bytes") }
            }
        }

        func replace(expected: Data?, with data: Data, compare: Bool = true) throws {
            let temporary = ".herdr-crew-\(getpid())-\(UUID().uuidString).tmp"
            let file = openat(descriptor, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard file >= 0 else { throw Self.problem("create a temporary file for", path) }
            // After the rename there is nothing left to unlink.
            defer {
                _ = Darwin.close(file)
                _ = unlinkat(descriptor, temporary, 0)
            }
            try data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let count = Darwin.write(file, buffer.baseAddress! + offset, buffer.count - offset)
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw Self.problem("write", path)
                    }
                    offset += count
                }
            }
            var status = stat()
            if fstatat(descriptor, name, &status, AT_SYMLINK_NOFOLLOW) == 0 {
                guard status.st_mode & S_IFMT == S_IFREG else {
                    throw CrewSaveError.refused("\(path) must be a regular file, without symlinks")
                }
                // The replacement keeps the file's permissions.
                guard fchmod(file, status.st_mode & 0o777) == 0 else {
                    throw Self.problem("keep the permissions of", path)
                }
            } else if errno != ENOENT {
                throw Self.problem("inspect", path)
            }
            // After `fchmod`, so that the permissions reach the disk with the content.
            guard fsync(file) == 0 else { throw Self.problem("write", path) }
            // Compared last, to leave another writer as little room as possible.
            if compare {
                guard try read(limit: max(expected?.count ?? 0, maxManifestBytes)) == expected else { throw CrewSaveError.changed }
            }
            guard renameat(descriptor, temporary, descriptor, name) == 0 else { throw Self.problem("replace", path) }
        }
    }
}
