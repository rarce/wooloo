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
