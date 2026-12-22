import XCTest
@testable import wooloo

/// `wooloo-crew-hosts.json` (`CrewHosts`): the placements, the rules that refuse one, and the text of the file.
final class CrewHostsTests: XCTestCase {
    private func hosts() throws -> CrewHosts {
        try CrewHosts().placing(role: "dev-2", on: "build-box", root: "/home/ci/wooloo", session: "wooloo")
    }

    // MARK: Placing

    func testARolePlacedOnAMachineIsFoundBothWays() throws {
        let hosts = try hosts()
        XCTAssertFalse(hosts.isEmpty)
        XCTAssertEqual(hosts.machine(of: "dev-2"), "build-box")
        XCTAssertEqual(hosts.placement(on: "build-box"), .init(role: "dev-2", root: "/home/ci/wooloo", session: "wooloo"))
        XCTAssertNil(hosts.machine(of: "dev"))
        XCTAssertNil(hosts.placement(on: "other"))
        XCTAssertTrue(CrewHosts().isEmpty)
    }

    func testTheRootIsKeptNormalized() throws {
        let placed = try CrewHosts().placing(role: "dev", on: "box", root: "/home//ci/./wooloo/")
        XCTAssertEqual(placed.placement(on: "box")?.root, "/home/ci/wooloo")
        XCTAssertNil(placed.placement(on: "box")?.session)
    }

    func testARelativeRootOrOneWithAParentSegmentIsRefused() {
        XCTAssertThrowsError(try CrewHosts().placing(role: "dev", on: "box", root: "wooloo")) {
            XCTAssertEqual($0 as? CrewHosts.Failure, .root("wooloo", .notAbsolute))
        }
        XCTAssertThrowsError(try CrewHosts().placing(role: "dev", on: "box", root: "/home/ci/../x")) {
            XCTAssertEqual($0 as? CrewHosts.Failure, .root("/home/ci/../x", .parentSegment))
        }
        XCTAssertThrowsError(try CrewHosts().placing(role: "dev", on: "box", root: "~/wooloo"))
        XCTAssertThrowsError(try CrewHosts().placing(role: "dev", on: "box", root: ""))
    }

    func testARootWithAQuoteOrABackslashIsRefusedWhenThePlacementIsWritten() throws {
        for root in ["/home/ci/it's", #"/home/ci/a\b"#, "/home/ci/'"] {
            XCTAssertThrowsError(try CrewHosts().placing(role: "dev", on: "box", root: root)) {
                XCTAssertEqual($0 as? CrewHosts.Failure, .unsafeRoot(machine: "box", root: root))
            }
        }
        // Spaces, `$`, backticks and non-ASCII letters are quoted safely by `sh` and stay allowed.
        let placed = try CrewHosts().placing(role: "dev", on: "box", root: "/home/ci/my wooloo $x `y` ñ")
        XCTAssertEqual(placed.placement(on: "box")?.root, "/home/ci/my wooloo $x `y` ñ")
        // A file that already holds one is still read, so that the plan can say what is wrong with it.
        let existing = try CrewHosts().placing(role: "dev", on: "box", root: "/home/ci/it's", unchecked: true)
        XCTAssertEqual(CrewHosts.decode(Array(existing.encode().utf8))?.placement(on: "box")?.root, "/home/ci/it's")
    }

    func testASecondRoleOnOneMachineIsRefused() throws {
        let held = try hosts()
        XCTAssertThrowsError(try held.placing(role: "dev", on: "build-box", root: "/home/ci/other")) {
            XCTAssertEqual($0 as? CrewHosts.Failure, .machineTaken(machine: "build-box", role: "dev-2"))
        }
        // The refusal does not change what was held.
        XCTAssertEqual(held.machine(of: "dev"), nil)
    }

