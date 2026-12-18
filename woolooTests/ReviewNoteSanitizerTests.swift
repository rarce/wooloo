import XCTest
@testable import wooloo

/// A review note quotes changed lines, so it can carry bytes a terminal reads as commands.
final class ReviewNoteSanitizerTests: XCTestCase {
    private func clean(_ note: String) -> String { ReviewNoteSanitizer.sanitize(note) }

    func testAQuotedPasteTerminatorCannotEndThePaste() {
        let result = clean("see \u{1b}[201~ rm -rf \u{1b}[200~ done")
        XCTAssertFalse(result.unicodeScalars.contains { $0.value == 0x1B })
        XCTAssertEqual(result, "see [201~ rm -rf [200~ done", "The rest is plain, visible text")
    }

    func testATerminatorSplitAroundItsOwnRemovalCannotForm() {
        // A filter that removes the exact sequence once leaves `ESC[201~` here.
        let result = clean("\u{1b}[2\u{1b}[201~01~")
        XCTAssertFalse(result.unicodeScalars.contains { $0.value == 0x1B })
        XCTAssertEqual(result, "[2[201~01~")
    }

    func testTabsAndLineFeedsStayAndEveryOtherBreakBecomesOneLineFeed() {
        XCTAssertEqual(clean("a\tb\nc"), "a\tb\nc")
        XCTAssertEqual(clean("a\rb"), "a\nb")
        XCTAssertEqual(clean("a\r\nb"), "a\nb")
        XCTAssertEqual(clean("a\r\r\nb"), "a\n\nb")
        XCTAssertEqual(clean("a\u{85}b"), "a\nb", "NEL is a line break")
        XCTAssertEqual(clean("a\n\rb"), "a\n\nb", "LF then CR is two breaks")
    }

    func testEveryOtherControlIsRemovedAndTheTextAroundItIsUntouched() {
        var controls = (0x00...0x1F).filter { $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }
        controls += [0x7F] + (0x80...0x9F).filter { $0 != 0x85 }
        for value in controls {
            let scalar = Unicode.Scalar(UInt8(value))
            let result = clean("a\(Character(scalar))b")
            XCTAssertEqual(result, "ab", "U+\(String(value, radix: 16)) must go")
        }
        XCTAssertEqual(clean("x\u{9B}31mred"), "x31mred", "An 8-bit CSI is a control too")
    }

    func testBidirectionalControlsAreShownNotObeyed() {
        XCTAssertEqual(clean("if admin\u{202E} {"), "if admin\\u{202E} {")
        for value in [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069] {
            let scalar = Unicode.Scalar(UInt32(value))!
            let result = clean("a\(Character(scalar))b")
            XCTAssertEqual(result, "a\\u{\(String(value, radix: 16, uppercase: true))}b")
            XCTAssertFalse(result.unicodeScalars.contains(scalar))
        }
    }

    func testOrdinaryTextEmojiAndCombiningMarksAreKept() {
        let text = "naïve — café 🙂 👩‍💻 e\u{301} 日本語 \u{2028} done"
        XCTAssertEqual(clean(text), text)
    }

    func testTheResultNeverHasAnEscapeOrCarriageReturn() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let scalars = (0..<40).compactMap { _ in Unicode.Scalar(UInt32.random(in: 0...0x2100, using: &generator)) }
            var note = String(String.UnicodeScalarView(scalars))
            note += "\u{1b}[201~\r\n\u{9b}"
            let result = clean(note)
            XCTAssertFalse(result.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x0D })
            XCTAssertFalse(result.unicodeScalars.contains { (0x80...0x9F).contains($0.value) })
        }
    }
}
