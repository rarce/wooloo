import Darwin
import Foundation

/// The checkout a Crew command works on, resolved as herdr-crew does. `wooloo-crew` compiles this
/// too, so Git comes in as a function.
enum CrewRoot {
    /// Runs Git in `directory` and returns what it printed, without the final newline.
    typealias Git = (_ directory: String, _ args: [String]) throws -> String

    struct Problem: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    /// The main checkout of the project `directory` belongs to (herdr-crew's `git::main_root`): a
    /// linked worktree maps to its main checkout, a main checkout or a submodule to its own top level.
    static func main(of directory: String, git: Git) throws -> String {
        func canonical(_ path: String) -> String? {
            guard let pointer = realpath(path, nil) else { return nil }
            defer { free(pointer) }
            return String(cString: pointer)
        }
        if (try? git(directory, ["rev-parse", "--is-bare-repository"])) == "true" {
            throw Problem(message: "\(directory) is a bare repository; crew needs a working checkout")
        }
        guard let commonDir = try? git(directory, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) else {
            throw Problem(message: "\(directory) is not inside a git repository")
        }
        let unresolved = Problem(message: "cannot locate the main checkout for \(directory); run crew from the main checkout")
        guard let common = canonical(commonDir) else { throw unresolved }
        let gitDirPath = try git(directory, ["rev-parse", "--path-format=absolute", "--git-dir"])
        guard let gitDir = canonical(gitDirPath) else { throw unresolved }
        // Main checkouts and submodules can keep their metadata somewhere else entirely.
        if gitDir == common { return try git(directory, ["rev-parse", "--show-toplevel"]) }
        // A linked worktree normally has its main checkout beside the shared .git directory;
        // verify it so relocated metadata cannot select an unrelated repository.
        let candidate = (common as NSString).deletingLastPathComponent
        guard let root = try? git(candidate, ["rev-parse", "--show-toplevel"]),
              let rootGitDir = try? git(root, ["rev-parse", "--path-format=absolute", "--git-dir"]),
              canonical(rootGitDir) == common else { throw unresolved }
        return root
    }

    /// The Git directory the main checkout and its worktrees share, where Crew keeps its lock and records.
    static func commonDirectory(of root: String, git: Git) throws -> String {
        try git(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
    }

    /// Git from the caller's `PATH`, for `wooloo-crew`: the app runs its own through `WorkspaceFiles`.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func processGit(_ directory: String, _ args: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-C", directory] + args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Problem(message: "git \(args.joined(separator: " ")) failed")
        }
        let text = String(decoding: data, as: UTF8.self)
        return text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    /// FNV-1a, herdr-crew's short stable key: not a cryptographic hash.
    static func fnv64(_ bytes: some Sequence<UInt8>) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return hash
    }

    /// `fnv64` of the text, as sixteen hex digits.
    static func shortKey(_ text: String) -> String {
        let hex = String(fnv64(text.utf8), radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    /// The project's crew id, stable for its main checkout: herdr-crew's `space_id`.
    static func crewID(root: String) -> String {
        var path = root
        if let pointer = realpath(root, nil) {
            path = String(cString: pointer)
            free(pointer)
        }
        return "crew-" + shortKey(path)
    }
}