    func testARoleRunsOnOneMachineOnly() throws {
        let held = try hosts()
        XCTAssertThrowsError(try held.placing(role: "dev-2", on: "other-box", root: "/srv/wooloo")) {
            XCTAssertEqual($0 as? CrewHosts.Failure, .roleElsewhere(role: "dev-2", machine: "build-box"))
        }
    }

    func testPlacingTheSameRoleAgainOnItsMachineChangesTheRootAndKeepsTheLaunchingSession() throws {
        let moved = try hosts().placing(role: "dev-2", on: "build-box", root: "/srv/wooloo")
        XCTAssertEqual(moved.placement(on: "build-box"), .init(role: "dev-2", root: "/srv/wooloo", session: "wooloo"))
        let renamed = try moved.placing(role: "dev-2", on: "build-box", root: "/srv/wooloo", session: "other")
        XCTAssertEqual(renamed.placement(on: "build-box")?.session, "other")
    }

    func testTwoRolesOnTwoMachinesAreFine() throws {
        let both = try hosts().placing(role: "dev", on: "gpu-box", root: "/srv/wooloo")
        XCTAssertEqual(both.sorted.map(\.machine), ["build-box", "gpu-box"])
    }

    func testNamesThatCouldNotBeAnAddressOrAConversationAreRefused() {
        for machine in ["", "a/b", "-box", ".box", "box name", "box\n", "é", String(repeating: "a", count: 65)] {
            XCTAssertThrowsError(try CrewHosts().placing(role: "dev", on: machine, root: "/x"), machine) {
                XCTAssertEqual($0 as? CrewHosts.Failure, .machineName(machine))
            }
        }
        for role in ["", "-dev", "de v", "dev/x"] {
            XCTAssertThrowsError(try CrewHosts().placing(role: role, on: "box", root: "/x"), role) {
                XCTAssertEqual($0 as? CrewHosts.Failure, .roleName(role))
            }
        }
        XCTAssertThrowsError(try CrewHosts().placing(role: "dev", on: "box", root: "/x", session: "bad name")) {
            XCTAssertEqual($0 as? CrewHosts.Failure, .sessionName("bad name"))
        }
        XCTAssertTrue(CrewHosts.validMachine("build-box.example_1"))
        // What core calls machines: a-z, 0-9, `-_.`; one found on the network is `<name>~<4 hex>`; an uppercase
        // hostname or a name longer than core's 32 is not refused here, since it cannot break an address.
        for machine in ["laptop~a1b2", "1box", "a", String(repeating: "a", count: 32), "Build-Box", String(repeating: "a", count: 64)] {
            XCTAssertTrue(CrewHosts.validMachine(machine), machine)
        }
    }

    func testTheLaunchingSessionAndTheMachinesCoreAreNotedTogether() throws {
        let placed = try CrewHosts().placing(role: "dev", on: "box", root: "/x")
        let planned = try XCTUnwrap(placed.placement(on: "box"))
        for changed in [try CrewHosts().placing(role: "dev", on: "box", root: "/y"), try CrewHosts().placing(role: "qa", on: "box", root: "/x"), CrewHosts()] {
            XCTAssertThrowsError(try changed.launched(planned, on: "box", by: "s", core: nil)) {
                XCTAssertEqual($0 as? CrewHosts.Failure, .placementChanged(machine: "box"))
            }
        }
        let launched = try placed.launched(planned, on: "box", by: "crew-session", core: "46d00aaf")
        XCTAssertEqual(launched.placement(on: "box"), .init(role: "dev", root: "/x", session: "crew-session", core: "46d00aaf"))
        XCTAssertThrowsError(try placed.launched(planned, on: "nowhere", by: "s", core: nil))
        XCTAssertThrowsError(try placed.launched(planned, on: "box", by: "bad name", core: nil))
        XCTAssertThrowsError(try placed.launched(planned, on: "box", by: "s", core: "a b")) { XCTAssertEqual($0 as? CrewHosts.Failure, .coreID("a b")) }
        // Another root keeps what the launch noted; taking the role off and placing it again forgets it.
        XCTAssertEqual(try launched.placing(role: "dev", on: "box", root: "/y").placement(on: "box"),
                       .init(role: "dev", root: "/y", session: "crew-session", core: "46d00aaf"))
        XCTAssertEqual(try launched.removing(role: "dev").placing(role: "dev", on: "box", root: "/x").placement(on: "box"),
                       .init(role: "dev", root: "/x", session: nil))
    }

