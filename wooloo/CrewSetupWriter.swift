import Foundation

/// Git for the project at hand: what the `.gitignore` check asks, and plain commands for the base.
struct CrewSetupGit: Sendable {
    var ignore: CrewIgnoreGit
    var run: CrewWorktreeBase.Git
}

/// Creates a crew from the setup assistant's choices, as `herdr-crew init` does and under the same
/// project lock a save takes: `.herdr/crew.toml` (and `wooloo-crew.toml` only when the models profile sets
/// an option herdr-crew does not read), then the `.gitignore` rules. Nothing is overwritten: a project that
/// has a manifest, or an options file without one, is refused.
enum CrewSetupWriter {
    /// What the setup would write, for the assistant to show before anything is.
    struct Preview: Equatable, Sendable {
        let rendering: CrewInitManifest.Rendering
        /// What would be appended to `.gitignore`; empty when nothing is missing or none was asked for.
        let gitignoreAddition: String
        /// The warning when existing rules ignore `crew.toml`.
        let warning: String?
        /// Why `.gitignore` cannot be updated; the crew can still be created.
        let gitignoreProblem: String?
        /// The flags `claude` must list for the crew this renders, as the plan counts them.
        let requiredFlags: Set<String>
    }

    /// A crew.toml is there already: someone, or another window, made one while the assistant was open.
    struct AlreadyExists: LocalizedError, Equatable, Sendable {
        let path: String
        var errorDescription: String? { "\(path) already exists; edit it directly. Setup never overwrites it" }
    }

    struct Created: Equatable, Sendable {
        enum Ignore: Equatable, Sendable {
            /// The assistant was asked not to touch `.gitignore`.
            case skipped
            /// Every rule was already there.
            case current
            /// The text appended.
            case updated(String)
            /// The crew was created, but `.gitignore` was not updated: the message says what to do.
            case failed(String)
        }

        let saved: CrewManifestStore.Saved
        let ignore: Ignore
        let warning: String?
    }

    /// Largest `.gitignore` that is read.
    static let maxGitignoreBytes = 8 << 20
    static let gitignore = ".gitignore"

