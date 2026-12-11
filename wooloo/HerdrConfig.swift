import Foundation

struct HerdrConfigReloadResult: Sendable {
    enum Status: String, Sendable { case applied, partial, failed }
    let status: Status
    let diagnostics: [String]
}

enum HerdrConfigError: LocalizedError {
    case changedOnDisk
    case herdrUnavailable
    case validation(String)

    var errorDescription: String? {
        switch self {
        case .changedOnDisk: return "config.toml changed outside wooloo. Reload it before saving."
        case .herdrUnavailable: return "The Herdr executable was not found; configuration cannot be validated."
        case .validation(let message): return message
        }
    }
}

enum HerdrConfigFile {
    /// Herdr's `config.toml`, which wooloo shares with the TUI. On a Mac with no Herdr TUI at all
    /// (a herdr-core-only setup), shortcuts, theme and sounds live in wooloo's own copy instead,
    /// which is saved without Herdr's validation or reload (docs/proposals/herdr-core-backend.md, §10).
    static var url: URL {
        if let override = ProcessInfo.processInfo.environment["HERDR_CONFIG_PATH"], !override.isEmpty {
            return URL(fileURLWithPath: override).standardizedFileURL
        }
        let herdr = herdrURL
        if FileManager.default.fileExists(atPath: herdr.path) || herdrAvailable { return herdr }
        return woolooURL
    }

    static var herdrURL: URL { HerdrRuntimePaths.configRoot.appendingPathComponent("config.toml") }
    /// wooloo's own settings, used only while no Herdr TUI is installed.
    static var woolooURL: URL { HerdrRuntimePaths.supportRoot.appendingPathComponent("config.toml") }
    static var herdrAvailable: Bool {
        WorkspaceFiles.herdrCandidates.contains(where: FileManager.default.isExecutableFile(atPath:))
    }
    /// Whether `url` is wooloo's own settings file rather than Herdr's.
    static func isWoolooOwned(_ url: URL) -> Bool { url.standardizedFileURL == woolooURL.standardizedFileURL }

