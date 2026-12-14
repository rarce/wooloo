import Foundation
#if canImport(wooloo)
@testable import wooloo
#endif

/// The corpus of woolooTests/Fixtures/Crew/board/cases.json: every board the pinned helper was
/// shown (scripts/crew-fixtures.py, `scenario_board`) with the reply it gave, replayed through
/// `CrewBoardReader` on a real repository. Plain Foundation, so that it also runs without XCTest.
struct CrewBoardCorpus {
    /// What a case sets up, by key; a key can be there with a null value.
    struct Setup {
        let values: CrewJSON.Object

        func has(_ key: String) -> Bool { values[key] != nil }
        func string(_ key: String) -> String? { if case .string(let text)? = values[key] { text } else { nil } }
        func int(_ key: String) -> Int? {
            if case .number(.unsigned(let value))? = values[key] { Int(value) } else { nil }
        }
        func bool(_ key: String) -> Bool? { if case .bool(let value)? = values[key] { value } else { nil } }
        func object(_ key: String) -> CrewJSON.Object? { if case .object(let object)? = values[key] { object } else { nil } }
        func strings(_ key: String) -> [(String, String)] {
            guard let object = object(key) else { return [] }
            var pairs: [(String, String)] = []
            for entry in object.entries {
                if case .string(let text) = entry.value { pairs.append((entry.key, text)) }
            }
            return pairs
        }
    }

    struct Case {
        let manifest: String
        let name: String
        let setup: Setup
        let expected: CrewJSON
    }

    let manifests: [String: String]
    let cases: [Case]

    /// Read with the parser under test: the corpus holds text, such as a byte order mark, that a
    /// platform's JSON reader may normalize away.
    init(contentsOf url: URL) throws {
        guard case .object(let root) = try CrewJSON.parse(Array(try Data(contentsOf: url))),
              case .object(let manifestObject)? = root["manifests"], case .array(let entries)? = root["cases"] else {
            throw CrewJSONError(message: "malformed corpus")
        }
        var manifests: [String: String] = [:]
        for entry in manifestObject.entries {
            if case .string(let text) = entry.value { manifests[entry.key] = text }
        }
        self.manifests = manifests
        cases = entries.map { entry in
            guard case .object(let object) = entry, case .string(let manifest)? = object["manifest"],
                  case .string(let name)? = object["name"], case .object(let setup)? = object["setup"],
                  let board = object["board"] else { fatalError("malformed case") }
            return Case(manifest: manifest, name: name, setup: Setup(values: setup), expected: board)
        }
    }

    /// One scratch checkout reused by every case, as the helper's run reused its own.
    final class Checkout {
        let work: URL
        var repo: URL { work.appendingPathComponent("repo") }
        var home: URL { work.appendingPathComponent("home") }

        init(under base: URL, git: (String, [String]) throws -> Void) throws {
            work = base.appendingPathComponent("board-\(UUID().uuidString.prefix(8))")
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            // The base is itself usually a link (/tmp), so names are canonical from here on.
            try git(repo.path, ["init", "-q"])
        }

        func remove() { try? FileManager.default.removeItem(at: work) }
    }

