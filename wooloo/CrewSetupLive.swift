import Foundation

extension CrewIgnoreGit {
    /// Git for the project at `root`, on this Mac: the shared local Git runner. Call it inside `BlockingWork`.
    static func live(root: String) -> CrewIgnoreGit {
        let location = WorkspaceFileLocation(machine: nil, session: "", workspaceID: "", workspaceLabel: "", root: root)
        return CrewIgnoreGit(
            checkIgnore: { paths in
                guard let git = WorkspaceFiles.localGit else {
                    throw WorkspaceFileError.message("Git is not installed. Install Git to use repository features.")
                }
                // Exit status 1 only means that no path is ignored; the answer is still on stdout.
                let script = "\"$@\"; status=$?; [ \"$status\" -le 1 ]"
                return try WorkspaceFiles.run(
                    "/bin/sh",
                    ["-c", script, "sh", git, "-C", root, "check-ignore", "--no-index", "--verbose", "--non-matching",
                     "--stdin", "-z"],
                    environment: ["GIT_TERMINAL_PROMPT": "0"], input: paths, limit: 1 << 20, label: "git check-ignore")
            },
            listFiles: { paths in
                try WorkspaceFiles.git(location, ["ls-files", "-z", "--"] + paths, limit: 1 << 20)
            })
    }
}

extension CrewSetupGit {
    /// Git for the project at `root`, on this Mac. Call it inside `BlockingWork`.
    static func live(root: String) -> CrewSetupGit {
        CrewSetupGit(ignore: .live(root: root), run: { try CrewBoardHost.live.git(root, $0) })
    }
}

extension CrewSetupServices {
    /// This Mac's Git and files, and the `claude` found on it.
    static let live = CrewSetupServices(
        context: { root in
            try await BlockingWork.run {
                let main = try CrewManifest.mainRootBlocking(of: root)
                let git = CrewSetupGit.live(root: main).run
                let hasRemote = (try? CrewWorktreeBase.hasRemote(git)) ?? false
                return CrewSetupContext(folder: (main as NSString).lastPathComponent, hasRemote: hasRemote,
                                        defaultBase: hasRemote ? CrewWorktreeBase.defaultBase(git) : nil)
            }
        },
        checkBase: { root, base in
            let result = try? await BlockingWork.run {
                let git = CrewSetupGit.live(root: try CrewManifest.mainRootBlocking(of: root)).run
                if let problem = CrewWorktreeBase.problem(with: base, git) {
                    return CrewSetupBaseStatus(base: base, problem: problem, known: false)
                }
                return CrewSetupBaseStatus(base: base, problem: nil, known: CrewWorktreeBase.isKnown(base, git))
            }
            return result ?? CrewSetupBaseStatus(base: base, problem: "Could not ask Git about \(base)", known: false)
        },
        preview: { setup, root in
            try await BlockingWork.run {
                try CrewSetupWriter.preview(setup, in: root, git: { CrewSetupGit.live(root: $0) })
            }
        },
        create: { setup, root in
            try await CrewSetupWriter.create(setup, in: root, git: { CrewSetupGit.live(root: $0) })
        },
        claude: { required, refresh in
            refresh ? await CrewClaudeAvailability.checkAgain(required: required)
                : await CrewClaudeAvailability.current(required: required)
        })
}
