import XCTest
@testable import wooloo

/// What the person is asked to accept before a role runs on another machine, and when
/// (`docs/crew-remote-hosts.md` §4, task 1.2 of `crew-remote-hosts`).
final class CrewHostsConsentTests: XCTestCase {
    private let text = CrewHostsConsent.text(machine: "build-box", hub: "lead")

    func testTheTextStatesTheScopeTheUserAccepted() {
        XCTAssertEqual(text, "Any process of that account on build-box can type into lead’s terminal as if it were you, read its "
            + "screen and scrollback, and read its record (the command line, with the conversation’s id). That access survives "
            + "restarts of the core and of lead’s agent in the same terminal, and removing the machine only suspends it. "
            + "It ends only when lead’s terminal is replaced by a new one: the Revoke button does that, and closing "
            + "lead’s tab deletes its record, which ends it too.")
    }

    /// Each part of the accepted scope, so that dropping one is a failing test and not a quiet edit.
    func testEveryPartOfTheScopeIsInTheText() {
        for part in ["type into", "as if it were you", "read its screen and scrollback", "read its record",
                     "the command line, with the conversation’s id", "survives restarts of the core", "of lead’s agent in the same terminal",
                     "removing the machine only suspends it", "only when lead’s terminal is replaced by a new one",
                     "the Revoke button", "closing lead’s tab deletes its record"] {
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