    /// Lays out `case` in `checkout` as the helper found it.
    func prepare(_ item: Case, in checkout: Checkout) throws {
        let fileManager = FileManager.default
        let repo = checkout.repo, work = checkout.work
        let herdr = repo.appendingPathComponent(".herdr")
        let wiki = work.appendingPathComponent("wiki")
        let pin = repo.appendingPathComponent(".git/herdr-crew-memory-dir")
        for leftover in [herdr, repo.appendingPathComponent("state"), wiki, pin, work.appendingPathComponent("herdr-real"),
                         work.appendingPathComponent("elsewhere.json")] {
            try? fileManager.removeItem(at: leftover)
        }
        let setup = item.setup
        func expand(_ text: String) -> String {
            text.replacingOccurrences(of: "{ROOT}", with: repo.path).replacingOccurrences(of: "{WORK}", with: work.path)
        }
        // A file to point links at, for the cases that need one.
        try Data("{}".utf8).write(to: work.appendingPathComponent("elsewhere.json"))

        let manifestText = setup.string("manifestText") ?? manifests[item.manifest]!
        if !setup.has("noHerdr") {
            if let target = setup.string("herdrSymlinkTo") {
                let real = URL(fileURLWithPath: expand(target))
                try fileManager.createDirectory(at: real, withIntermediateDirectories: true)
                try Data(manifestText.utf8).write(to: real.appendingPathComponent("crew.toml"))
                try fileManager.createSymbolicLink(at: herdr, withDestinationURL: real)
            } else {
                try fileManager.createDirectory(at: herdr, withIntermediateDirectories: true)
                try Data(manifestText.utf8).write(to: herdr.appendingPathComponent("crew.toml"))
            }
        }
        for (path, text) in setup.strings("files") {
            let url = repo.appendingPathComponent(path)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        let board = herdr.appendingPathComponent("status.json")
        if !setup.has("noHerdr"), !setup.has("herdrSymlinkTo") {
            if var text = setup.string("json") {
                if let size = setup.int("padTo") { text += String(repeating: " ", count: size - text.utf8.count) }
                try Data(text.utf8).write(to: board)
            } else if let encoded = setup.string("base64") {
                try Data(base64Encoded: encoded)!.write(to: board)
            } else if setup.bool("directory") == true {
                try fileManager.createDirectory(at: board, withIntermediateDirectories: false)
            } else if let target = setup.string("symlinkTo") {
                try fileManager.createSymbolicLink(at: board, withDestinationURL: URL(fileURLWithPath: expand(target)))
            }
        }

        // Wiki memory.
        if setup.has("now") {
            try fileManager.createDirectory(at: wiki, withIntermediateDirectories: true)
            for (key, file) in [("now", "now.md"), ("log", "log.md")] {
                if let text = setup.string(key) { try Data(text.utf8).write(to: wiki.appendingPathComponent(file)) }
            }
            if let name = setup.string("directory") {
                try fileManager.removeItem(at: wiki.appendingPathComponent(name))
                try fileManager.createDirectory(at: wiki.appendingPathComponent(name), withIntermediateDirectories: false)
            }
            if let name = setup.string("symlink") {
                try fileManager.removeItem(at: wiki.appendingPathComponent(name))
                try fileManager.createSymbolicLink(
                    at: wiki.appendingPathComponent(name), withDestinationURL: work.appendingPathComponent("elsewhere.json"))
            }
        }
        if setup.has("project") {
            let project: String
            if let root = setup.object("project") {
                project = root.count == 0 ? "{}" : "{\"root\":\"\(expand(Setup(values: root).string("root")!))\"}"
            } else {
                project = "{nope"
            }
            try Data(project.utf8).write(to: wiki.appendingPathComponent("project.json"))
        }
        if let target = setup.string("pin") {
            try Data("\(expand(target))\n".utf8).write(to: pin)
        } else if let text = setup.string("pinText") {
            try Data(expand(text).utf8).write(to: pin)
        } else if let target = setup.string("pinSymlinkTo") {
            try fileManager.createSymbolicLink(at: pin, withDestinationURL: URL(fileURLWithPath: expand(target)))
        }
    }

    /// The environment variables that choose the memory base, by case.
    func environment(_ item: Case, in checkout: Checkout) -> CrewBoardMemory.Environment {
        let work = checkout.work.path, home = checkout.home.path
        switch item.setup.string("env") {
        case "env-relative": return .init(crewMemoryDir: "relative", home: home)
        case "env-absolute": return .init(crewMemoryDir: work + "/memory-base", home: home)
        case "xdg": return .init(xdgDataHome: work + "/xdg", home: home)
        case "xdg-relative": return .init(xdgDataHome: "xdg", home: home)
        case "home-only": return .init(home: home)
        case "nothing": return .init(home: "")
        default: return .init(crewMemoryDir: work + "/memory-base", home: home)
        }
    }

    /// The reply with this machine's paths as the corpus writes them.
    func normalized(_ json: CrewJSON, in checkout: Checkout) -> CrewJSON {
        let repo = checkout.repo.path, work = checkout.work.path
        let replacements = [
            (URL(fileURLWithPath: repo).resolvingSymlinksInPath().path, "{ROOT}"), (repo, "{ROOT}"),
            (URL(fileURLWithPath: work).resolvingSymlinksInPath().path, "{WORK}"), (work, "{WORK}"),
        ].sorted { $0.0.count > $1.0.count }
        func text(_ value: String) -> String {
            var value = value
            for (old, new) in replacements { value = value.replacingOccurrences(of: old, with: new) }
            // The app's own manifest parser words an unsupported version without naming the helper
            // that recorded the corpus (CrewManifestTests pins that wording).
            value = value.replacingOccurrences(of: " is not supported by herdr-crew 0.16.1 (", with: " is not supported (")
            // An unpinned wiki directory is named after a hash of the checkout's path.
            return value.replacingOccurrences(of: "/repo-[0-9a-f]{8}\\b", with: "/repo-{HASH}", options: .regularExpression)
        }
        switch json {
        case .string(let value): return .string(text(value))
        case .array(let items): return .array(items.map { normalized($0, in: checkout) })
        case .object(let object):
            var result = CrewJSON.Object()
            for (key, value) in object.entries { result.insert(key, normalized(value, in: checkout)) }
            return .object(result)
        default: return json
        }
    }

    /// Each case's difference from the helper's reply, as text; empty when all agree.
    func differences(host: CrewBoardHost, git: (String, [String]) throws -> Void, base: URL, only: (String) -> Bool = { _ in true })
        throws -> [String]
    {
        let checkout = try Checkout(under: base, git: git)
        defer { checkout.remove() }
        var problems: [String] = []
        for item in cases where only(item.name) {
            try prepare(item, in: checkout)
            var host = host
            host.environment = environment(item, in: checkout)
            host.timeZone = TimeZone(identifier: "UTC")!
            let actual = normalized(CrewBoardReader.read(root: checkout.repo.path, host: host), in: checkout)
            let expected = normalized(item.expected, in: checkout)
            if actual != expected {
                problems.append("\(item.manifest)/\(item.name)\n  expected \(expected.compact.prefix(600))\n  actual   \(actual.compact.prefix(600))")
            }
        }
        return problems
    }
}
