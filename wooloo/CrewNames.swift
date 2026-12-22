import Foundation

/// What a Crew name or conversation id may be before it is typed anywhere (a shell line, a label, a file name). Foundation-only, so the
/// `wooloo-crew` helper, which reads the hosts file, compiles it without the planner.
enum CrewNames {
    /// A value a start may type after an agent's resume option: letters, digits, `-` and `_`.
    static func validSession(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        return !bytes.isEmpty && bytes.count <= 128 && bytes[0] != UInt8(ascii: "-")
            && bytes.allSatisfy {
                ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A)
                    || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_")
            }
    }

    static func validName(_ name: String) -> Bool { validSession(name) && name.utf8.count <= 64 }
}
