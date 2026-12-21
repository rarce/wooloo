import XCTest
@testable import wooloo

/// The in-app help is data with tokens (#482): the keys come from the commands, never from the text.
@MainActor
final class EditorHelpTests: XCTestCase {
    private var templates: [String] { EditorHelp.sections.flatMap(\.paragraphs) }

    private func tokens(of topic: EditorHelp.Topic) -> Set<String> {
        Set(EditorHelp.section(topic).paragraphs.flatMap(EditorHelp.tokens(in:)))
    }

    func testEveryTopicHasATitleAndText() {
        XCTAssertEqual(EditorHelp.sections.map(\.topic), EditorHelp.Topic.allCases)
        for section in EditorHelp.sections {
            XCTAssertFalse(section.title.isEmpty)
            XCTAssertFalse(section.paragraphs.isEmpty, "\(section.topic)")
            XCTAssertEqual(EditorHelp.section(section.topic), section)
        }
    }

    /// A key can only come from a token: the text holds none of its own.
    func testNoParagraphTypesAKey() {
        let symbols = CharacterSet(charactersIn: "⌃⌥⇧⌘")
        for text in templates {
            XCTAssertNil(text.rangeOfCharacter(from: symbols), "a key written by hand: \(text)")
        }
    }

    func testEveryTokenNamesACommandThatHasAKey() {
        let all = Set(templates.flatMap(EditorHelp.tokens(in:)))
        XCTAssertFalse(all.isEmpty)
        for action in all {
            let item = WoolooCommandItem.named(action)
            XCTAssertNotNil(item, "{\(action)} names no command")
            XCTAssertNotNil(item?.shortcutLabel, "{\(action)} has no key")
        }
    }

    /// The keys the issue names, each told by the command that owns it.
    func testTheKeysOfTheIssueAreAllTold() {
        let told = Set(EditorHelp.sections.flatMap(\.paragraphs).flatMap(EditorHelp.tokens(in:)))
        XCTAssertTrue(told.isSuperset(of: [ReviewCommand.markViewedAndNextFile.rawValue, ReviewCommand.nextChange.rawValue,
                                           ReviewCommand.previousChange.rawValue, EditorCommand.showChange.rawValue,
                                           EditorCommand.revertChange.rawValue, ReviewCommand.addNote.rawValue]))
        let keys = EditorHelp.rendered(templates.joined(separator: " "), label: { WoolooCommandItem.named($0)?.shortcutLabel })
        for key in ["⌥⌘V", "⌃⌘↓", "⌃⌘↑", "⌥⌘P", "⌃⌘⌫", "⌥⌘N"] {
            XCTAssertTrue(keys.contains(key), "\(key) is not in the help")
        }
        XCTAssertFalse(keys.contains("{"), "a token was left")
    }

    /// ⌥⌘P and ⌃⌘⌫ are the editor's alone: what the text says of Review names only Review's commands.
    func testWhatTheTextSaysOfReviewNamesOnlyReviewCommands() throws {
        let paragraph = try XCTUnwrap(EditorHelp.section(.keys).paragraphs.first { $0.hasPrefix("In Review") })
        let named = EditorHelp.tokens(in: paragraph)
        XCTAssertEqual(Set(named), [ReviewCommand.nextChange.rawValue, ReviewCommand.previousChange.rawValue,
                                    ReviewCommand.addNote.rawValue, ReviewCommand.markViewedAndNextFile.rawValue])
        for action in named { XCTAssertNotNil(ReviewCommand(rawValue: action), "{\(action)} is not a Review command") }
        XCTAssertFalse(named.contains(EditorCommand.showChange.rawValue))
        XCTAssertFalse(named.contains(EditorCommand.revertChange.rawValue))
    }

    func testTheViewedMarksTopicTellsOnlyOptionCommandVMarksAndGoesOn() {
        XCTAssertEqual(tokens(of: .viewedMarks), [ReviewCommand.markViewedAndNextFile.rawValue])
        let text = EditorHelp.section(.viewedMarks).paragraphs.joined(separator: " ")
        XCTAssertTrue(text.contains("toggles"), "the status item toggles")
        XCTAssertTrue(text.contains("never unmarks"))
        XCTAssertTrue(text.contains("any later change clears it"))
    }

    func testRenderingFillsKeysAndFallsBackToWordsForACommandWithNone() {
        XCTAssertEqual(EditorHelp.rendered("go {a_b} now {c}", label: { $0 == "c" ? "⌘C" : nil }), "go a b now ⌘C")
        XCTAssertEqual(EditorHelp.tokens(in: "{x} and {y_z}"), ["x", "y_z"])
        XCTAssertEqual(EditorHelp.tokens(in: "no braces"), [])
    }

    /// The text and the views take their names from one place, so a rename in one is a rename in the other.
    func testTheTextUsesTheNamesTheViewsUse() {
        let text = EditorHelp.sections.map { ([$0.title] + $0.paragraphs).joined(separator: " ") }.joined(separator: " ")
        for name in [EditorHelp.Names.changedOnDisk, EditorHelp.Names.viewChanges, EditorHelp.Names.keepMine,
                     EditorHelp.Names.discardAndReload, EditorHelp.Names.compare] {
            XCTAssertTrue(text.contains(name), "\(name) is not in the text")
        }
        XCTAssertEqual(EditorDiskChangeNotice.tabLabel, EditorHelp.Names.changedOnDisk)
        XCTAssertTrue(EditorDiskChangeNotice.text(changedAt: Date(), now: Date().addingTimeInterval(60), time: { _ in "12:03" })
            .hasPrefix(EditorHelp.Names.changedOnDisk))
        XCTAssertEqual(EditorViewedItem(isViewed: false, isEnabled: true, disabledReason: nil).title, EditorHelp.Names.markViewed)
    }

    func testTheCommandIsInTheHelpMenuAndTheTooltipsNameIt() {
        let item = WoolooCommandItem.named("editor_help")
        XCTAssertEqual(item?.title, EditorHelp.title)
        XCTAssertEqual(item?.category, "Help")
        XCTAssertTrue(EditorHelp.pointer.contains(EditorHelp.title))
        XCTAssertEqual(HerdrCommand(action: "editor_help"), .editorHelp)
        XCTAssertEqual(EditorHelp.title, "Editor and Review Help")
    }
}
