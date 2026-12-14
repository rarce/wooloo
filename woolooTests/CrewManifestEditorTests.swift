import XCTest
@testable import wooloo

/// `CrewManifestEditor` against the pinned helper's saves (woolooTests/Fixtures/Crew, written by
/// scripts/crew-fixtures.py), and on the layouts the helper would rewrite or reformat.
final class CrewManifestEditorTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Crew")

    private func text(_ path: String) throws -> String {
        try String(contentsOf: Self.fixtures.appendingPathComponent(path), encoding: .utf8)
    }

    private func json(_ path: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: Self.fixtures.appendingPathComponent(path))) as? [String: Any], path)
    }

    /// The draft a recorded save sent to the helper.
    private func recordedDraft(_ path: String) throws -> CrewDraft {
        let request = try XCTUnwrap(json(path)["stdin"] as? [String: Any], path)
        let draft = try XCTUnwrap(request["draft"] as? [String: Any], path)
        let roles = try XCTUnwrap(draft["roles"] as? [[String: Any]], path).map {
            CrewDraft.Role(original: $0["original"] as? String, name: $0["name"] as? String ?? "",
                           prompt: $0["prompt"] as? String ?? "")
        }
        return try Self.draft(roles, writer: XCTUnwrap(draft["writer"] as? String, path))
    }

    static func draft(_ roles: [CrewDraft.Role], writer: String) throws -> CrewDraft {
        let reply = #"{"version":1,"root":"/x","crew":"c","supported":true,"roles":[],"instances":[],"actions":[],"warnings":[]}"#
        var draft = try CrewDraft(reply: JSONDecoder().decode(CrewReply.self, from: Data(reply.utf8)))
        draft.roles = roles
        draft.writer = roles.first { $0.name == writer }?.id
        return draft
    }

    private func manifest(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws -> CrewManifest {
        switch CrewManifest.parse(text: text, root: "/x/repo") {
        case .success(let manifest): return manifest
        case .failure(let errors):
            XCTFail(errors.description, file: file, line: line)
            throw errors
        }
    }

    /// The draft that changes nothing.
    private func roles(of text: String) throws -> [CrewDraft.Role] {
        try manifest(text).roles.map { CrewDraft.Role(original: $0.name, name: $0.name, prompt: $0.prompt) }
    }

    private func render(_ roles: [CrewDraft.Role], writer: String? = nil, over text: String) throws -> String {
        let writer = try writer ?? manifest(text).board.writer
        return try CrewManifestEditor.render(Self.draft(roles, writer: writer), over: text, root: "/x/repo").text
    }

    // MARK: The helper's saves

    func testSaveMatchesTheHelper() throws {
        let rendering = try CrewManifestEditor.render(recordedDraft("save/02-save.json"),
                                                      over: text("manifests/base.toml"), root: "/x/repo")
        XCTAssertEqual(rendering.text, try text("save/crew-after-save.toml"))
    }

    func testNewManifestHasTheHelpersDefaults() throws {
        let rendering = try CrewManifestEditor.render(recordedDraft("save-new/01-save.json"), over: nil, root: "/x/repo")
        XCTAssertEqual(rendering.text, try text("save-new/crew-after-save.toml"))
    }

    func testEditsMatchTheHelperByteForByte() throws {
        let before = try text("edit/before.toml")
        for name in ["edit/02-values", "edit/04-reorder", "edit/06-remove", "edit/08-strings"] {
            let rendering = try CrewManifestEditor.render(recordedDraft(name + ".json"), over: before, root: "/x/repo")
            let after = "edit/after-" + name.dropFirst("edit/00-".count) + ".toml"
            XCTAssertEqual(rendering.text, try text(after), name)
        }
    }

    func testStringsAreEncodedAsTomlEditDoes() {
        for (value, expected) in [
            ("plain", #""plain""#), (#"say "hi""#, #"'say "hi"'"#), (#"back\slash"#, #"'back\slash'"#),
            ("it's", #""it's""#), (#"both "a" and 'b'"#, #""""both "a" and 'b'""""#), ("a\nb", "\"\"\"\na\nb\"\"\""),
            ("tab\there", #""tab\there""#), ("bell\u{7}", #""bell\u0007""#), ("", #""""#),
        ] {
            XCTAssertEqual(CrewManifestEditor.encode(value), expected, value)
        }
        XCTAssertEqual(CrewManifestEditor.encode("a\nb", singleLine: true), #""a\nb""#)
        XCTAssertEqual(CrewManifestEditor.encode("a\nb", newline: "\r\n"), "\"\"\"\r\na\nb\"\"\"")
    }

    // MARK: Only what was edited changes

    func testAnUnchangedDraftKeepsEveryByte() throws {
        let directory = Self.fixtures.appendingPathComponent("manifests")
        var checked: [String] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() where name.hasSuffix(".toml") {
            let source = try text("manifests/" + name)
            guard try manifest(source).isEditable else { continue }
            XCTAssertEqual(try render(roles(of: source), over: source), source, name)
            checked.append(name)
        }
        XCTAssertTrue(checked.contains("toml-forms.toml") && checked.contains("inline-roles.toml"), "\(checked)")
    }

    func testEveryEditableManifestCanBeRearranged() throws {
        let directory = Self.fixtures.appendingPathComponent("manifests")
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() where name.hasSuffix(".toml") {
            let source = try text("manifests/" + name)
            guard try manifest(source).isEditable else { continue }
            let old = try roles(of: source)
            let added = CrewDraft.Role(original: nil, name: "new-role", prompt: "Line one.\nLine \"two\".")
            // `render` checks that the result reads as the draft and keeps everything else.
            for draft in [Array(old.reversed()), [added] + old, old + [added], Array(old.dropFirst()) + [added],
                          Array(old.dropLast()) + [added], [added]] where !draft.isEmpty {
                XCTAssertNoThrow(try render(draft, writer: draft[0].name, over: source),
                                 "\(name) \(draft.map(\.name))")
            }
        }
    }

    private static let commented = """
    version = 1
    [workspace]
    label = "c"
    [board]
    tab = "c-status"
    writer = "a" # writes

    # ---- leads ----

    # About a.
    [[roles]]
    name = "a"
    prompt = 'A' # short

    # ---- developers ----

    # About b.
    [[roles]]
    name = "b"
    prompt = 'B'
    # end of b

    [[roles]]
    name = "c"
    prompt = 'C'
    # the end

    """

    func testAPromptEditChangesOnlyItsValue() throws {
        var draft = try roles(of: Self.commented)
        draft[1].prompt = "B again"
        XCTAssertEqual(try render(draft, over: Self.commented),
                       Self.commented.replacingOccurrences(of: "prompt = 'B'", with: "prompt = \"B again\""))
    }

    func testRemovingARoleKeepsTheCommentsSetApartFromIt() throws {
        let draft = try roles(of: Self.commented)
        XCTAssertEqual(try render([draft[0], draft[2]], over: Self.commented), Self.commented.replacingOccurrences(of: """
        # About b.
        [[roles]]
        name = "b"
        prompt = 'B'

        """, with: ""))
        XCTAssertEqual(try render([draft[0], draft[1]], over: Self.commented), Self.commented.replacingOccurrences(of: """
        # end of b

        [[roles]]
        name = "c"
        prompt = 'C'

        """, with: """
        # end of b


        """).replacingOccurrences(of: "# end of b\n\n\n# the end", with: "# end of b\n# the end"))
    }

    func testReorderingMovesEachRoleWithItsOwnCommentsOnly() throws {
        let draft = try roles(of: Self.commented)
        XCTAssertEqual(try render([draft[1], draft[0], draft[2]], over: Self.commented), Self.commented
            .replacingOccurrences(of: "# About a.\n[[roles]]\nname = \"a\"\nprompt = 'A' # short\n", with: "@A@")
            .replacingOccurrences(of: "# About b.\n[[roles]]\nname = \"b\"\nprompt = 'B'\n",
                                  with: "# About a.\n[[roles]]\nname = \"a\"\nprompt = 'A' # short\n")
            .replacingOccurrences(of: "@A@", with: "# About b.\n[[roles]]\nname = \"b\"\nprompt = 'B'\n"))
    }

    func testCarriageReturnsByteOrderMarkAndAMissingFinalNewlineSurvive() throws {
        let source = "\u{FEFF}" + String(Self.commented.replacingOccurrences(of: "# the end\n", with: "# the end")
            .dropLast("\n# the end".count)).replacingOccurrences(of: "\n", with: "\r\n")
        var draft = try roles(of: source)
        draft.swapAt(0, 2)
        draft.append(CrewDraft.Role(original: nil, name: "d", prompt: "D"))
        let result = try render(draft, over: source)
        XCTAssertTrue(result.utf8.starts(with: [0xEF, 0xBB, 0xBF]))
        XCTAssertFalse(result.replacingOccurrences(of: "\r\n", with: "").utf8.contains { $0 == 10 || $0 == 13 })
        XCTAssertEqual(try manifest(result).roles.map(\.name), ["c", "b", "a", "d"])
    }

    func testASubtableSetApartFollowsItsRole() throws {
        let source = """
        version = 1
        [workspace]
        label = "s"

        [[roles]]
        name = "a"
        prompt = "A"

        [board]
        tab = "s-status"
        writer = "a"

        [roles.claude]
        model = "opus"

        [[roles]]
        name = "b"
        prompt = "B"

        """
        let draft = try roles(of: source)
        let result = try manifest(try render([draft[1], draft[0]], over: source))
        XCTAssertEqual(result.roles.map(\.claude.model), [nil, "opus"])
        let added = CrewDraft.Role(original: nil, name: "c", prompt: "C")
        let grown = try manifest(try render([draft[0], added, draft[1]], over: source))
        XCTAssertEqual(grown.roles.map(\.claude.model), ["opus", nil, nil])
    }

    func testInlineRolesStayInline() throws {
        let source = """
        version = 1
        workspace = { label = "i" }
        board = { tab = "i-status", writer = "a" }
        roles = [ # everyone
          # first
          { name = "a", prompt = "A" }, # about a
          { name = "b", prompt = "B", claude = { model = "haiku" } },
        ]

        """
        let draft = try roles(of: source)
        XCTAssertEqual(try render([draft[1], draft[0]], over: source), source.replacingOccurrences(of: """
          # first
          { name = "a", prompt = "A" }, # about a
          { name = "b", prompt = "B", claude = { model = "haiku" } },

        """, with: """
          { name = "b", prompt = "B", claude = { model = "haiku" } },
          # first
          { name = "a", prompt = "A" }, # about a

        """))
        let single = #"roles = [{ name = "a", prompt = "A" }]"# + "\n"
        let compact = "version = 1\nworkspace = { label = \"i\" }\nboard = { tab = \"i-status\", writer = \"a\" }\n" + single
        let added = CrewDraft.Role(original: nil, name: "b", prompt: "B\nmore")
        XCTAssertEqual(try render(roles(of: compact) + [added], over: compact), compact.replacingOccurrences(
            of: #""A" }]"#, with: #""A" }, { name = "b", prompt = "B\nmore" }]"#))
    }

    func testARoleAddedToAForeignKindProjectSaysItRunsClaude() throws {
        let source = """
        version = 1
        kind = "codex"
        [workspace]
        label = "k"
        [board]
        tab = "k-status"
        writer = "a"
        [[roles]]
        name = "a"
        kind = "claude"
        prompt = "A"

        """
        let added = CrewDraft.Role(original: nil, name: "b", prompt: "B")
        XCTAssertEqual(try render(roles(of: source) + [added], over: source),
                       source + "\n[[roles]]\nkind = \"claude\"\nname = \"b\"\nprompt = \"B\"\n")
    }

    // MARK: Refusals

    private func assertRefused(_ message: String, _ roles: [CrewDraft.Role], writer: String, over text: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try render(roles, writer: writer, over: text), file: file, line: line) { error in
            XCTAssertTrue(error.localizedDescription.contains(message), error.localizedDescription, file: file, line: line)
        }
    }

    func testRefusals() throws {
        let draft = try roles(of: Self.commented)
        assertRefused("Role changed or referenced twice", [draft[0], draft[0]], writer: "a", over: Self.commented)
        assertRefused("Role changed or referenced twice",
                      [CrewDraft.Role(original: "gone", name: "a", prompt: "A")], writer: "a", over: Self.commented)
        assertRefused("must match", [CrewDraft.Role(original: "a", name: "Not A", prompt: "A")], writer: "Not A",
                      over: Self.commented)
        assertRefused("is not a role", draft, writer: "nobody", over: Self.commented)
        assertRefused("roles[] is empty", [], writer: "a", over: Self.commented)
        let codex = try text("rejected/read-only-codex-role.toml")
        assertRefused("Codex roles", [CrewDraft.Role(original: "fx-lead", name: "fx-lead", prompt: "A")],
                      writer: "fx-lead", over: codex)
    }
}
