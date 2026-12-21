import XCTest
@testable import wooloo

/// The lexical comparison of a remote role's checkout (`docs/crew-remote-hosts.md` §5): no file system, so
/// every case is text.
final class CrewHostsPathTests: XCTestCase {
    private func normalized(_ path: String) -> String? {
        if case .success(let text) = CrewHostsPath.normalize(path) { return text }
        return nil
    }

    func testNormalizationCollapsesSeparatorsDotsAndTheTrailingSlash() {
        XCTAssertEqual(normalized("/home/ci/wooloo"), "/home/ci/wooloo")
        XCTAssertEqual(normalized("/home//ci///wooloo"), "/home/ci/wooloo")
        XCTAssertEqual(normalized("/home/./ci/./wooloo/."), "/home/ci/wooloo")
        XCTAssertEqual(normalized("/home/ci/wooloo/"), "/home/ci/wooloo")
        XCTAssertEqual(normalized("//home/ci/wooloo//"), "/home/ci/wooloo")
        XCTAssertEqual(normalized("/./home"), "/home")
    }

    func testTheRootStaysTheRoot() {
        XCTAssertEqual(normalized("/"), "/")
        XCTAssertEqual(normalized("//"), "/")
        XCTAssertEqual(normalized("/./"), "/")
    }

    func testAParentSegmentIsRefusedNotResolved() {
        XCTAssertEqual(CrewHostsPath.normalize("/home/ci/../ci/wooloo"), .failure(.parentSegment))
        XCTAssertEqual(CrewHostsPath.normalize("/.."), .failure(.parentSegment))
        XCTAssertEqual(CrewHostsPath.normalize("/home/ci/wooloo/.."), .failure(.parentSegment))
        // Only a segment that is exactly `..` is one.
        XCTAssertEqual(normalized("/home/..ci/wooloo..x/..."), "/home/..ci/wooloo..x/...")
        XCTAssertEqual(normalized("/home/.hidden"), "/home/.hidden")
    }

    func testARelativeOrEmptyPathIsRefused() {
        XCTAssertEqual(CrewHostsPath.normalize(""), .failure(.empty))
        XCTAssertEqual(CrewHostsPath.normalize("wooloo"), .failure(.notAbsolute))
        XCTAssertEqual(CrewHostsPath.normalize("./wooloo"), .failure(.notAbsolute))
        XCTAssertEqual(CrewHostsPath.normalize("~/wooloo"), .failure(.notAbsolute))
        XCTAssertEqual(CrewHostsPath.normalize(" /home/ci"), .failure(.notAbsolute))
    }

    func testControlCharactersAndAnAbsurdLengthAreRefused() {
        XCTAssertEqual(CrewHostsPath.normalize("/home/ci\n/wooloo"), .failure(.controlCharacter))
        XCTAssertEqual(CrewHostsPath.normalize("/home/ci\u{0}"), .failure(.controlCharacter))
        XCTAssertEqual(CrewHostsPath.normalize("/home/\u{7F}"), .failure(.controlCharacter))
        XCTAssertEqual(CrewHostsPath.normalize("/" + String(repeating: "a", count: CrewHostsPath.maxLength)), .failure(.tooLong))
        XCTAssertNotNil(normalized("/" + String(repeating: "a", count: CrewHostsPath.maxLength - 1)))
    }

    func testAPathThatIsNotLowercasedOrNormalizedUnicodeKeepsItsBytes() {
        // Text, as written: two directories that differ in case or in a composed accent are two directories.
        XCTAssertEqual(normalized("/Home/Ci"), "/Home/Ci")
        let composed = "/home/caf\u{00E9}", decomposed = "/home/cafe\u{0301}"
        XCTAssertEqual(CrewHostsPath.compare(root: composed, reported: decomposed),
                       .different(expected: composed, reported: decomposed))
        XCTAssertEqual(CrewHostsPath.compare(root: "/Home/Ci", reported: "/home/ci"),
                       .different(expected: "/Home/Ci", reported: "/home/ci"))
    }

    // MARK: Comparing

    func testTheSameCheckoutWrittenInDifferentWaysIsTheSame() {
        let spellings = ["/home/ci/wooloo", "/home/ci/wooloo/", "/home//ci/./wooloo", "//home/ci/wooloo/."]
        for root in spellings {
            for reported in spellings {
                XCTAssertEqual(CrewHostsPath.compare(root: root, reported: reported), .same, "\(root) vs \(reported)")
            }
        }
    }