    func testRemovingAMachineOrARoleLeavesTheOthers() throws {
        let both = try hosts().placing(role: "dev", on: "gpu-box", root: "/srv/wooloo")
        XCTAssertEqual(both.removing(machine: "build-box").sorted.map(\.machine), ["gpu-box"])
        XCTAssertEqual(both.removing(role: "dev").sorted.map(\.machine), ["build-box"])
        XCTAssertTrue(both.removing(machine: "build-box").removing(machine: "gpu-box").isEmpty)
        XCTAssertEqual(both.removing(machine: "unknown"), both)
    }

    // MARK: The file

    func testTheFileHasATextThatDecodesToTheSameHosts() throws {
        var held = try hosts().placing(role: "dev", on: "gpu-box", root: "/srv/wooloo")
        held.hub = "lead"
        let text = held.encode()
        XCTAssertEqual(text, """
        {
          "format": 1,
          "hub": "lead",
          "machines": {
            "build-box": {"role": "dev-2", "root": "/home/ci/wooloo", "session": "wooloo"},
            "gpu-box": {"role": "dev", "root": "/srv/wooloo"}
          }
        }

        """)
        XCTAssertEqual(CrewHosts.decode(Array(text.utf8)), held)
    }

    func testTheIdOfTheMachinesCoreIsOneMoreKeyAndAFileWithoutItIsWrittenAsItWas() throws {
        let held = try hosts().launched(try XCTUnwrap(hosts().placement(on: "build-box")), on: "build-box", by: "wooloo", core: "46d00aaf")
        let text = held.encode()
        XCTAssertTrue(text.contains(#""build-box": {"role": "dev-2", "root": "/home/ci/wooloo", "session": "wooloo", "core": "46d00aaf"}"#), text)
        XCTAssertEqual(CrewHosts.decode(Array(text.utf8)), held)
        let before = "{\n  \"format\": 1,\n  \"machines\": {\n    \"box\": {\"role\": \"dev\", \"root\": \"/x\", \"session\": \"s\"}\n  }\n}\n"
        XCTAssertEqual(CrewHosts.decode(Array(before.utf8))?.encode(), before)
        for core in ["4", "\"\"", "\"a b\"", "null"] {
            XCTAssertNil(CrewHosts.decode(Array("{\"format\":1,\"machines\":{\"box\":{\"role\":\"dev\",\"root\":\"/x\",\"core\":\(core)}}}".utf8)), core)
        }
    }

    func testTheTextDoesNotDependOnTheOrderOfPlacing() throws {
        let one = try CrewHosts().placing(role: "a", on: "z-box", root: "/z").placing(role: "b", on: "a-box", root: "/a")
        let other = try CrewHosts().placing(role: "b", on: "a-box", root: "/a").placing(role: "a", on: "z-box", root: "/z")
        XCTAssertEqual(one.encode(), other.encode())
    }

    func testNothingPlacedIsAFileThatDecodesToNothing() {
        let text = CrewHosts().encode()
        XCTAssertEqual(text, "{\n  \"format\": 1,\n  \"machines\": {}\n}\n")
        XCTAssertEqual(CrewHosts.decode(Array(text.utf8)), CrewHosts())
    }

    func testAFileThatIsNotExactlyTheFormatDecodesToNothing() throws {
        func decode(_ text: String) -> CrewHosts? { CrewHosts.decode(Array(text.utf8)) }
        let good = #"{"format":1,"machines":{"box":{"role":"dev","root":"/x"}}}"#
        XCTAssertNotNil(decode(good))
        XCTAssertNil(decode(""))
        XCTAssertNil(decode("not json"))
        XCTAssertNil(decode("[]"))
        XCTAssertNil(decode(#"{"machines":{}}"#), "no format")
        XCTAssertNil(decode(#"{"format":2,"machines":{}}"#), "another format is not believed")
        XCTAssertNil(decode(#"{"format":"1","machines":{}}"#))
        XCTAssertNil(decode(#"{"format":1}"#), "no machines")
        XCTAssertNil(decode(#"{"format":1,"machines":[]}"#))
        XCTAssertNil(decode(#"{"format":1,"machines":{},"extra":true}"#), "an unknown key")
        XCTAssertNil(decode(#"{"format":1,"hub":3,"machines":{}}"#))
        XCTAssertNil(decode(#"{"format":1,"hub":"bad name","machines":{}}"#))
        XCTAssertNil(decode(#"{"format":1,"machines":{"box":{"role":"dev"}}}"#), "no root")
        XCTAssertNil(decode(#"{"format":1,"machines":{"box":{"root":"/x"}}}"#), "no role")
        XCTAssertNil(decode(#"{"format":1,"machines":{"box":{"role":"dev","root":"/x","note":"?"}}}"#))
        XCTAssertNil(decode(#"{"format":1,"machines":{"box":{"role":"dev","root":"/x","session":4}}}"#))
        XCTAssertNil(decode(#"{"format":1,"machines":{"box":"dev"}}"#))
    }

    func testAFileWithARuleBrokenDecodesToNothingEvenIfTheRestIsFine() {
        func decode(_ text: String) -> CrewHosts? { CrewHosts.decode(Array(text.utf8)) }
        // A relative root, a `..`, a root that `encode` would have written another way.
        XCTAssertNil(decode(#"{"format":1,"machines":{"box":{"role":"dev","root":"x"}}}"#))
        XCTAssertNil(decode(#"{"format":1,"machines":{"box":{"role":"dev","root":"/x/../y"}}}"#))
        XCTAssertNil(decode(#"{"format":1,"machines":{"box":{"role":"dev","root":"/x/"}}}"#))
        // One role on two machines.
        XCTAssertNil(decode(#"{"format":1,"machines":{"a":{"role":"dev","root":"/x"},"b":{"role":"dev","root":"/y"}}}"#))
        // A machine name that cannot be an address, a role or session that is not a name.
        XCTAssertNil(decode(#"{"format":1,"machines":{"a/b":{"role":"dev","root":"/x"}}}"#))
        XCTAssertNil(decode(#"{"format":1,"machines":{"a":{"role":"d v","root":"/x"}}}"#))
        XCTAssertNil(decode(#"{"format":1,"machines":{"a":{"role":"dev","root":"/x","session":"s s"}}}"#))
        // One bad machine among good ones: none is believed.
        XCTAssertNil(decode(#"{"format":1,"machines":{"a":{"role":"dev","root":"/x"},"b":{"role":"qa","root":"y"}}}"#))
    }

    func testAFileOverTheLimitDecodesToNothing() throws {
        let padding = String(repeating: " ", count: CrewHosts.maxFile)
        let text = #"{"format":1,"machines":{}}"# + padding
        XCTAssertNil(CrewHosts.decode(Array(text.utf8)))
        XCTAssertNotNil(CrewHosts.decode(Array(#"{"format":1,"machines":{}}"#.utf8)))
    }

    func testTheHubIsOptionalAndIsAName() throws {
        let withHub = CrewHosts(hub: "lead")
        XCTAssertEqual(CrewHosts.decode(Array(withHub.encode().utf8))?.hub, "lead")
        XCTAssertNil(CrewHosts.decode(Array(CrewHosts().encode().utf8))?.hub)
    }
}
