import Foundation

/// Where a wiki crew keeps its memory, resolved as herdr-crew's `memory::resolve` does (it never
/// writes): the pin file in the repository's common Git directory, the pinned directory's
/// `project.json`, and otherwise `<slug>-<8 hex of FNV-64>` below the memory base directory.
enum CrewBoardMemory {
    static let pinFile = "herdr-crew-memory-dir"

    /// `BaseEnv`: the variables that choose the base directory.
    struct Environment: Equatable, Sendable {
        var crewMemoryDir: String?
        var xdgDataHome: String?
        var home: String?

        /// Empty values count as unset, as in herdr-crew.
        init(crewMemoryDir: String? = nil, xdgDataHome: String? = nil, home: String? = nil) {
            func present(_ value: String?) -> String? { value?.isEmpty == false ? value : nil }
            self.crewMemoryDir = present(crewMemoryDir)
            self.xdgDataHome = present(xdgDataHome)
            self.home = present(home)
        }

        static var process: Environment {
            let environment = ProcessInfo.processInfo.environment
            return Environment(
                crewMemoryDir: environment["CREW_MEMORY_DIR"], xdgDataHome: environment["XDG_DATA_HOME"],
                home: environment["HOME"])
        }
    }

    struct Failure: Error, Equatable, Sendable { let message: String }

