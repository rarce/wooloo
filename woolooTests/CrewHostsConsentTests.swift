import XCTest
@testable import wooloo

/// What the person is asked to accept before a role runs on another machine, and when
/// (`docs/crew-remote-hosts.md` §4, task 1.2 of `crew-remote-hosts`).
final class CrewHostsConsentTests: XCTestCase {
    private let text = CrewHostsConsent.text(machine: "build-box", hub: "lead")

    func testTheTextStatesTheScopeTheUserAccepted() {
        XCTAssertEqual(text, """
        Any program of your account on build-box can type into lead’s terminal and read it, as if it were you, and so run commands on this Mac.
        They can read its screen, its scrollback and its record: the command line, with the conversation’s id.
        The access stays when herdr-core restarts, and when lead’s agent restarts in the same terminal. Removing build-box only suspends it.
        It ends only when lead’s terminal is replaced by a new one, which the Revoke button does, or when you close lead’s tab, which deletes its record.
        """)
    }

    /// Each part of the accepted scope, so that dropping one is a failing test and not a quiet edit.
    func testEveryPartOfTheScopeIsInTheText() {
        for part in ["type into", "as if it were you", "run commands on this Mac", "its screen", "its scrollback", "its record", "the command line, with the conversation’s id",
                     "stays when herdr-core restarts", "lead’s agent restarts in the same terminal", "Removing build-box only suspends it",
                     "only when lead’s terminal is replaced by a new one", "the Revoke button", "close lead’s tab, which deletes its record"] {
            XCTAssertTrue(text.contains(part), part)
        }
        XCTAssertTrue(text.contains("build-box") && text.contains("lead"))
    }

    func testTheRequestCarriesTheMachineTheHubAndTheText() {
        XCTAssertEqual(CrewHostsConsent.request(machine: "build-box", hub: "lead"),
                       .init(machine: "build-box", hub: "lead", text: text))
    }

    func testAssigningAMachineAlwaysAsks() {
        let accepted = [CrewHostsConsent.accepting(CrewHostsConsent.request(machine: "build-box", hub: "lead", core: "box-1"))]
        XCTAssertEqual(CrewHostsConsent.required(at: .assigning, machine: "build-box", hub: "lead", core: "box-1", accepted: []),
                       CrewHostsConsent.request(machine: "build-box", hub: "lead", core: "box-1"))
        XCTAssertNotNil(CrewHostsConsent.required(at: .assigning, machine: "build-box", hub: "lead", core: "box-1", accepted: accepted),
                        "a person in front of the control is asked again")
    }

    func testTheFirstStartOfARoleOnAMachineAsksAndAnAnswerForTheSameScopeDoesNot() {
        let request = CrewHostsConsent.request(machine: "build-box", hub: "lead", core: "box-1")
        XCTAssertEqual(CrewHostsConsent.required(at: .starting, machine: "build-box", hub: "lead", core: "box-1", accepted: []), request)
        let accepted = [CrewHostsConsent.accepting(request)]
        XCTAssertNil(CrewHostsConsent.required(at: .starting, machine: "build-box", hub: "lead", core: "box-1", accepted: accepted))
    }

    func testAnAnswerIsForOneMachineOneHubAndOneText() {
        let request = CrewHostsConsent.request(machine: "build-box", hub: "lead", core: "box-1")
        let accepted = [CrewHostsConsent.accepting(request)]
        XCTAssertNotNil(CrewHostsConsent.required(at: .starting, machine: "gpu-box", hub: "lead", core: "box-1", accepted: accepted))
        XCTAssertNotNil(CrewHostsConsent.required(at: .starting, machine: "build-box", hub: "other-lead", core: "box-1", accepted: accepted))
        for other in ["box-2", "", nil] {
            XCTAssertNotNil(CrewHostsConsent.required(at: .starting, machine: "build-box", hub: "lead", core: other, accepted: accepted), "another machine, or one not known")
        }
        // A scope that was worded otherwise when it was accepted is not this one.
        let older = CrewHostsConsent.Accepted(machine: "build-box", hub: "lead", text: "an older wording", core: "box-1")
        XCTAssertNotNil(CrewHostsConsent.required(at: .starting, machine: "build-box", hub: "lead", core: "box-1", accepted: [older]))
    }

    func testARoleThatRunsLocallyIsNeverAsked() {
        XCTAssertNil(CrewHostsConsent.required(at: .assigning, machine: nil, hub: "lead", core: "box-1", accepted: []))
        XCTAssertNil(CrewHostsConsent.required(at: .starting, machine: nil, hub: "lead", core: "box-1", accepted: []))
    }
}
