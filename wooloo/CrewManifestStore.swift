import Foundation

/// Reads and saves `.herdr/crew.toml` as herdr-crew does: under the project's lock, against the
/// revision the draft was made from, and replacing the file atomically without following
/// symlinks.
enum CrewManifestStore {
    /// `.herdr/wooloo-crew.toml`, which herdr-crew does not know and so does not read.
    enum Sibling: Equatable, Sendable {
        case missing
        case text(String)
        /// A link, a file that is not a regular one, too large, or not UTF-8.
        case unreadable(String)

        var text: String? { if case .text(let text) = self { text } else { nil } }
    }

    struct Snapshot: Equatable, Sendable {
        /// Nil when there is no manifest.
        let text: String?
        var sibling: Sibling = .missing
        /// A save of both files was left unfinished: anything at the marker's name counts.
        var unfinished = false
        /// What a save expects to find: the helper's value for the manifest, which the options file
        /// joins once there is one, so that a crew without it keeps the helper's revision. A project with
        /// no manifest has none either, unless there is an options file, which a first save must not
        /// overwrite after it changed.
        var revision: String? {
            if let text { return CrewManifestStore.revision(of: text, sibling: sibling) }
            return sibling == .missing ? nil : CrewManifestStore.revision(of: "", sibling: sibling)
        }
    }

    struct Saved: Equatable, Sendable {
        let root: String
        let text: String
        /// The options file as saved, as `read` would see it.
        var sibling: Sibling = .missing
        let revision: String
        let manifest: CrewManifest
        /// What the person should know of a save that went through: a machine that could not be checked.
        var warnings: [String] = []
    }

    /// Largest manifest that is read.
    static let maxManifestBytes = 1 << 20

    /// FNV-1a of the bytes, in hex: a stable short key, not a cryptographic hash.
    static func revision(of text: String) -> String { CrewRoot.shortKey(text) }

    /// The revision of the manifest together with the options file beside it. Without that file it
    /// is the helper's, so a crew that does not use it reads as it always did.
    static func revision(of text: String, sibling: Sibling) -> String {
        switch sibling {
        case .missing: return revision(of: text)
        case .text(let other): return revision(of: text + "\u{0}" + CrewClaudeOptions.file + "\u{0}" + other)
        case .unreadable: return revision(of: text + "\u{0}" + CrewClaudeOptions.file + "\u{0}unreadable")
        }
    }

