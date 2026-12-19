import Foundation

/// Makes a review note safe to put in a terminal. A note quotes changed lines, so it holds bytes
/// the person did not type, and a terminal reads some of them as commands: an ESC can end a
/// bracketed paste and let the rest run as keys.
enum ReviewNoteSanitizer {
    /// Keeps `\n` and `\t`. CR, CRLF and NEL (U+0085) become one `\n`. Every other C0 control, DEL
    /// and C1 control is removed, ESC included (a UTF-8 terminal may read U+009B as a CSI).
    /// Bidirectional controls (U+202A–202E, U+2066–2069) are shown as the text `\u{202E}`, so a
    /// quotation cannot hide what it says. Anything else is left as it is.
    static func sanitize(_ note: String) -> String {
        let scalars = Array(note.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            switch scalar.value {
            case 0x0D:
                if index < scalars.count, scalars[index].value == 0x0A { index += 1 }
                result.append("\n")
            case 0x85:
                result.append("\n")
            case 0x0A, 0x09:
                result.append(scalar)
            case 0x00...0x1F, 0x7F, 0x80...0x9F:
                continue
            case 0x202A...0x202E, 0x2066...0x2069:
                result.append(contentsOf: "\\u{\(String(scalar.value, radix: 16, uppercase: true))}".unicodeScalars)
            default:
                result.append(scalar)
            }
        }
        return String(result)
    }
}
