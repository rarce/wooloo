import XCTest
@testable import wooloo

/// The `terminal.run` of a role on another machine (`docs/crew-remote-hosts.md` §8, task 2.1).
final class CrewRemoteLaunchTests: XCTestCase {
    private let labels = ["herdr.space": "w1", "crew.project": "crew-1", "crew.kind": "claude", "crew.session": "u1", "crew.tab": "dev"]
    private var terminal: CrewRemoteLaunch.Terminal {
        .init(machine: "build-box", hub: "t3", root: "/home/ci/wooloo", instance: "ab12cd34", labels: labels)
    }

    func testTheRunNamesTheMachineTheHubAndKeepsTheRoleAliveWithoutItsParent() throws {
        let run = CrewRemoteLaunch.runParameters(terminal)
        XCTAssertEqual(run["on"] as? String, "build-box")
        XCTAssertEqual(run["caller"] as? String, "t3")
        XCTAssertEqual(run["cwd"] as? String, "/home/ci/wooloo")
        XCTAssertEqual(run["outlive_parent"] as? Bool, true)
        XCTAssertEqual(run["keep"] as? Bool, true)
        XCTAssertEqual(run["no_notify"] as? Bool, true)
        XCTAssertNil(run["parent"], "A parent would not be the one the machine calls back")
        XCTAssertNil(run["no_parent"], "no_parent would drop the caller, and with it the way back")
        XCTAssertNil(run["die_with_parent"], "It is ignored, and outlive_parent is the way")
        XCTAssertEqual(Set(run.keys), ["on", "argv", "cwd", "labels", "caller", "outlive_parent", "no_notify", "keep"])
    }

    func testTheLabelsAreTheLocalOnesPlusTheHubAndTheLaunchNonce() throws {
        let given = try XCTUnwrap(CrewRemoteLaunch.runParameters(terminal)["labels"] as? [String: String])
        XCTAssertEqual(given, labels.merging(["crew.hub": "t3", "crew.core": "ab12cd34"]) { $1 })
        XCTAssertEqual(CrewRemoteLaunch.hubLabel, "crew.hub")
    }

    func testTheShellCarriesNoPathOfTheLeadsMac() throws {
        let argv = CrewRemoteLaunch.argv(instance: "ab12cd34")
        XCTAssertEqual(argv, ["/usr/bin/env", "-u", "HC_SOCKET", "WOOLOO_CREW_INSTANCE=ab12cd34", "CREW_HOST=herdr-core",
                              "/bin/sh", "-c", "exec \"${SHELL:-/bin/sh}\" -l"])
        for word in argv {
            XCTAssertFalse(word.contains("CREW_HC_BIN") || word.contains("HC_SESSION"), word)
        }
        XCTAssertEqual(CrewRemoteLaunch.runParameters(terminal)["argv"] as? [String], argv)
        // Put back in a terminal whose shell core replaced: the same shell, told from core's by its `-i`.
        XCTAssertEqual(CrewRemoteLaunch.argv(instance: "ab12cd34", interactive: true), argv.dropLast() + ["exec \"${SHELL:-/bin/sh}\" -l -i"])
    }

    func testTheTokenSaysMachineLaunchAndConversation() {
        XCTAssertEqual(CrewRemoteLaunch.token(machine: "build-box", instance: "ab12cd34", session: "u1"), "build-box:ab12cd34:u1")
    }

    func testAStartAsksForEachMachineOnceAndNothingForOnesAccepted() {
        let accepted = [CrewHostsConsent.accepting(CrewHostsConsent.request(machine: "alpha", hub: "lead"))]
        XCTAssertEqual(CrewRemoteLaunch.consents(starting: [], hub: "lead", accepted: []), [])
        XCTAssertEqual(CrewRemoteLaunch.consents(starting: ["zeta", "alpha", "zeta"], hub: "lead", accepted: accepted),
                       [CrewHostsConsent.request(machine: "zeta", hub: "lead")])
        XCTAssertEqual(CrewRemoteLaunch.consents(starting: ["beta", "alpha"], hub: "lead", accepted: []).map(\.machine), ["alpha", "beta"])
        XCTAssertEqual(CrewRemoteLaunch.consents(starting: ["alpha"], hub: "other", accepted: accepted).count, 1, "Another hub asks again")
    }
}
