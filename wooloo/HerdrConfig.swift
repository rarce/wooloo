import Foundation

struct HerdrConfigReloadResult: Sendable {
    enum Status: String, Sendable { case applied, partial, failed }
    let status: Status
    let diagnostics: [String]
}

enum HerdrConfigError: LocalizedError {
    case changedOnDisk
    case herdrUnavailable
    case danglingLink
    case validation(String)

    var errorDescription: String? {
        switch self {
        case .changedOnDisk: return "config.toml changed outside wooloo. Reload it before saving."
        case .herdrUnavailable: return "The Herdr executable was not found; configuration cannot be validated."
        case .danglingLink: return "config.toml is a link to a file that cannot be reached."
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

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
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

    /// Removes the check copies a crash left beside config.toml. Recent ones are left alone, in
    /// case another process is checking.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    static func removeStaleCheckCopies(beside url: URL) {
        saveLock.lock()
        defer { saveLock.unlock() }
        let files = FileManager.default
        let directory = url.deletingLastPathComponent()
        let prefix = ".\(url.lastPathComponent).check-"
        for name in (try? files.contentsOfDirectory(atPath: directory.path)) ?? []
        where name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil {
            let path = directory.appendingPathComponent(name).path
            if let modified = (try? files.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
               Date().timeIntervalSince(modified) > 60 {
                try? files.removeItem(atPath: path)
            }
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

    /// The file a save replaces: config.toml itself, or what it links to, so that a link into a
    /// dotfiles folder stays a link.
    private static func writeTarget(of url: URL) throws -> URL {
        if let resolved = realpath(url.path, nil) {
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved))
        }
        var info = stat()
        guard lstat(url.path, &info) != 0 else { throw HerdrConfigError.danglingLink }
        return url
    }

    /// One save at a time: two could otherwise both pass the outside-edit check while Herdr
    /// validates, and the later write would silently drop the earlier change.
    private static let saveLock = NSLock()
    /// What this process last wrote to each file. Guarded by `saveLock`.
    private nonisolated(unsafe) static var written: [String: String] = [:]

    /// Whether `text` is what wooloo itself last saved to `url`.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    static func isOwnWrite(_ text: String, at url: URL) -> Bool {
        saveLock.lock()
        defer { saveLock.unlock() }
        guard let target = try? writeTarget(of: url) else { return false }
        return written[target.path] == text
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    static func save(_ text: String, original: String, at url: URL) throws {
        saveLock.lock()
        defer { saveLock.unlock() }
        let target = try writeTarget(of: url)
        guard try read(at: target) == original else { throw HerdrConfigError.changedOnDisk }
        // wooloo's own copy has no Herdr to check it; the settings screens write known keys.
        // Herdr resolves relative paths beside the configured path, even when it is a link.
        if !(isWoolooOwned(url) && !herdrAvailable) { try validate(text, beside: url) }
        // The link or the file may have changed while Herdr checked.
        guard try writeTarget(of: url) == target, try read(at: target) == original else {
            throw HerdrConfigError.changedOnDisk
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try text.write(to: target, atomically: true, encoding: .utf8)
        // Keyed as the next save will resolve it, now that the file exists.
        written[(try? writeTarget(of: url))?.path ?? target.path] = text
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
    /// wooloo did not write the change at all: only Advanced TOML can make it.
    let isUneditable: Bool
    /// For an uneditable key, the file to edit by hand when Advanced TOML shows another one.
    let editFile: String?
    let summary: String
    /// Everything that came back.
    let details: String
    let line: Int?
    /// `section.key` paths the output points at, the most precise first.
    let paths: [String]

    private static let keyPattern = try! NSRegularExpression(
        pattern: #"(?<![\w./-])(?:keys|terminal|worktrees|server|theme|ui)(?:\.[A-Za-z0-9_-]+)+"#)

    /// A control wooloo leaves alone, because writing it could define `path` twice.
    /// `file` is given when Advanced TOML edits another machine's file than the one `path` is in.
    init(uneditable path: String, line: Int?, editedIn file: String? = nil) {
        isRejection = true
        isUneditable = true
        editFile = file
        summary = "\(path) is written as an inline table or dotted keys. Edit it in "
            + (file.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Advanced TOML") + "."
        details = summary
        self.line = line
        paths = [path]
    }

    /// `text` is the configuration that was checked, to find what a line number refers to.
    init(output: String, text: String, isRejection: Bool = false) {
        isUneditable = false
        editFile = nil
        let details = output.trimmingCharacters(in: .whitespacesAndNewlines)
        self.details = details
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

/// Edits one scalar in a TOML section while keeping unrelated tables and comments intact. Keys
/// are found however they are written; an edit that could define one twice is not made.
struct HerdrConfigDocument {
    var text: String

    func scalar(section: String, key: String) -> String? {
        let outline = HerdrTomlOutline(text)
        return outline.entry(Self.path(section, key)).map { outline.text(of: $0) }
    }

    /// Whether `section.key` can be written, or removed, without risking a second definition. It
    /// cannot inside an inline table, or when it would reopen a table written as dotted keys.
    func canEdit(section: String, key: String, removing: Bool = false) -> Bool {
        let outline = HerdrTomlOutline(text)
        let path = Self.path(section, key)
        let table = Array(path.dropLast())
        // Anything below an `[[array]]` belongs to one of its elements.
        if outline.tables.contains(where: { $0.isArray && table.starts(with: $0.path) }) { return false }
        if let entry = outline.entry(path) { return entry.form != .inline }
        if removing { return true }
        // The key already names a table.
        if outline.tables.contains(where: { $0.path.starts(with: path) })
            || outline.entries.contains(where: { !$0.inArray && $0.path.starts(with: path) }) { return false }
        if outline.tables.contains(where: { $0.path == table }) { return true }
        // A header for the table can only be added if nothing else has already defined it.
        return !outline.entries.contains { entry in
            !entry.inArray && (table.starts(with: entry.path)
                || (entry.path.starts(with: table) && entry.headerDepth < table.count))
        }
    }

    private static func path(_ section: String, _ key: String) -> [String] {
        section.components(separatedBy: ".") + [key]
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
        guard let raw = scalar(section: "keys", key: key) else { return fallback }
        if raw.hasPrefix("[") { return quotedStrings(in: raw) ?? fallback }
        if raw.hasPrefix("'"), raw.count >= 2, raw.hasSuffix("'") {
            return [String(raw.dropFirst().dropLast())]
        }
        return [string(section: "keys", key: key, default: "")]
    }

    /// The value of `key` as written, without comments around it.
    func rawValue(section: String, key: String) -> String? {
        scalar(section: section, key: key).map { value in
            value.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .joined(separator: "\n")
        }
    }

    /// The 1-based line that sets a `section.key` path.
    func line(of path: String) -> Int? {
        HerdrTomlOutline(text).entry(path.components(separatedBy: "."))
            .map { $0.lines.lowerBound + 1 }
    }

    /// The `section.key` a 1-based line belongs to, also inside a multi-line array.
    func path(atLine line: Int) -> String? {
        HerdrTomlOutline(text).entries
            .filter { $0.lines.contains(line - 1) }
            .min { $0.path.count < $1.path.count }
            .map { $0.path.joined(separator: ".") }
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
        guard canEdit(section: section, key: key, removing: true),
              let entry = HerdrTomlOutline(text).entry(Self.path(section, key)) else { return }
        var lines = text.components(separatedBy: "\n")
        lines.removeSubrange(entry.lines)
        text = lines.joined(separator: "\n")
    }

    private mutating func set(_ value: String, section: String, key: String) {
        guard canEdit(section: section, key: key) else { return }
        let outline = HerdrTomlOutline(text)
        let path = Self.path(section, key)
        if let entry = outline.entry(path) {
            // Only the value is replaced: the key stays as written, and so does its comment.
            text = outline.text(replacing: entry, with: value)
            if !text.hasSuffix("\n") { text += "\n" }
            return
        }
        let table = Array(path.dropLast())
        var lines = text.components(separatedBy: "\n")
        if let header = outline.tables.first(where: { $0.path == table }) {
            let end = outline.tables.first { $0.line > header.line }?.line ?? lines.count
            lines.insert("\(key) = \(value)", at: end)
        } else if let child = outline.tables.first(where: { $0.path.starts(with: table) }) {
            lines.insert(contentsOf: ["[\(section)]", "\(key) = \(value)", ""], at: child.line)
        } else {
            while lines.last == "" { lines.removeLast() }
            if !lines.isEmpty { lines.append("") }
            lines += ["[\(section)]", "\(key) = \(value)"]
        }
        text = lines.joined(separator: "\n") + (lines.last == "" ? "" : "\n")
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

/// Where a TOML text defines tables and keys: enough of the grammar to find a key written bare,
/// quoted, dotted or inside an inline table, and to skip over multi-line values.
struct HerdrTomlOutline {
    struct Table {
        let path: [String]
        let line: Int
        let isArray: Bool
    }

    struct Entry {
        enum Form { case plain, dotted, inline }
        /// The full path, including the table it is written in.
        let path: [String]
        let form: Form
        /// How many parts of the path come from the `[header]` above it.
        let headerDepth: Int
        /// Whether it belongs to one element of an `[[array]]`.
        let inArray: Bool
        /// The value, as offsets in the text's Unicode scalars.
        let value: Range<Int>
        /// 0-based.
        let lines: ClosedRange<Int>
    }

    private(set) var tables: [Table] = []
    private(set) var entries: [Entry] = []
    private let scalars: [Unicode.Scalar]
    private var index = 0
    private var line = 0

    init(_ text: String) {
        scalars = Array(text.unicodeScalars)
        var header: Table?
        while true {
            skipTrivia()
            guard let next else { break }
            if next == "[" {
                let isArray = scalar(at: index + 1) == "["
                let headerLine = line
                index += isArray ? 2 : 1
                if let path = dottedKey() {
                    let table = Table(path: path, line: headerLine, isArray: isArray)
                    tables.append(table)
                    header = table
                }
            } else {
                assignment(in: header?.path ?? [], headerDepth: header?.path.count ?? 0,
                           inArray: header?.isArray ?? false, inline: false)
            }
            skipRestOfLine()
        }
    }

    /// The definition of `path` outside any `[[array]]`.
    func entry(_ path: [String]) -> Entry? {
        entries.first { !$0.inArray && $0.path == path }
    }

    func text(of entry: Entry) -> String { text(entry.value) }

    func text(replacing entry: Entry, with value: String) -> String {
        let after = text(entry.value.upperBound..<scalars.count)
        return text(0..<entry.value.lowerBound) + value + (after.hasPrefix("#") ? " " : "") + after
    }

    private func text(_ range: Range<Int>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[range])
        return String(view)
    }

    private var next: Unicode.Scalar? { scalar(at: index) }

    private func scalar(at offset: Int) -> Unicode.Scalar? {
        offset < scalars.count ? scalars[offset] : nil
    }

    private mutating func advance() {
        if next == "\n" { line += 1 }
        index += 1
    }

    private mutating func skipSpaces() {
        while next == " " || next == "\t" || next == "\r" { advance() }
    }

    /// Spaces, line breaks and comments.
    private mutating func skipTrivia() {
        while true {
            skipSpaces()
            if next == "\n" { advance() }
            else if next == "#" { skipRestOfLine() }
            else { return }
        }
    }

    private mutating func skipRestOfLine() {
        while next != nil && next != "\n" { advance() }
    }

    /// A bare, quoted or dotted key.
    private mutating func dottedKey() -> [String]? {
        var parts: [String] = []
        while true {
            skipSpaces()
            let start: Int
            let end: Int
            if next == "\"" || next == "'" {
                start = index + 1
                skipString()
                end = max(start, index - 1)
            } else {
                start = index
                while let next, next.properties.isAlphabetic || "0123456789_-".unicodeScalars.contains(next) {
                    advance()
                }
                end = index
                if start == end { return nil }
            }
            parts.append(text(start..<end))
            skipSpaces()
            if next != "." { return parts }
            advance()
        }
    }

    private mutating func assignment(in prefix: [String], headerDepth: Int, inArray: Bool, inline: Bool) {
        let startLine = line
        guard let key = dottedKey(), next == "=" else { return }
        advance()
        skipSpaces()
        let start = index
        let path = prefix + key
        skipValue(path: path, headerDepth: headerDepth, inArray: inArray)
        entries.append(Entry(path: path, form: inline ? .inline : key.count > 1 ? .dotted : .plain,
                             headerDepth: headerDepth, inArray: inArray, value: start..<index,
                             lines: startLine...line))
    }

    /// Moves past a value, recording the keys of an inline table at `path`.
    private mutating func skipValue(path: [String], headerDepth: Int, inArray: Bool) {
        switch next ?? "\n" {
        case "\"", "'":
            skipString()
        case "[", "{":
            let isTable = next == "{"
            let close: Unicode.Scalar = isTable ? "}" : "]"
            advance()
            while true {
                skipTrivia()
                guard let next else { return }
                if next == close {
                    advance()
                    return
                }
                let before = index
                if next != "," {
                    if isTable {
                        assignment(in: path, headerDepth: headerDepth, inArray: inArray, inline: true)
                    } else {
                        // Keys of tables inside an array have no path of their own.
                        skipValue(path: path, headerDepth: headerDepth, inArray: true)
                    }
                }
                // A comma, or something unexpected: always move on.
                if index == before { advance() }
            }
        default:
            var end = index
            // `passed` is the scalar `advance()` leaves behind, not the one `next` reads after it.
            while let passed = next, !"\n#,]}".unicodeScalars.contains(passed) {
                advance()
                if passed != " " && passed != "\t" && passed != "\r" { end = index }
            }
            index = end
        }
    }

    /// Moves past a basic or literal string, on one line or between three quotes.
    private mutating func skipString() {
        guard let quote = next else { return }
        let isLong = scalar(at: index + 1) == quote && scalar(at: index + 2) == quote
        index += isLong ? 3 : 1
        while let next {
            if next == "\\" && quote == "\"" {
                advance()
                if self.next != nil { advance() }
            } else if next == quote && (!isLong || (scalar(at: index + 1) == quote && scalar(at: index + 2) == quote
                                                    && scalar(at: index + 3) != quote)) {
                index += isLong ? 3 : 1
                return
            } else if next == "\n" && !isLong {
                return
            } else {
                advance()
            }
        }
    }
}
