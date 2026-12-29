import XCTest
@testable import wooloo

/// The hub that a start noted, for a Revoke that can't read core's list (design.md, phase 5).
final class CrewHubNotesTests: XCTestCase {
    private var folder: URL!
    private let crew = "crew-0123456789abcdef"

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("wooloo-hubs-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testOneNoteForEachCrewAndCoreIsKeptPrivate() throws {
        let notes = CrewHubNotes.files(in: folder), hub = CrewHubNotes.Note(address: "t4", createdMs: 9, role: "lead")
        XCTAssertNil(notes.read(crew, "core-1"))
        try notes.record(.init(address: "t2", createdMs: 1, role: "lead"), crew, "core-1")
        try notes.record(hub, crew, "core-1")
        XCTAssertEqual(notes.read(crew, "core-1"), hub, "the last one")
        XCTAssertNil(notes.read(crew, "core-2"), "another core's addresses are other terminals")
        XCTAssertNil(notes.read("crew-ff", "core-1"))
        let file = folder.appendingPathComponent("\(crew)-core-1.json").path
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int, 0o600)
        notes.forget(["t2"], crew, "core-1")
        XCTAssertEqual(notes.read(crew, "core-1"), hub, "that one is not noted")
        notes.forget(["t2", "t4"], crew, "core-1")
        XCTAssertNil(notes.read(crew, "core-1"))
    }

    func testANoteThatIsNoneOfOursIsNotRead() throws {
        let notes = CrewHubNotes.files(in: folder), file = folder.appendingPathComponent("\(crew)-core-1.json")
        for (crew, core) in [("../x", "core-1"), (crew, "../x"), (crew, "")] {
            XCTAssertThrowsError(try notes.record(.init(address: "t1", createdMs: 1, role: nil), crew, core))
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for text in ["", "{", #"{"version":2,"hub":{"address":"t1"}}"#, #"{"version":1,"hub":{"address":"box/t1"}}"#, #"{"version":1,"hub":{"address":"x"}}"#,
                     #"{"version":1,"hub":{"address":"t1"},"x":""# + String(repeating: "x", count: CrewHubNotes.maxBytes) + "\"}"] {
            try text.write(to: file, atomically: true, encoding: .utf8)
            XCTAssertNil(notes.read(crew, "core-1"), String(text.prefix(50)))
        }
        try #"{"version":1,"hub":{"address":"t1"}}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(notes.read(crew, "core-1"), .init(address: "t1", createdMs: nil, role: nil))
    }
}