    func testAnotherDirectoryIsNotTheCheckout() {
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/ci/wooloo", reported: "/home/ci/wooloo2"),
                       .different(expected: "/home/ci/wooloo", reported: "/home/ci/wooloo2"))
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/ci/wooloo", reported: "/home/ci"),
                       .different(expected: "/home/ci/wooloo", reported: "/home/ci"))
        // Inside the checkout is not the checkout: the process of a role is expected at its root.
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/ci/wooloo", reported: "/home/ci/wooloo/sub"),
                       .different(expected: "/home/ci/wooloo", reported: "/home/ci/wooloo/sub"))
    }

    func testARootWrittenThroughASymlinkIsAcceptedOnlyWithWhatTheMachineResolvesItTo() {
        // The core reports the physical directory of the process.
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/ci/link", reported: "/data/wooloo"),
                       .different(expected: "/home/ci/link", reported: "/data/wooloo"))
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/ci/link", resolvedRoot: "/data/wooloo/", reported: "/data//wooloo"), .same)
        // What the machine resolves it to is compared as text too, and another directory is still another.
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/ci/link", resolvedRoot: "/data/wooloo", reported: "/data/other"),
                       .different(expected: "/home/ci/link", reported: "/data/other"))
        // The link spelling itself is also accepted, for a core that reports what the run asked for.
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/ci/link", resolvedRoot: "/data/wooloo", reported: "/home/ci/link/"), .same)
        // A resolution that cannot be compared is ignored, not believed.
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/ci/link", resolvedRoot: "../x", reported: "/x"),
                       .different(expected: "/home/ci/link", reported: "/x"))
    }

    func testARootOrAReportedPathThatCannotBeComparedIsRefusedWithItsReason() {
        XCTAssertEqual(CrewHostsPath.compare(root: "wooloo", reported: "/home/ci/wooloo"), .badRoot(.notAbsolute))
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/../ci", reported: "/home/ci"), .badRoot(.parentSegment))
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/ci/wooloo", reported: "/home/ci/../ci/wooloo"), .badReported(.parentSegment))
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/ci/wooloo", reported: "wooloo"), .badReported(.notAbsolute))
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/ci/wooloo", reported: ""), .badReported(.empty))
    }

    func testATerminalThatHasNotReportedWhereItIsIsRefused() {
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/ci/wooloo", reported: nil), .unreported)
        // The root is checked first: a fix the person can make comes before waiting for the machine.
        XCTAssertEqual(CrewHostsPath.compare(root: "x", reported: nil), .badRoot(.notAbsolute))
    }

    func testTheExplanationNamesWhatWasCompared() throws {
        XCTAssertNil(CrewHostsPath.explain(.same, machine: "box"))
        let different = try XCTUnwrap(CrewHostsPath.explain(.different(expected: "/a/b", reported: "/a/c"), machine: "box"))
        XCTAssertTrue(different.contains("/a/b") && different.contains("/a/c") && different.contains("box") && different.contains("symlink"),
                      different)
        XCTAssertTrue(try XCTUnwrap(CrewHostsPath.explain(.badRoot(.parentSegment), machine: "box")).contains("`..`"))
        XCTAssertTrue(try XCTUnwrap(CrewHostsPath.explain(.badReported(.notAbsolute), machine: "box")).contains("not an absolute path"))
        XCTAssertTrue(try XCTUnwrap(CrewHostsPath.explain(.unreported, machine: "box")).contains("has not reported"))
    }

    func testOnlyAQuoteOrABackslashMakesAPathUnsafeForTheMachinesShell() {
        XCTAssertTrue(CrewHostsPath.shellSafe("/home/ci/wooloo"))
        XCTAssertTrue(CrewHostsPath.shellSafe("/home/ci/a b $x `y` \"z\" ñ"))
        XCTAssertFalse(CrewHostsPath.shellSafe("/home/ci/it's"))
        XCTAssertFalse(CrewHostsPath.shellSafe(#"/home/ci/a\b"#))
    }

    func testAValidRootIsAnAbsolutePathWithoutParentSegments() {
        XCTAssertTrue(CrewHostsPath.validRoot("/home/ci/wooloo"))
        XCTAssertTrue(CrewHostsPath.validRoot("/"))
        XCTAssertFalse(CrewHostsPath.validRoot("home/ci"))
        XCTAssertFalse(CrewHostsPath.validRoot("/home/../etc"))
        XCTAssertFalse(CrewHostsPath.validRoot(""))
    }
}