    static func read(at url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        return try String(contentsOf: url, encoding: .utf8)
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    static func validate(_ text: String, beside url: URL? = nil) throws {
        guard let executable = WorkspaceFiles.herdrCandidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw HerdrConfigError.herdrUnavailable
        }
        let copy = try checkCopy(of: text, beside: url)
        defer { try? FileManager.default.removeItem(at: copy) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["config", "check"]
        var environment = ProcessInfo.processInfo.environment
        environment["HERDR_CONFIG_PATH"] = copy.path
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        // As in `WorkspaceFiles.run`: `waitUntilExit()` can notice the exit 60–140 ms late.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        exited.wait()
        guard process.terminationStatus == 0 else {
            let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw HerdrConfigError.validation(message?.isEmpty == false ? message! : "Herdr rejected config.toml")
        }
    }

    /// Herdr resolves relative paths, such as sound files, beside the file it checks, so the copy
    /// goes next to config.toml, and in the temporary folder only when it cannot be written there.
    private static func checkCopy(of text: String, beside url: URL?) throws -> URL {
        if let url {
            let beside = url.deletingLastPathComponent()
                .appendingPathComponent(".\(url.lastPathComponent).check-\(UUID().uuidString)")
            do {
                try createPrivately(text, at: beside)
                return beside
            } catch {}
        }
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("wooloo-config-\(UUID().uuidString).toml")
        try createPrivately(text, at: temporary)
        return temporary
    }

    /// Creates a file that did not exist, readable by this user only.
    private static func createPrivately(_ text: String, at url: URL) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    static func save(_ text: String, original: String, at url: URL) throws {
        guard try read(at: url) == original else { throw HerdrConfigError.changedOnDisk }
        // wooloo's own copy has no Herdr to check it; the settings screens write known keys.
        if !(isWoolooOwned(url) && !herdrAvailable) { try validate(text, beside: url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Saves a validated config and asks the running session to reload it. Returns what to
    /// tell the user; a session that cannot reload does not undo the save.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    static func saveAndReload(_ text: String, original: String, at url: URL,
                              socketPath: String, session: String) throws -> String {
        try save(text, original: original, at: url)
        if isWoolooOwned(url) { return "Saved wooloo's settings. No Herdr TUI is installed, so no session reloads." }
        do {
            return try reloadServer(socketPath: socketPath)
        } catch {
            return "Saved config.toml, but \(session) could not reload: \(error.localizedDescription)"
        }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    static func reloadServer(socketPath: String) throws -> String {
        let result = try reloadResult(socketPath: socketPath)
        let details = result.diagnostics.joined(separator: "\n")
        switch result.status {
        case .applied: return "Saved and reloaded the selected Herdr session."
        case .partial: return "Saved; some settings need a restart. \(details)"
        case .failed: return "Saved, but Herdr could not apply the config. \(details)"
        }
    }

    @available(*, noasync, message: "Call inside BlockingWork.run")
    static func reloadResult(socketPath: String) throws -> HerdrConfigReloadResult {
        let data = try HerdrSocket.request(path: socketPath, method: "server.reload_config")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any] else {
            throw HerdrConfigError.validation("Unexpected response from Herdr reload")
        }
        let diagnostics = result["diagnostics"] as? [String] ?? []
        guard let raw = result["status"] as? String, let status = HerdrConfigReloadResult.Status(rawValue: raw) else {
            throw HerdrConfigError.validation("Unexpected response from Herdr reload")
        }
        return HerdrConfigReloadResult(status: status, diagnostics: diagnostics)
    }
}

/// One guided change: what a field set, so it can be saved on its own and replayed onto a newer file.
struct HerdrConfigEdit: Equatable, Sendable {
    enum Value: Equatable, Sendable {
        case string(String), bool(Bool), integer(Int), bindings([String]), removed
    }

    let section: String
    let key: String
    let value: Value
    var path: String { section + "." + key }

    func apply(to document: inout HerdrConfigDocument) {
        switch value {
        case .string(let value): document.setString(value, section: section, key: key)
        case .bool(let value): document.setBool(value, section: section, key: key)
        case .integer(let value): document.setInteger(value, section: section, key: key)
        case .bindings(let values): document.setBindings(values, key: key)
        case .removed: document.remove(section: section, key: key)
        }
    }

    static func applying(_ edits: [Self], to text: String) -> String {
        var document = HerdrConfigDocument(text: text)
        for edit in edits { edit.apply(to: &document) }
        return document.text
    }
}

/// A refused save in plain words, with the key or line it points at when Herdr names one.
struct HerdrConfigIssue: Equatable, Sendable {
    /// Herdr's `config check` refused the file, as opposed to a failure to reach or write it.
    let isRejection: Bool
    let summary: String
    /// Everything that came back.
    let details: String
    let line: Int?
    /// `section.key` paths the output points at, the most precise first.
    let paths: [String]

    private static let keyPattern = try! NSRegularExpression(
        pattern: #"(?<![\w./-])(?:keys|terminal|worktrees|server|theme|ui)(?:\.[A-Za-z0-9_-]+)+"#)

    /// `text` is the configuration that was checked, to find what a line number refers to.
    init(output: String, text: String, isRejection: Bool = false) {
        details = output.trimmingCharacters(in: .whitespacesAndNewlines)
        // Over SSH, other messages can precede Herdr's own.
        let marker = details.range(of: "config: issues found")
        self.isRejection = isRejection || marker != nil
        let body = marker.map { String(details[$0.upperBound...]) } ?? details
        let prose = body.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            // Not the excerpt under a parse error: "  |", "2 | key = value", "  |   ^".
            .filter { !$0.isEmpty && $0.range(of: #"^\d*\s*\|"#, options: .regularExpression) == nil }
            // A missing file's resolved path names Herdr's temporary copy.
            .map { $0.components(separatedBy: " resolves to ")[0] }
        let reported = body.range(of: #"\bline \d+"#, options: .regularExpression)
            .flatMap { Int(body[$0].dropFirst("line ".count)) }
        let document = HerdrConfigDocument(text: text)
        let reportedPath = reported.flatMap { document.path(atLine: $0) }
        var paths = reportedPath.map { [$0] } ?? []
        for line in prose {
            for match in Self.keyPattern.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                if let range = Range(match.range, in: line), !paths.contains(String(line[range])) {
                    paths.append(String(line[range]))
                }
            }
        }
        self.paths = paths
        line = reported ?? paths.first.flatMap { document.line(of: $0) }
        if let parse = prose.firstIndex(where: { $0.contains("TOML parse error at line ") }) {
            let reason = prose[(parse + 1)...].filter { $0 != "; using defaults" }.joined(separator: ", ")
            let place = reportedPath ?? reported.map { "Line \($0)" } ?? "config.toml"
            summary = reason.isEmpty ? "\(place) could not be read." : "\(place): \(reason)"
        } else {
            // Herdr adds what it would do instead after a semicolon.
            summary = prose.first.map { $0.components(separatedBy: "; ")[0] } ?? "Herdr rejected config.toml"
        }
    }
}

/// Edits one scalar in a TOML section while keeping unrelated tables and comments intact.
struct HerdrConfigDocument {
    var text: String

    func scalar(section: String, key: String) -> String? {
        let lines = text.components(separatedBy: "\n")
        guard let range = sectionRange(section, in: lines) else { return nil }
        guard let line = lines[range].first(where: { assignment($0, key: key) }) else { return nil }
        let raw = line.split(separator: "=", maxSplits: 1).last.map(String.init) ?? ""
        return valueWithoutComment(raw).trimmingCharacters(in: .whitespaces)
    }

    func string(section: String, key: String, default fallback: String) -> String {
        guard let raw = scalar(section: section, key: key), raw.hasPrefix("\"") else { return fallback }
        if let data = "[\(raw)]".data(using: .utf8),
           let decoded = try? JSONSerialization.jsonObject(with: data) as? [String],
           let value = decoded.first { return value }
        return fallback
    }

    func bool(section: String, key: String, default fallback: Bool) -> Bool {
        switch scalar(section: section, key: key) {
        case "true": return true
        case "false": return false
        default: return fallback
        }
    }

    func integer(section: String, key: String, default fallback: Int) -> Int {
        Int(scalar(section: section, key: key) ?? "") ?? fallback
    }

    func bindings(_ key: String, default fallback: [String]) -> [String] {
        let lines = text.components(separatedBy: "\n")
        guard let range = sectionRange("keys", in: lines),
              let index = range.first(where: { assignment(lines[$0], key: key) }) else { return fallback }
        let raw = lines[index].split(separator: "=", maxSplits: 1).last.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        if raw.hasPrefix("[") {
            let end = arrayEnd(startingAt: index, in: lines) ?? index
            let value = ([raw] + (end > index ? Array(lines[(index + 1)...end]) : [])).joined(separator: "\n")
            return quotedStrings(in: value) ?? fallback
        }
        if raw.hasPrefix("'") {
            let literal = valueWithoutComment(raw).trimmingCharacters(in: .whitespaces)
            if literal.count >= 2, literal.hasSuffix("'") {
                return [String(literal.dropFirst().dropLast())]
            }
        }
        return [string(section: "keys", key: key, default: "")]
    }

    /// What follows `key =` as written, including the lines of a multi-line array.
    func rawValue(section: String, key: String) -> String? {
        let lines = text.components(separatedBy: "\n")
        guard let range = sectionRange(section, in: lines),
              let index = range.first(where: { assignment(lines[$0], key: key) }),
              let equals = lines[index].firstIndex(of: "=") else { return nil }
        let end = arrayEnd(startingAt: index, in: lines) ?? index
        let first = String(lines[index][lines[index].index(after: equals)...])
        return ([first] + (end > index ? Array(lines[(index + 1)...end]) : []))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
    }

    /// The 1-based line that sets a `section.key` path.
    func line(of path: String) -> Int? {
        guard let dot = path.lastIndex(of: ".") else { return nil }
        let lines = text.components(separatedBy: "\n")
        let key = String(path[path.index(after: dot)...])
        return sectionRange(String(path[..<dot]), in: lines)?
            .first { assignment(lines[$0], key: key) }
            .map { $0 + 1 }
    }

    /// The `section.key` a 1-based line belongs to, also inside a multi-line array.
    func path(atLine line: Int) -> String? {
        let lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(line - 1) else { return nil }
        var key: String?
        for index in stride(from: line - 1, through: 0, by: -1) {
            let content = lines[index].trimmingCharacters(in: .whitespaces)
            if let section = tableName(content) { return key.map { section + "." + $0 } }
            if content.hasPrefix("#") {
                if index == line - 1 { return nil }
            } else if key == nil, let equals = content.firstIndex(of: "=") {
                key = content[..<equals].trimmingCharacters(in: .whitespaces)
            }
        }
        return key
    }

    /// The name in a `[section]` header line.
    private func tableName(_ line: String) -> String? {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
        let rest = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
        guard rest.isEmpty || rest.hasPrefix("#") else { return nil }
        return String(line[line.index(after: line.startIndex)..<close])
    }

    /// Writes a TOML basic string. JSON escapes are valid TOML except `\/`, which is turned off.
    mutating func setString(_ value: String, section: String, key: String) {
        let data = try! JSONSerialization.data(withJSONObject: [value], options: [.fragmentsAllowed, .withoutEscapingSlashes])
        let quoted = String(data: data, encoding: .utf8)!.dropFirst().dropLast()
        set(String(quoted), section: section, key: key)
    }

    mutating func setBool(_ value: Bool, section: String, key: String) {
        set(value ? "true" : "false", section: section, key: key)
    }

    mutating func setInteger(_ value: Int, section: String, key: String) {
        set(String(value), section: section, key: key)
    }

    mutating func setBindings(_ values: [String], key: String) {
        let data = try! JSONSerialization.data(withJSONObject: values, options: .withoutEscapingSlashes)
        let array = String(data: data, encoding: .utf8)!
        if values.count == 1 {
            setString(values[0], section: "keys", key: key)
        } else {
            set(array, section: "keys", key: key)
        }
    }

    /// Removes `key` from `section`, including a multi-line array value.
    mutating func remove(section: String, key: String) {
        var lines = text.components(separatedBy: "\n")
        guard let range = sectionRange(section, in: lines),
              let index = range.first(where: { assignment(lines[$0], key: key) }) else { return }
        let end = arrayEnd(startingAt: index, in: lines) ?? index
        lines.removeSubrange(index...end)
        text = lines.joined(separator: "\n")
    }

    private mutating func set(_ value: String, section: String, key: String) {
        var lines = text.components(separatedBy: "\n")
        if let range = sectionRange(section, in: lines) {
            if let index = range.first(where: { assignment(lines[$0], key: key) }) {
                let end = arrayEnd(startingAt: index, in: lines) ?? index
                let suffix = commentSuffix(lines[index].split(separator: "=", maxSplits: 1).last.map(String.init) ?? "")
                lines[index] = "\(key) = \(value)\(suffix)"
                if end > index { lines.removeSubrange((index + 1)...end) }
            } else {
                lines.insert("\(key) = \(value)", at: range.upperBound)
            }
        } else {
            let childIndex = lines.firstIndex {
                let header = $0.trimmingCharacters(in: .whitespaces)
                return header.hasPrefix("[\(section).") || header.hasPrefix("[[\(section).")
            }
            if let childIndex {
                lines.insert(contentsOf: ["[\(section)]", "\(key) = \(value)", ""], at: childIndex)
            } else {
                while lines.last == "" { lines.removeLast() }
                if !lines.isEmpty { lines.append("") }
                lines += ["[\(section)]", "\(key) = \(value)"]
            }
        }
        text = lines.joined(separator: "\n") + (lines.last == "" ? "" : "\n")
    }

    private func sectionRange(_ section: String, in lines: [String]) -> Range<Int>? {
        guard let start = lines.firstIndex(where: {
            let header = $0.trimmingCharacters(in: .whitespaces)
            return header == "[\(section)]" || header.hasPrefix("[\(section)] #")
        }) else {
            return nil
        }
        let end = lines[(start + 1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") }) ?? lines.count
        return (start + 1)..<end
    }

    private func assignment(_ line: String, key: String) -> Bool {
        guard let equals = line.firstIndex(of: "=") else { return false }
        return line[..<equals].trimmingCharacters(in: .whitespaces) == key
    }

    private func valueWithoutComment(_ value: String) -> String {
        var inString = false
        var escaped = false
        for index in value.indices {
            let character = value[index]
            if character == "\\" && inString && !escaped { escaped = true; continue }
            if character == "\"" && !escaped { inString.toggle() }
            if character == "#" && !inString { return String(value[..<index]) }
            escaped = false
        }
        return value
    }

    private func commentSuffix(_ value: String) -> String {
        let withoutValue = value.dropFirst(valueWithoutComment(value).count)
        return withoutValue.isEmpty ? "" : " " + withoutValue.trimmingCharacters(in: .whitespaces)
    }

    private func arrayEnd(startingAt start: Int, in lines: [String]) -> Int? {
        guard let equals = lines[start].firstIndex(of: "=") else { return nil }
        let first = String(lines[start][lines[start].index(after: equals)...])
            .trimmingCharacters(in: .whitespaces)
        guard first.hasPrefix("[") else { return nil }
        var depth = 0
        var quote: Character?
        var escaped = false
        for index in start..<lines.count {
            let characters = index == start ? first : lines[index]
            for character in characters {
                if let current = quote {
                    if character == "\\" && current == "\"" && !escaped { escaped = true; continue }
                    if character == current && !escaped { quote = nil }
                    escaped = false
                    continue
                }
                if character == "#" { break }
                if character == "\"" || character == "'" { quote = character; continue }
                if character == "[" { depth += 1 }
                if character == "]" {
                    depth -= 1
                    if depth == 0 { return index }
                }
            }
        }
        return nil
    }

    private func quotedStrings(in array: String) -> [String]? {
        var values: [String] = []
        var index = array.startIndex
        while index < array.endIndex {
            let character = array[index]
            if character == "#" {
                while index < array.endIndex, array[index] != "\n" {
                    index = array.index(after: index)
                }
                continue
            }
            guard character == "\"" || character == "'" else {
                index = array.index(after: index)
                continue
            }
            let quote = character
            let start = index
            index = array.index(after: index)
            var escaped = false
            while index < array.endIndex {
                let current = array[index]
                if current == "\\" && quote == "\"" && !escaped {
                    escaped = true
                    index = array.index(after: index)
                    continue
                }
                if current == quote && !escaped { break }
                escaped = false
                index = array.index(after: index)
            }
            guard index < array.endIndex else { return nil }
            let raw = String(array[start...index])
            if quote == "'" {
                values.append(String(raw.dropFirst().dropLast()))
            } else {
                guard let data = "[\(raw)]".data(using: .utf8),
                      let decoded = try? JSONSerialization.jsonObject(with: data) as? [String],
                      let value = decoded.first else { return nil }
                values.append(value)
            }
            index = array.index(after: index)
        }
        return values
    }
}
