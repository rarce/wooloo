import XCTest
@testable import wooloo

/// The native board (`CrewBoardReader` and the parts it is made of) against herdr-crew: the boards
/// of woolooTests/Fixtures/Crew/board, the schemas it writes, and serde_json's and jiff's rules.
final class CrewBoardTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures")
    private static let oneOff = fixtures.appendingPathComponent("CrewBoardOneOff")

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    // MARK: Boards

    /// Every board of the corpus, laid out in a real repository and read through the app's own host
    /// (`CrewManifest`'s parser and path checks, the shared Git runner): the reply is the helper's.
    func testEveryBoardOfTheCorpusReadsAsTheHelperRead() throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let corpus = try CrewBoardCorpus(contentsOf: Self.fixtures.appendingPathComponent("Crew/board/cases.json"))
        XCTAssertGreaterThan(corpus.cases.count, 700)
        let problems = try corpus.differences(
            host: .live, git: { directory, arguments in
                let relative = String(directory.dropFirst(sandbox.base.count + 1))
                try sandbox.sh("git " + arguments.map(WorkspaceFiles.quote).joined(separator: " "), in: relative)
            },
            base: URL(fileURLWithPath: sandbox.base))
        XCTAssertEqual(problems.count, 0, problems.prefix(8).joined(separator: "\n"))
    }

    /// The same boards through the app's entry point: off the main thread, decoded for the view.
    func testTheBoardIsReadOffTheMainThreadAndDecoded() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        try sandbox.sh("mkdir -p repo/.herdr")
        try Data(manifest.utf8).write(to: URL(fileURLWithPath: sandbox.path("repo/.herdr/crew.toml")))
        try Data(board.utf8).write(to: URL(fileURLWithPath: sandbox.path("repo/.herdr/status.json")))
        let root = sandbox.path("repo")
        let ready = try await CrewBoardReader.read(root: root)
        XCTAssertEqual(ready.state, .ready)
        XCTAssertEqual(ready.writer, "wb-lead")
        XCTAssertEqual(ready.content?.sessions.map(\.role), ["wb-lead", "wb-dev"])
        XCTAssertEqual(ready.content?.sessions.last?.next, ["Tests"])
        XCTAssertEqual(ready.content?.owner.urgent, ["Pick a base"])
        XCTAssertEqual(ready.content?.updatedAt, "2026-12-14T13:00:00Z")
        try Data("{".utf8).write(to: URL(fileURLWithPath: root + "/.herdr/status.json"))
        let broken = try await CrewBoardReader.read(root: root)
        XCTAssertEqual(broken.state, .invalid)
        XCTAssertEqual(broken.error, "EOF while parsing an object at line 1 column 1")
        try FileManager.default.removeItem(atPath: root + "/.herdr/crew.toml")
        let none = try await CrewBoardReader.read(root: root)
        XCTAssertEqual(none.state, .noManifest)
    }

    private let manifest = """
        version = 1
        [workspace]
        label = "wb"
        [board]
        tab = "wb-status"
        writer = "wb-lead"
        [[roles]]
        name = "wb-lead"
        prompt = "Lead {{NAME}}."
        [[roles]]
        name = "wb-dev"
        prompt = "Dev {{NAME}}."
        """

    private let board = """
        {"version":1,"updatedAt":"2026-12-14T10:00:00-03:00","updatedBy":"wb-lead",
         "sessions":[{"role":"wb-dev","state":"working","now":"Parsing","next":["Tests"]},
                     {"role":"wb-lead","state":"idle","now":"idle","next":[]}],
         "owner":{"urgent":["Pick a base"],"beforeMain":[],"optional":[]}}
        """

    // MARK: Schemas

    private func parsed(_ text: String) throws -> CrewManifest {
        try CrewManifest.parse(text: text, root: "/tmp/dump-root").get()
    }

    /// The schema and the seeded board of each manifest are the helper's, byte for byte; the
    /// goldens of `start` (what it wrote into the repository) are the same text.
    func testSchemasAndSeedsAreTheHelpers() throws {
        for name in ["base", "inline", "tree", "worktrees", "wiki"] {
            let manifest = try parsed(text(Self.oneOff.appendingPathComponent("\(name).toml")))
            let input = CrewBoardSchema.Input(manifest)
            XCTAssertEqual(
                CrewBoardSchema.generate(input), try text(Self.oneOff.appendingPathComponent("\(name).schema.json")), name)
            XCTAssertEqual(
                CrewBoardSchema.seed(writer: manifest.board.writer, now: "{TIME}"),
                try text(Self.oneOff.appendingPathComponent("\(name).seed.json")), name)
        }
        // What `start` wrote, with the times it normalizes.
        for (golden, name) in [("start", "base"), ("start-inline", "inline")] {
            let written = Self.fixtures.appendingPathComponent("Crew/\(golden)/files-end/.herdr")
            let input = CrewBoardSchema.Input(try parsed(text(Self.oneOff.appendingPathComponent("\(name).toml"))))
            XCTAssertEqual(
                CrewBoardSchema.generate(input).replacingOccurrences(of: "2026-09-25T09:10:00-03:00", with: "{TIME}"),
                try text(written.appendingPathComponent("status.schema.json")), golden)
            XCTAssertEqual(
                CrewBoardSchema.seed(writer: input.writer, now: "{TIME}"), try text(written.appendingPathComponent("status.json")), golden)
        }
    }

    func testTheSeedIsAValidBoard() throws {
        let manifest = try parsed(text(Self.oneOff.appendingPathComponent("worktrees.toml")))
        let seed = CrewBoardSchema.seed(writer: "wt-lead", now: "2026-09-26T10:00:00-03:00")
        let status = try CrewBoardStatus.load(Array(seed.utf8), policy: manifest)
        XCTAssertEqual(status.sessions, [])
        XCTAssertEqual(status.updatedBy, "wt-lead")
        XCTAssertEqual(status.updatedAt.description, "2026-09-26T13:00:00Z")
    }

    // MARK: serde_json and jiff

    /// Seeded mutations of documents, numbers and timestamps, answered by the helper's own
    /// `serde_json 1.0.154` and `jiff 0.2.38`: the values, the messages and their positions.
    func testParsingAndTimestampsAgreeWithTheRustLibraries() throws {
        let corpus = try CrewJSON.parse(Array(Data(contentsOf: Self.oneOff.appendingPathComponent("fuzz.json"))))
        guard case .object(let object) = corpus, case .array(let cases)? = object["cases"] else { return XCTFail("corpus") }
        XCTAssertGreaterThan(cases.count, 4000)
        var differences: [String] = []
        for item in cases {
            guard case .array(let fields) = item, fields.count == 3, case .string(let kind) = fields[0],
                  case .string(let encoded) = fields[1], case .string(let expected) = fields[2],
                  let data = Data(base64Encoded: encoded) else { return XCTFail("case") }
            let bytes = Array(data)
            let actual: String
            if kind == "json" {
                do { actual = "ok:" + (try CrewJSON.parse(bytes)).compact } catch { actual = "err:\(error)" }
            } else if CrewJSON.isValidUTF8(bytes) {
                actual = CrewBoardTimestamp(parsing: String(decoding: bytes, as: UTF8.self)).map { "ok:" + $0.description } ?? "err:"
            } else {
                actual = "err:"
            }
            if actual != expected { differences.append("\(kind) \(String(decoding: bytes, as: UTF8.self).debugDescription)\n  want \(expected)\n  got  \(actual)") }
        }
        XCTAssertEqual(differences.count, 0, differences.prefix(6).joined(separator: "\n"))
    }

    func testFloatsAreWrittenAsSerdeWritesThem() {
        let expected: [(Double, String)] = [
            (0.1, "0.1"), (1, "1.0"), (100000, "100000.0"), (1e15, "1000000000000000.0"), (1e16, "1e+16"), (1e21, "1e+21"),
            (0.00001, "0.00001"), (0.000001, "1e-6"), (1.5e-7, "1.5e-7"), (-0.0, "-0.0"), (123456789.125, "123456789.125"),
            (Double.leastNonzeroMagnitude, "5e-324"), (1.7976931348623157e308, "1.7976931348623157e+308"),
        ]
        for (value, text) in expected { XCTAssertEqual(CrewJSON.format(value), text, "\(value)") }
    }

    func testBytesAreComparedAsRustComparesThem() {
        // Swift's `==` equates canonically equivalent text; the board must not.
        XCTAssertFalse(CrewBoardText.same("\u{212A}", "K"))
        XCTAssertFalse(CrewBoardText.same("e\u{301}", "\u{e9}"))
        var object = CrewJSON.Object()
        object.insert("\u{e9}", .number(.unsigned(1)))
        object.insert("e\u{301}", .number(.unsigned(2)))
        XCTAssertEqual(object.count, 2)
        XCTAssertEqual(object["\u{e9}"], .number(.unsigned(1)))
    }

    func testObjectsBuiltFromPairsKeepTheLastDuplicateInByteOrder() {
        let object = CrewJSON.Object(pairs: [
            ("b", .number(.unsigned(1))), ("a", .number(.unsigned(2))), ("b", .number(.unsigned(3))),
            ("\u{e9}", .null), ("e\u{301}", .bool(true)), ("a", .number(.unsigned(4))),
        ])
        XCTAssertEqual(object.entries.map(\.key), ["a", "b", "e\u{301}", "\u{e9}"])
        XCTAssertEqual(object["a"], .number(.unsigned(4)))
        XCTAssertEqual(object["b"], .number(.unsigned(3)))
        XCTAssertEqual(object["e\u{301}"], .bool(true))
        XCTAssertEqual(object["\u{e9}"], .null)
        XCTAssertEqual(CrewJSON.Object(pairs: []).count, 0)
    }

    func testAnObjectWithManyKeysInRandomOrderIsBuiltQuickly() throws {
        var generator = SystemRandomNumberGenerator()
        var keys = (0..<150_000).map { "k\($0)" }
        keys.shuffle(using: &generator)
        let text = "{" + keys.map { "\"\($0)\":1" }.joined(separator: ",") + "}"
        let start = Date()
        guard case .object(let object) = try CrewJSON.parse(Array(text.utf8)) else { return XCTFail("object") }
        XCTAssertEqual(object.count, 150_000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10, "Building the object must not be quadratic")
    }

    // MARK: Frontmatter depth

    /// Runs `work` on a thread with the 512 KiB stack `BlockingWork` gives its workers.
    private func onSmallStack(_ work: @escaping @Sendable () -> String) -> String {
        final class Box: @unchecked Sendable { var value = "" }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.value = work()
            done.signal()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        done.wait()
        return box.value
    }

    private func frontmatterFailure(_ document: String) -> String {
        onSmallStack {
            do {
                _ = try CrewBoardFrontmatter.parse(document)
                return "parsed"
            } catch { return "\(error)" }
        }
    }

    func testDeepFrontmatterIsRefusedInsteadOfOverflowingTheStack() {
        let limit = CrewBoardFrontmatter.nestingLimit
        let tooDeep = "line 2: nesting is deeper than \(limit) levels"
        // 2,000 `[` on one line, as in a 4 KB now.md.
        XCTAssertEqual(
            frontmatterFailure("---\na: " + String(repeating: "[", count: 2000) + String(repeating: "]", count: 2000) + "\n---\n"),
            tooDeep)
        // `{a: {a: …`
        XCTAssertEqual(
            frontmatterFailure("---\na: " + String(repeating: "{a: ", count: 2000) + String(repeating: "}", count: 2000) + "\n---\n"),
            tooDeep)
        // A flow sequence in a list item.
        XCTAssertEqual(
            frontmatterFailure("---\n- " + String(repeating: "[", count: 2000) + String(repeating: "]", count: 2000) + "\n---\n"),
            tooDeep)
        // 2,500 block levels, each indented one more space.
        let blocks = (0..<2500).map { String(repeating: " ", count: $0) + "a:" }.joined(separator: "\n")
        XCTAssertEqual(frontmatterFailure("---\n" + blocks + "\n---\n"), "line \(limit + 2): nesting is deeper than \(limit) levels")
        let items = (0..<2500).map { String(repeating: " ", count: $0) + "-" }.joined(separator: "\n")
        XCTAssertEqual(frontmatterFailure("---\n" + items + "\n---\n"), "line \(limit + 2): nesting is deeper than \(limit) levels")
    }

    func testFrontmatterJustWithinTheLimitStillParses() throws {
        let limit = CrewBoardFrontmatter.nestingLimit
        // The mapping is one level, so `limit - 1` brackets fit and one more does not.
        let fits = String(repeating: "[", count: limit - 1) + String(repeating: "]", count: limit - 1)
        XCTAssertEqual(frontmatterFailure("---\na: \(fits)\n---\n"), "parsed")
        let over = String(repeating: "[", count: limit) + String(repeating: "]", count: limit)
        XCTAssertEqual(frontmatterFailure("---\na: \(over)\n---\n"), "line 2: nesting is deeper than \(limit) levels")
        let value = try CrewBoardFrontmatter.parse("---\nkey: [1, [2]]\nother:\n  - x: y\n---\nBody").value
        XCTAssertEqual(value.compact, #"{"key":[1,[2]],"other":[{"x":"y"}]}"#)
    }

    // MARK: Memory

    func testMemoryDirectoriesAreNamedAsHerdrCrewNamesThem() throws {
        let cases = try JSONSerialization.jsonObject(
            with: Data(contentsOf: Self.oneOff.appendingPathComponent("memory-dirs.json"))) as? [[String]]
        for entry in try XCTUnwrap(cases) {
            XCTAssertEqual(CrewBoardMemory.directory(for: entry[0], base: "/base"), entry[1], entry[0])
        }
    }

    func testFNVKnownAnswers() {
        let offset: UInt64 = 0xcbf2_9ce4_8422_2325
        XCTAssertEqual(CrewBoardMemory.fnv64(seed: offset, []), 0xcbf2_9ce4_8422_2325)
        XCTAssertEqual(CrewBoardMemory.fnv64(seed: offset, Array("a".utf8)), 0xaf63_dc4c_8601_ec8c)
        XCTAssertEqual(CrewBoardMemory.fnv64(seed: offset, Array("foobar".utf8)), 0x8594_4171_f739_67e8)
    }

    func testTheBaseDirectoryFollowsTheEnvironment() throws {
        func base(_ environment: CrewBoardMemory.Environment) throws -> String { try CrewBoardMemory.baseDirectory(environment) }
        XCTAssertEqual(try base(.init(crewMemoryDir: "/m", xdgDataHome: "/x", home: "/h")), "/m")
        XCTAssertEqual(try base(.init(xdgDataHome: "/x", home: "/h")), "/x/herdr-crew/memory")
        XCTAssertEqual(try base(.init(xdgDataHome: "x", home: "/h")), "/h/.local/share/herdr-crew/memory")
        XCTAssertEqual(try base(.init(crewMemoryDir: "", home: "/h")), "/h/.local/share/herdr-crew/memory")
        XCTAssertThrowsError(try base(.init(crewMemoryDir: "rel", home: "/h"))) {
            XCTAssertEqual(($0 as? CrewBoardMemory.Failure)?.message, "CREW_MEMORY_DIR \"rel\" must be an absolute path")
        }
        XCTAssertThrowsError(try base(.init(home: "h"))) {
            XCTAssertEqual(
                ($0 as? CrewBoardMemory.Failure)?.message,
                "cannot choose an operational memory directory: set HOME or CREW_MEMORY_DIR")
        }
    }

    @MainActor
    func testBoardModelTracksRefreshingAndInvalidPath() async throws {
        let model = CrewBoardModel()
        defer { model.stop() }
        let path = "/tmp/example/.herdr/status.json"
        let invalidPayload = """
            {"version":1,"root":"/tmp/example","crew":"example","supported":true,"exists":true,
             "instances":[],"actions":[],"warnings":[],"roles":[],
             "board":{"state":"invalid","path":"\(path)","error":"Invalid JSON"}}
            """
        let readyPayload = """
            {"version":1,"root":"/tmp/example","crew":"example","supported":true,"exists":true,
             "instances":[],"actions":[],"warnings":[],"roles":[],
             "board":{"state":"ready","path":"\(path)","writer":"lead",
                      "content":{"updatedAt":"2026-12-14T13:00:00Z","sessions":[],
                                 "owner":{"urgent":[],"beforeMain":[],"optional":[]},"recent":[]}}}
            """
        let invalidReply = try JSONDecoder().decode(CrewReply.self, from: Data(invalidPayload.utf8))
        let readyReply = try JSONDecoder().decode(CrewReply.self, from: Data(readyPayload.utf8))

        var returnReady = false
        model.start(identity: ["local", "board", "/tmp/example"]) {
            try await Task.sleep(for: .milliseconds(120))
            return returnReady ? readyReply : invalidReply
        }
        XCTAssertTrue(model.isRefreshing)

        let deadline = Date().addingTimeInterval(3)
        while model.isRefreshing && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(model.isRefreshing)
        XCTAssertNil(model.board)
        XCTAssertEqual(model.invalidPath, path)
        XCTAssertTrue(model.message?.contains("Invalid JSON") == true)

        returnReady = true
        model.refresh()
        XCTAssertTrue(model.isRefreshing)
        let readyDeadline = Date().addingTimeInterval(3)
        while model.isRefreshing && Date() < readyDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(model.isRefreshing)
        XCTAssertNil(model.invalidPath)
        XCTAssertEqual(model.board?.state, .ready)
    }
}
