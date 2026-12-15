import XCTest
@testable import wooloo

/// The base setup suggests and checks, with the answers the helper got in the same repositories
/// (woolooTests/Fixtures/CrewInit/init-default-base-*), then with real Git.
final class CrewWorktreeBaseTests: XCTestCase {
    /// A Git that answers `for-each-ref` and `rev-parse @{upstream}` from a table.
    private func git(refs: [String], upstream: String? = nil, remotes: [String] = ["origin"]) -> CrewWorktreeBase.Git {
        { arguments in
            switch arguments.first {
            case "for-each-ref": return refs.joined(separator: "\n")
            case "rev-parse" where arguments.contains("@{upstream}"):
                guard let upstream else { throw WorkspaceFileError.message("no upstream") }
                return upstream
            case "remote": return remotes.joined(separator: "\n")
            default: throw WorkspaceFileError.message("unexpected \(arguments)")
            }
        }
    }

    private func branch(_ name: String) -> String { "refs/remotes/\(name)\t" }
    private func head(_ remote: String, _ target: String) -> String { "refs/remotes/\(remote)/HEAD\trefs/remotes/\(target)" }

    func testTheHelpersDefaultsInTheRepositoriesItWasRunIn() throws {
        let recorded = Dictionary(uniqueKeysWithValues: try CrewInitManifestTests.recorded().compactMap { record -> (String, String)? in
            guard let text = record.manifest, let line = text.split(separator: "\n").first(where: { $0.hasPrefix("base = ") }) else { return nil }
            return (record.name, String(line.dropFirst("base = \"".count).dropLast()))
        })
        // main on origin, working on main with it as upstream; or on a feature branch pushed to origin.
        XCTAssertEqual(CrewWorktreeBase.defaultBase(git(refs: [branch("origin/main")], upstream: "origin/main")), recorded["init-review-default-base"])
        XCTAssertEqual(CrewWorktreeBase.defaultBase(git(refs: [branch("origin/main"), branch("origin/feature")], upstream: "origin/feature")),
                       recorded["init-default-base-feature"])
        // Only master exists.
        XCTAssertEqual(CrewWorktreeBase.defaultBase(git(refs: [branch("origin/master")], upstream: "origin/master")), recorded["init-default-base-master"])
        // origin's recorded default is develop.
        XCTAssertEqual(CrewWorktreeBase.defaultBase(git(refs: [head("origin", "origin/develop"), branch("origin/develop"), branch("origin/main")],
                                                        upstream: "origin/main")),
                       recorded["init-default-base-recorded-head"])
    }

    func testDefaultsFollowTheHelpersOrder() {
        XCTAssertNil(CrewWorktreeBase.defaultBase(git(refs: [])))
        // Any remote branch beats nothing.
        XCTAssertEqual(CrewWorktreeBase.defaultBase(git(refs: [branch("origin/topic")])), "origin/topic")
        // The upstream wins when it is named main on a remote without a recorded default.
        XCTAssertEqual(CrewWorktreeBase.defaultBase(git(refs: [branch("origin/main"), branch("upstream/main")], upstream: "upstream/main")), "upstream/main")
        // A feature upstream does not: origin's main does.
        XCTAssertEqual(CrewWorktreeBase.defaultBase(git(refs: [branch("origin/main"), branch("origin/topic")], upstream: "origin/topic")), "origin/main")
        // A recorded default beats a stale master upstream.
        XCTAssertEqual(CrewWorktreeBase.defaultBase(git(refs: [head("origin", "origin/develop"), branch("origin/develop"), branch("origin/master")],
                                                        upstream: "origin/master")), "origin/develop")
        // A default that no branch backs is skipped.
        XCTAssertEqual(CrewWorktreeBase.defaultBase(git(refs: [head("origin", "origin/gone"), branch("origin/other")])), "origin/other")
    }

    func testBaseChecks() {
        let git: CrewWorktreeBase.Git = { arguments in
            switch arguments.first {
            case "remote": return "origin\nupstream"
            case "check-ref-format": return ""
            default: throw WorkspaceFileError.message("unexpected \(arguments)")
            }
        }
        XCTAssertNil(CrewWorktreeBase.problem(with: "origin/main", git))
        XCTAssertEqual(CrewWorktreeBase.problem(with: "origin", git), "use a configured remote and branch, such as origin/main")
        XCTAssertEqual(CrewWorktreeBase.problem(with: "-o/main", git), "remote and branch names cannot start with -")
        XCTAssertEqual(CrewWorktreeBase.problem(with: "nowhere/main", git), "remote \"nowhere\" is not configured in this repository")
    }

    func testRealGit() throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        try sandbox.sh("""
        git init -q -b main origin.git --bare
        git init -q -b main repo
        cd repo
        git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
        """)
        let repo = sandbox.path("repo")
        let git: CrewWorktreeBase.Git = { arguments in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git", "-C", repo] + arguments
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw WorkspaceFileError.message("git \(arguments) failed") }
            let text = String(decoding: data, as: UTF8.self)
            return text.hasSuffix("\n") ? String(text.dropLast()) : text
        }
        XCTAssertEqual(try CrewWorktreeBase.hasRemote(git), false)
        try sandbox.sh("""
        cd repo
        git remote add origin ../origin.git
        git push -q origin main
        git fetch -q origin
        """)
        XCTAssertEqual(try CrewWorktreeBase.hasRemote(git), true)
        XCTAssertEqual(CrewWorktreeBase.defaultBase(git), "origin/main")
        XCTAssertNil(CrewWorktreeBase.problem(with: "origin/main", git))
        XCTAssertNil(CrewWorktreeBase.problem(with: "origin/release/1.0", git))
        XCTAssertEqual(CrewWorktreeBase.problem(with: "origin/a..b", git), "\"a..b\" is not a valid Git branch name")
        XCTAssertEqual(CrewWorktreeBase.problem(with: "other/main", git), "remote \"other\" is not configured in this repository")
        XCTAssertTrue(CrewWorktreeBase.isKnown("origin/main", git))
        XCTAssertFalse(CrewWorktreeBase.isKnown("origin/missing", git))
        XCTAssertFalse(CrewWorktreeBase.isKnown("origin", git))
    }
}