    /// What creating the crew in the project holding `directory` would write. Reads `.gitignore` and asks
    /// Git, but takes no lock and writes nothing.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func preview(_ setup: CrewSetup, in directory: String, git: (String) -> CrewSetupGit) throws -> Preview {
        let root = try CrewManifest.mainRootBlocking(of: directory)
        let rendering = try CrewInitManifest.render(setup, root: root)
        if let problem = rendering.manifest.generatedPathProblem() { throw CrewSaveError.refused(problem.message) }
        try checkBase(setup, git: git(root).run)
        var contents: String?
        var problem: String?
        if setup.ignore {
            do { contents = try readGitignore(root: root) } catch { problem = error.localizedDescription }
        }
        let check = CrewIgnoreRules.check(contents: contents ?? "", worktrees: setup.base != nil,
                                          ignore: setup.ignore && problem == nil, git: git(root).ignore)
        return Preview(rendering: rendering, gitignoreAddition: check.addition, warning: check.warning,
                       gitignoreProblem: problem, requiredFlags: requiredFlags(of: rendering))
    }

    /// The flags the plan will count for the crew `rendering` makes, from the same function: what the
    /// assistant says of `claude` and what the plan warns of cannot differ.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func requiredFlags(of rendering: CrewInitManifest.Rendering) -> Set<String> {
        let manifest = rendering.manifest
        let options = rendering.options.map { text in
            CrewClaudeOptions.make(CrewClaudeOptions.parse(text, roleNames: Set(manifest.roles.map(\.name))).source, manifest: manifest)
        } ?? CrewClaudeOptions.make(CrewClaudeOptions.Source(), manifest: manifest)
        return CrewClaudeAvailability.requiredFlags(manifest: manifest, options: options)
    }

    /// Creates the crew of `setup` in the project holding `directory`. Cancelling the task stops the wait
    /// for the project's lock.
    static func create(_ setup: CrewSetup, in directory: String, git: @escaping @Sendable (String) -> CrewSetupGit,
                       lockWait: TimeInterval = CrewProjectLock.wait) async throws -> Created {
        let cancellation = ProcessCancellation()
        return try await withTaskCancellationHandler {
            // Unlimited: waiting for the lock must not hold one of this Mac's slots.
            try await BlockingWork.run(limited: false) {
                try createBlocking(setup, in: directory, git: git, lockWait: lockWait, cancellation: cancellation)
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func createBlocking(_ setup: CrewSetup, in directory: String, git: (String) -> CrewSetupGit,
                               lockWait: TimeInterval = CrewProjectLock.wait,
                               cancellation: ProcessCancellation? = nil) throws -> Created {
        let root = try CrewManifest.mainRootBlocking(of: directory)
        let rendering = try CrewInitManifest.render(setup, root: root)
        if let problem = rendering.manifest.generatedPathProblem() { throw CrewSaveError.refused(problem.message) }
        try checkBase(setup, git: git(root).run)
        let lock = try CrewProjectLock(root: root, wait: lockWait, cancellation: cancellation)
        defer { lock.release() }
        let current = try CrewManifestStore.read(root: root)
        guard current.text == nil else {
            throw AlreadyExists(path: CrewBoardPath.join(root, CrewManifest.file))
        }
        // The options are indexed by role name: a file left from another crew would give these roles its options.
        guard current.sibling == .missing else {
            throw CrewSaveError.refused("\(CrewBoardPath.join(root, CrewClaudeOptions.file)) exists without a \(CrewManifest.file). "
                + "Check it, or remove it, before creating a crew")
        }
        let saved = try CrewManifestStore.write(rendering.text, manifest: rendering.manifest, options: rendering.options,
                                                over: current, root: root)
        // The crew exists from here on: a failure below must not make the assistant say it was not created.
        var ignore = Created.Ignore.skipped
        var warning: String?
        do {
            let contents = setup.ignore ? try readGitignore(root: root) : nil
            let check = CrewIgnoreRules.check(contents: contents ?? "", worktrees: setup.base != nil,
                                              ignore: setup.ignore, git: git(root).ignore)
            warning = check.warning
            if setup.ignore {
                if check.addition.isEmpty {
                    ignore = .current
                } else {
                    // A new file takes the old one's place, as every save here does: it keeps the mode, but not the
                    // inode (a hard link to `.gitignore` is split) nor ACLs and extended attributes, which the
                    // helper's append in place keeps.
                    try CrewManifestStore.replace(gitignore, root: root, expected: contents, with: (contents ?? "") + check.addition)
                    ignore = .updated(check.addition)
                }
            }
        } catch {
            ignore = .failed("Created \(CrewManifest.file), but could not update \(gitignore): \(error.localizedDescription). "
                + "Add the generated-file rules by hand")
        }
        return Created(saved: saved, ignore: ignore, warning: warning)
    }

    /// Refuses a base the writer cannot start worktrees from, whatever the caller checked: a remote that does
    /// not exist, a name Git does not accept. Offline, as the helper's `validate_base`.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func checkBase(_ setup: CrewSetup, git: CrewWorktreeBase.Git) throws {
        guard let base = setup.base else { return }
        guard try CrewWorktreeBase.hasRemote(git) else { throw CrewSaveError.refused(CrewWorktreeBase.noRemote) }
        if let problem = CrewWorktreeBase.problem(with: base, git) { throw CrewSaveError.refused(problem) }
    }

    /// The text of the project's `.gitignore`; nil when there is none.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func readGitignore(root: String) throws -> String? {
        let data: Data?
        do { data = try CrewManifestStore.readFile(gitignore, root: root, limit: maxGitignoreBytes) } catch {
            throw CrewSaveError.refused("\(gitignore) is not a regular file; add the generated-file rules by hand "
                + "(\(error.localizedDescription))")
        }
        guard let data else { return nil }
        guard let text = String(data: data, encoding: .utf8) else {
            throw CrewSaveError.refused("\(gitignore): stream did not contain valid UTF-8")
        }
        return text
    }
}