    /// The same for the project at `root`, reading the options file now.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func revision(of text: String, root: String) -> String {
        revision(of: text, sibling: readSibling(root: root))
    }

    /// Saves `draft` for the project holding `directory`, expecting the manifest at `revision`,
    /// nil for none. `terminals` lists those of `session` and is called under the lock, so that
    /// no start can add a role's terminal meanwhile. `remote` asks about the roles on machines, only for an edit
    /// that changes what one was told. Cancelling the task stops the wait for the lock.
    static func save(_ draft: CrewDraft, in directory: String, revision: String?, session: String,
                     terminals: @escaping @Sendable () throws -> [CoreTerminal],
                     remote: @escaping @Sendable () -> CrewManifestTransition.Remote = { .unasked },
                     board: @escaping CrewManifestTransition.BoardCheck,
                     stateDirectory: URL = CrewManifestTransition.stateDirectory(),
                     lockWait: TimeInterval = CrewProjectLock.wait) async throws -> Saved {
        let cancellation = ProcessCancellation()
        return try await withTaskCancellationHandler {
            // Unlimited: waiting for the lock must not hold one of this Mac's slots.
            try await BlockingWork.run(limited: false) {
                try saveBlocking(draft, in: directory, revision: revision, session: session, terminals: terminals,
                                 remote: remote, board: board, stateDirectory: stateDirectory, lockWait: lockWait,
                                 cancellation: cancellation)
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func saveBlocking(_ draft: CrewDraft, in directory: String, revision: String?, session: String,
                             terminals: () throws -> [CoreTerminal], remote: () -> CrewManifestTransition.Remote = { .unasked },
                             board: CrewManifestTransition.BoardCheck,
                             stateDirectory: URL, lockWait: TimeInterval = CrewProjectLock.wait,
                             cancellation: ProcessCancellation? = nil,
                             afterManifest: () -> Void = {}) throws -> Saved {
        let root = try CrewManifest.mainRootBlocking(of: directory)
        let commonDirectory = try CrewRoot.commonDirectory(of: root, git: CrewManifest.workspaceGit)
        let lock = try CrewProjectLock(commonDirectory: commonDirectory, wait: lockWait, isCancelled: { cancellation?.isCancelled == true })
        defer { lock.release() }
        let current = try read(root: root)
        guard current.revision == revision else { throw CrewSaveError.changed }
        let rendering = try CrewManifestEditor.render(draft, over: current.text, root: root)
        if let problem = rendering.manifest.generatedPathProblem() { throw CrewSaveError.refused(problem.message) }
        // Everything that can refuse does so before either file is written.
        let options = try CrewClaudeOptionsEditor.render(draft, over: current.sibling, old: rendering.previous,
                                                         new: rendering.manifest)
        var warnings: [String] = []
        if let old = rendering.previous {
            let hosts = CrewHostsStore.load(path: CrewBoardPath.join(commonDirectory, CrewHosts.file))
            warnings = try CrewManifestTransition.check(from: old, to: rendering.manifest, terminals: try terminals(), session: session,
                                                        stateDirectory: stateDirectory, hosts: hosts, remote: remote(), board: board)
        }
        var saved = try write(rendering.text, manifest: rendering.manifest, options: options, over: current, root: root,
                              afterManifest: afterManifest)
        saved.warnings = warnings
        return saved
    }

    /// Replaces the manifest (and the options file, when there are options) of a project whose files are
    /// as `current` says, under its lock: one file or two, as `saveBlocking` and a first save write them.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func write(_ text: String, manifest: CrewManifest, options: String?, over current: Snapshot, root: String,
                      afterManifest: () -> Void = {}) throws -> Saved {
        var sibling = current.sibling
        guard let options else {
            try replace(CrewManifest.file, root: root, expected: current.text, with: text)
            try? removeFile(unfinishedFile, root: root)
            return Saved(root: root, text: text, sibling: sibling,
                         revision: Self.revision(of: text, sibling: sibling), manifest: manifest)
        }
        // Two files cannot be replaced at once. The marker says a save began, so that a start is refused
        // if this stops between them: the options are indexed by role name, and a manifest that renamed
        // or removed roles must never be started with the file as it was.
        try overwrite(unfinishedFile, root: root, with: Self.unfinishedNote)
        try replace(CrewManifest.file, root: root, expected: current.text, with: text)
        afterManifest()
        do {
            try replace(CrewClaudeOptions.file, root: root, expected: current.sibling.text, with: options)
            sibling = .text(options)
        } catch {
            // Back to what was there, so that nothing is saved and no role gets another's options.
            do {
                if let before = current.text {
                    try replace(CrewManifest.file, root: root, expected: text, with: before)
                } else {
                    // A first save: the crew did not exist. Only what this save wrote is removed.
                    guard try readFile(CrewManifest.file, root: root, limit: maxManifestBytes) == Data(text.utf8) else {
                        throw CrewSaveError.refused("\(CrewManifest.file) changed meanwhile")
                    }
                    try removeFile(CrewManifest.file, root: root)
                }
            } catch let restore {
                throw CrewSaveError.refused("Saved \(CrewManifest.file), but not \(CrewClaudeOptions.file) "
                    + "(\(error.localizedDescription)), and could not put \(CrewManifest.file) back "
                    + "(\(restore.localizedDescription)). The crew will not start until a save succeeds: "
                    + "reload, check both files and save again.")
            }
            try? removeFile(unfinishedFile, root: root)
            throw CrewSaveError.refused("Nothing was saved: could not write \(CrewClaudeOptions.file): "
                + "\(error.localizedDescription) Reload and try again.")
        }
        try? removeFile(unfinishedFile, root: root)
        return Saved(root: root, text: text, sibling: sibling,
                     revision: Self.revision(of: text, sibling: sibling), manifest: manifest)
    }

    /// Left in `.herdr` while a save of both files is under way, and when it could not be undone.
    static let unfinishedFile = ".herdr/wooloo-crew.saving"
    static let unfinishedNote = "wooloo began saving crew.toml and wooloo-crew.toml together and did not finish.\n"
        + "A crew is not started while this file exists. Check both files, then save the crew again in wooloo,\n"
        + "or, once both files are right, delete this file.\n"

    /// What a start says when the marker is there.
    static func unfinishedMessage(root: String) -> String {
        "\(CrewBoardPath.join(root, unfinishedFile)) exists: a save of \(CrewManifest.file) and \(CrewClaudeOptions.file) did not "
            + "finish, and the options may not belong to these roles. Check both files and save the crew again in wooloo, "
            + "or, once both files are right, delete \(CrewBoardPath.join(root, unfinishedFile))."
    }

    /// Whether a save of both files was left unfinished: anything at the marker's name counts, a link, a
    /// directory or a file that cannot be read included, so that this never fails open.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func isUnfinished(root: String) -> Bool {
        guard let parent = try? Directory.open(parentOf: unfinishedFile, root: root, creating: false) else { return false }
        defer { parent.close() }
        var status = stat()
        return fstatat(parent.descriptor, parent.name, &status, AT_SYMLINK_NOFOLLOW) == 0
    }

    /// Removes the regular file at `relative` if there is one.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func removeFile(_ relative: String, root: String) throws {
        guard let parent = try Directory.open(parentOf: relative, root: root, creating: false) else { return }
        defer { parent.close() }
        if unlinkat(parent.descriptor, parent.name, 0) != 0 && errno != ENOENT {
            throw CrewSaveError.refused("could not remove \(parent.path): \(String(cString: strerror(errno)))")
        }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func read(root: String) throws -> Snapshot {
        guard let data = try readFile(CrewManifest.file, root: root, limit: maxManifestBytes) else {
            return Snapshot(text: nil, sibling: readSibling(root: root), unfinished: isUnfinished(root: root))
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw CrewSaveError.refused("\(CrewManifest.file): stream did not contain valid UTF-8")
        }
        return Snapshot(text: text, sibling: readSibling(root: root), unfinished: isUnfinished(root: root))
    }

    /// The options file; a file that cannot be read is not an error here, so that the manifest can
    /// still be seen and saved, but nothing is written to it.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func readSibling(root: String) -> Sibling {
        do {
            guard let data = try readFile(CrewClaudeOptions.file, root: root, limit: CrewClaudeOptions.maxBytes) else {
                return .missing
            }
            guard let text = String(data: data, encoding: .utf8) else { return .unreadable("stream did not contain valid UTF-8") }
            return .text(text)
        } catch {
            return .unreadable(reason(of: error.localizedDescription, root: root))
        }
    }

    /// What went wrong with the options file, worded to follow its name (`.herdr/wooloo-crew.toml: …`):
    /// a message that opens with the file's path says it once, and one that names it later uses the
    /// name and not the whole path. The path in a message is the project's as resolved (`/var` is
    /// `/private/var`), and may hold spaces, so it is found by what it must be: the project's path,
    /// resolved first, standing where a path stands in `Directory.problem`'s messages (at the start, or
    /// after a space), or else the absolute path that ends in the file's name.
    static func reason(of message: String, root: String) -> String {
        let name = CrewClaudeOptions.file
        var roots = [root]
        if let resolved = realpath(root, nil) {
            roots.insert(String(cString: resolved), at: 0)
            free(resolved)
        }
        func standsAlone(_ range: Range<String.Index>) -> Bool {
            range.lowerBound == message.startIndex || message[message.index(before: range.lowerBound)] == " "
        }
        var path: Range<String.Index>?
        for base in roots where path == nil {
            let full = (base.hasSuffix("/") ? base : base + "/") + name
            var from = message.startIndex
            while path == nil, let range = message.range(of: full, range: from..<message.endIndex) {
                if standsAlone(range) { path = range }
                from = range.upperBound
            }
        }
        if path == nil, let end = message.range(of: "/" + name) {
            // The first place a path can start that holds the file: the start, or after a space, at a "/".
            var start = message.startIndex
            while start < end.lowerBound {
                if message[start] == "/", standsAlone(start..<message.index(after: start)) { break }
                guard let next = message[start...].firstIndex(of: " ").map({ message.index(after: $0) }) else { return message }
                start = next
            }
            if start < end.lowerBound { path = start..<end.upperBound }
        }
        guard let path else { return message }
        if path.lowerBound == message.startIndex, message[path.upperBound...].hasPrefix(" ") {
            return String(message[message.index(after: path.upperBound)...])
        }
        return message.replacingCharacters(in: path, with: name)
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