    /// The memory directory in use.
    static func directory(
        root: String, environment: Environment, git: (_ directory: String, _ arguments: [String]) throws -> String
    ) throws -> String {
        let canonicalRoot = canonical(root)
        let common = try git(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
        let pinPath = CrewBoardPath.join(common, pinFile)

        var pin: (directory: String, projectRoot: String?, projectRootExists: Bool)?
        if try regularFileExists(pinPath) {
            let text = try readPin(pinPath)
            let directory: String
            do { directory = try parsePin(text) } catch let failure as Failure {
                throw Failure(message: "\(pinPath): \(failure.message); delete it to choose the memory directory again")
            }
            let projectRoot = projectRoot(of: directory)
            pin = (directory, projectRoot, projectRoot.map(isDirectory) ?? false)
        }
        let candidate: String
        switch (pin, Result { try baseDirectory(environment) }) {
        case (_, .success(let base)): candidate = directory(for: canonicalRoot, base: base)
        case (let pin?, .failure): candidate = pin.directory
        case (nil, .failure(let error)): throw error
        }
        // The pin is kept unless it names another existing checkout: then this one is a copy.
        if let pin, !(pin.projectRoot.map { !CrewBoardPath.same($0, canonicalRoot) && pin.projectRootExists } ?? false) {
            return pin.directory
        }
        return candidate
    }

    /// `base_dir`: `CREW_MEMORY_DIR`, then `$XDG_DATA_HOME/herdr-crew/memory`, then
    /// `$HOME/.local/share/herdr-crew/memory`.
    static func baseDirectory(_ environment: Environment) throws -> String {
        if let explicit = environment.crewMemoryDir {
            guard explicit.hasPrefix("/") else {
                throw Failure(message: "CREW_MEMORY_DIR \"\(explicit)\" must be an absolute path")
            }
            return explicit
        }
        if let xdg = environment.xdgDataHome, xdg.hasPrefix("/") {
            return CrewBoardPath.join(CrewBoardPath.join(xdg, "herdr-crew"), "memory")
        }
        if let home = environment.home, home.hasPrefix("/") {
            return CrewBoardPath.join(home, ".local/share/herdr-crew/memory")
        }
        throw Failure(message: "cannot choose an operational memory directory: set HOME or CREW_MEMORY_DIR")
    }

    /// `memory_dir_with_base`: the directory of `canonicalRoot` below `base`.
    static func directory(for canonicalRoot: String, base: String) -> String {
        let folder = CrewBoardPath.components(canonicalRoot).last ?? ""
        let hash = fnv64(seed: 0xcbf2_9ce4_8422_2325, Array(canonicalRoot.utf8))
        let hex = String(hash, radix: 16)
        let padded = String(repeating: "0", count: 16 - hex.count) + hex
        return CrewBoardPath.join(base, "\(slug(folder))-\(padded.prefix(8))")
    }

    /// FNV-1a over `data` from `seed`.
    static func fnv64(seed: UInt64, _ data: [UInt8]) -> UInt64 {
        data.reduce(seed) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }

    /// `sanitize_slug`: lowercase letters, digits, `_` and `-`, other runs as one `-`, at most 32.
    static func slug(_ name: String) -> String {
        var slug = ""
        for scalar in name.unicodeScalars {
            for lower in String(scalar).lowercased().unicodeScalars {
                let ascii = lower.value < 128
                if ascii, (lower >= "a" && lower <= "z") || (lower >= "0" && lower <= "9") || lower == "_" || lower == "-" {
                    slug.unicodeScalars.append(lower)
                } else if !slug.hasSuffix("-") {
                    slug += "-"
                }
            }
        }
        let trimmed = Array(slug.utf8.drop { $0 == UInt8(ascii: "-") }.reversed().drop { $0 == UInt8(ascii: "-") }.reversed())
        guard !trimmed.isEmpty else { return "project" }
        var cut = Array(trimmed.prefix(32))
        while cut.last == UInt8(ascii: "-") { cut.removeLast() }
        return cut.isEmpty ? "project" : String(decoding: cut, as: UTF8.self)
    }

    /// `parse_pin`: one absolute path, without `..`.
    static func parsePin(_ text: String) throws -> String {
        let line = text.hasSuffix("\n") ? String(text.dropLast()) : text
        // Bytes: a combining mark after a newline must not merge with it.
        let bytes = Array(line.utf8)
        if bytes.isEmpty || bytes.contains(0x0A) || bytes.contains(0) {
            throw Failure(message: "must hold one absolute path")
        }
        guard bytes.first == UInt8(ascii: "/") else { throw Failure(message: "\"\(line)\" is not an absolute path") }
        if bytes.split(separator: UInt8(ascii: "/")).contains(where: { $0.elementsEqual("..".utf8) }) {
            throw Failure(message: "\"\(line)\" must not contain ..")
        }
        return line
    }

    // MARK: Files

    static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func isDirectory(_ path: String) -> Bool {
        var status = stat()
        return stat(path, &status) == 0 && status.st_mode & S_IFMT == S_IFDIR
    }

    /// `check_not_symlink`: whether the pin is there; a link or anything but a regular file is an error.
    private static func regularFileExists(_ path: String) throws -> Bool {
        var status = stat()
        guard lstat(path, &status) == 0 else {
            if errno == ENOENT { return false }
            throw Failure(message: "cannot inspect \(path): \(CrewBoardFile.errorText(errno))")
        }
        let type = status.st_mode & S_IFMT
        if type == S_IFLNK { throw Failure(message: "refusing symlink file \(path)") }
        if type != S_IFREG { throw Failure(message: "\(path) exists and is not a regular file") }
        return true
    }

    /// `read_pin`: waits (up to a second) for a pin another process is still writing.
    private static func readPin(_ path: String) throws -> String {
        var attempts = 0
        while true {
            let bytes: [UInt8]
            switch CrewBoardFile.contents(of: path, limit: nil) {
            case .success(let data): bytes = data
            case .failure(let failure): throw Failure(message: "cannot read \(path): \(failure.text)")
            }
            guard CrewJSON.isValidUTF8(bytes) else {
                throw Failure(message: "cannot read \(path): stream did not contain valid UTF-8")
            }
            if bytes.last == 0x0A || attempts == 50 { return String(decoding: bytes, as: UTF8.self) }
            attempts += 1
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    /// The canonical `root` of `<directory>/project.json`, if readable and not a link.
    private static func projectRoot(of directory: String) -> String? {
        let path = CrewBoardPath.join(directory, "project.json")
        guard (try? regularFileExists(path)) == true, case .success(let bytes) = CrewBoardFile.contents(of: path, limit: nil),
              CrewJSON.isValidUTF8(bytes), let value = try? CrewJSON.parse(bytes),
              case .object(let object) = value, case .string(let root)? = object["root"] else { return nil }
        return canonical(root)
    }
}

/// Paths as Rust's `Path` reads them: components between `/`, `.` and empty ones dropped.
enum CrewBoardPath {
    static func components(_ path: String) -> [String] {
        Array(path.utf8).split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true)
            .filter { !$0.elementsEqual([UInt8(ascii: ".")]) }.map { String(decoding: $0, as: UTF8.self) }
    }

    /// `Path::join` for a relative `name`.
    static func join(_ base: String, _ name: String) -> String {
        base.isEmpty || base.hasSuffix("/") ? base + name : base + "/" + name
    }

    /// `Path` equality: same components.
    static func same(_ lhs: String, _ rhs: String) -> Bool {
        let a = components(lhs), b = components(rhs)
        return (lhs.hasPrefix("/")) == (rhs.hasPrefix("/")) && a.count == b.count
            && zip(a, b).allSatisfy { CrewBoardText.same($0, $1) }
    }
}

/// Reading files as `std::fs` reports them.
enum CrewBoardFile {
    struct Failure: Error, Equatable, Sendable {
        let code: Int32
        /// `ErrorKind::InvalidData`, for a file past its limit.
        let message: String?

        var isNotFound: Bool { message == nil && code == ENOENT }
        /// `io::Error`'s display.
        var text: String { message ?? CrewBoardFile.errorText(code) }
    }

    static func errorText(_ code: Int32) -> String { "\(String(cString: strerror(code))) (os error \(code))" }

    /// The file's bytes, at most `limit`; one byte more would be an error.
    static func contents(of path: String, limit: Int?) -> Result<[UInt8], Failure> {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return .failure(Failure(code: errno, message: nil)) }
        defer { close(descriptor) }
        var bytes: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let cap = limit.map { $0 + 1 }
        while cap == nil || bytes.count < cap! {
            let wanted = cap.map { min(buffer.count, $0 - bytes.count) } ?? buffer.count
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, wanted) }
            if count < 0 {
                if errno == EINTR { continue }
                return .failure(Failure(code: errno, message: nil))
            }
            if count == 0 { break }
            bytes.append(contentsOf: buffer[..<count])
        }
        if let limit, bytes.count > limit {
            return .failure(Failure(code: 0, message: "Board exceeds the 4 MiB limit."))
        }
        return .success(bytes)
    }
}
