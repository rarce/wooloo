import Foundation

/// Paths on another machine, compared as text (`docs/crew-remote-hosts.md` §5, "Checkout").
///
/// The lead has no `realpath` for a path on a remote machine, so a remote role's checkout is checked by
/// comparing two strings after a purely lexical normalization: `//` and `.` segments and a trailing `/` go,
/// and a path that is relative or has a `..` segment is refused (a `..` cannot be resolved without the
/// machine's file system, and resolving it as text would make two different directories equal). Equality is
/// of the UTF-8 bytes, not of Swift's `String`, which treats canonically equivalent spellings as equal.
/// Nothing here reads a file system, so it is tested without a Mac.
enum CrewHostsPath {
    /// Why a path is not one to compare.
    enum Refusal: Error, Equatable, Sendable {
        case empty
        case notAbsolute
        case parentSegment
        case controlCharacter
        case tooLong
    }

    /// The longest path accepted, in bytes (`PATH_MAX`).
    static let maxLength = 4096

    /// `path` without `//`, `.` segments or a trailing `/`; `/` alone stays `/`.
    static func normalize(_ path: String) -> Result<String, Refusal> {
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty else { return .failure(.empty) }
        guard bytes.count <= maxLength else { return .failure(.tooLong) }
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 != 0x7F }) else { return .failure(.controlCharacter) }
        guard bytes[0] == UInt8(ascii: "/") else { return .failure(.notAbsolute) }
        var kept: [ArraySlice<UInt8>] = []
        for segment in bytes.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true) {
            if segment.elementsEqual([UInt8(ascii: ".")]) { continue }
            if segment.elementsEqual([UInt8(ascii: "."), UInt8(ascii: ".")]) { return .failure(.parentSegment) }
            kept.append(segment)
        }
        var out: [UInt8] = []
        for segment in kept {
            out.append(UInt8(ascii: "/"))
            out.append(contentsOf: segment)
        }
        if out.isEmpty { out = [UInt8(ascii: "/")] }
        return .success(String(decoding: out, as: UTF8.self))
    }

    /// Whether wooloo can put `path` in a command for the machine: no `'` and no `\`. `machine.exec` runs its line through the
    /// account's login shell, and a quoted word holding either is read differently by sh, fish and nushell, so such a root is
    /// refused rather than quoted (`docs/crew-remote-hosts.md` §8).
    static func shellSafe(_ path: String) -> Bool {
        !path.utf8.contains { $0 == UInt8(ascii: "'") || $0 == UInt8(ascii: "\\") }
    }

    /// Whether `path` is a root that may be stored: absolute, no `..`.
    static func validRoot(_ path: String) -> Bool {
        if case .success = normalize(path) { return true }
        return false
    }

    /// What comparing the checkout of a remote role found.
    enum Comparison: Equatable, Sendable {
        case same
        /// The two normalized texts, as compared, so the message can say what it saw.
        case different(expected: String, reported: String)
        /// The root, which the user fixes.
        case badRoot(Refusal)
        /// The terminal's path, which is not ours to fix.
        case badReported(Refusal)
        /// The terminal has no `foreground.cwd` (finished, or its first poll has not happened).
        case unreported
    }

    /// Whether the process of a remote role is in its checkout: `reported` (the terminal's
    /// `foreground.cwd`, which core reads from the process and which is physical) equals the role's
    /// `root`, or `resolvedRoot`, what the machine says `root` is when asked once at plan time
    /// (`realpath`), which is how a root written through a symlink is accepted. The terminal's top-level
    /// `cwd` is not an input: it is the directory the run asked for, unresolved.
    static func compare(root: String, resolvedRoot: String? = nil, reported: String?) -> Comparison {
        let expected: String
        switch normalize(root) {
        case .success(let text): expected = text
        case .failure(let why): return .badRoot(why)
        }
        guard let reported else { return .unreported }
        let seen: String
        switch normalize(reported) {
        case .success(let text): seen = text
        case .failure(let why): return .badReported(why)
        }
        if same(expected, seen) { return .same }
        if let resolvedRoot, case .success(let physical) = normalize(resolvedRoot), same(physical, seen) { return .same }
        return .different(expected: expected, reported: seen)
    }

    /// Byte equality of two normalized paths.
    private static func same(_ lhs: String, _ rhs: String) -> Bool { lhs.utf8.elementsEqual(rhs.utf8) }

    /// The sentence that says why a comparison failed, for the plan and for `wooloo-crew`.
    static func explain(_ comparison: Comparison, machine: String) -> String? {
        switch comparison {
        case .same: nil
        case .different(let expected, let reported):
            "the role on \(machine) is in \(reported), not in its checkout \(expected). If the checkout is written through a symlink, "
                + "set the root to the physical path."
        case .badRoot(let why): "the root set for \(machine) is not usable: \(describe(why))."
        case .badReported(let why): "\(machine) reports a directory that cannot be compared: \(describe(why))."
        case .unreported: "\(machine) has not reported where the role's process is."
        }
    }

    private static func describe(_ refusal: Refusal) -> String {
        switch refusal {
        case .empty: "it is empty"
        case .notAbsolute: "it is not an absolute path"
        case .parentSegment: "it has a `..` segment"
        case .controlCharacter: "it has a control character"
        case .tooLong: "it is longer than \(maxLength) bytes"
        }
    }
}
