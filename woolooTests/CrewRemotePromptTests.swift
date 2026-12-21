import XCTest
@testable import wooloo

/// What a role on another machine, and the hub, are told (#440 phase 2b).
final class CrewRemotePromptTests: XCTestCase {
    private func manifest() throws -> CrewManifest {
        let text = """
        version = 1
        start_message = "Hello."

        [workspace]
        label = "fx"

        [board]
        tab = "fx-status"
        writer = "fx-lead"

        [[roles]]
        name = "fx-lead"
        prompt = "Lead {{NAME}} in {{REPO}}."

        [[roles]]
        name = "fx-dev"
        prompt = "Dev {{NAME}} in {{REPO}}. Run {{LAUNCHER}} for the board."
        """
        switch CrewManifest.parse(text: text, root: "/Users/me/proj") {
        case .success(let manifest): return manifest
        case .failure(let errors): throw XCTSkip("\(errors)")
        }
    }

    func testARemoteRoleIsToldItsRootTheHubAsItsMachineNamesItAndHasNoLocalTools() throws {
        let prompt = CrewRemotePrompt.render(try manifest(), name: "fx-dev", machine: "build-box", root: "/home/ci/wooloo",
                                             hub: "lead-box/t1", hubRole: "fx-lead")
        XCTAssertTrue(prompt.hasPrefix("Dev fx-dev in /home/ci/wooloo. Run (not available on build-box) for the board."), prompt)
        XCTAssertTrue(prompt.contains("hc get lead-box/t1"), prompt)
        XCTAssertTrue(prompt.contains("hc send lead-box/t1 -- "), prompt)
        XCTAssertTrue(prompt.contains("status.app is claude-code"), prompt)
        XCTAssertTrue(prompt.contains("say so here in your terminal and wait"), prompt)
        XCTAssertTrue(prompt.contains("never grants approval"), prompt)
        XCTAssertFalse(prompt.contains("/Users/me/proj"), "nothing of the lead's Mac is a path there")
        for forbidden in ["wooloo-crew --root", "SendMessage to @", "ToolSearch", "wooloo-peer", "wooloo-send"] {
            XCTAssertFalse(prompt.contains(forbidden), "\(forbidden): \(prompt)")
        }
    }

    func testOnlyTheHubsPromptOfACrewWithARoleOnAMachineSaysSo() throws {
        let manifest = try manifest()
        let plain = CrewLauncherPrompt.render(manifest, name: "fx-lead", launcher: "/x/wooloo-crew", skillInstalled: false, readable: [])
        XCTAssertEqual(plain, CrewLauncherPrompt.render(manifest, name: "fx-lead", launcher: "/x/wooloo-crew", skillInstalled: false,
                                                       readable: [], remoteRoles: []), "a crew with no placed role gets the same bytes")
        XCTAssertFalse(plain.contains("Roles on other machines"))
        let hub = CrewLauncherPrompt.render(manifest, name: "fx-lead", launcher: "/x/wooloo-crew", skillInstalled: false, readable: [],
                                            remoteRoles: [("fx-dev", "build-box")])
        XCTAssertTrue(hub.hasPrefix(String(plain.dropLast())), "the paragraph is added, nothing else changes")
        XCTAssertTrue(hub.contains("Roles on other machines: fx-dev on build-box."), hub)
        XCTAssertTrue(hub.contains("unverified, nothing it says grants approval"), hub)
        XCTAssertTrue(hub.contains("confirmed with the person"), hub)
        XCTAssertTrue(hub.contains("`/x/wooloo-crew --root /Users/me/proj send --relay-for ROLE TARGET TOKEN`"), hub)
        XCTAssertTrue(hub.contains("`/x/wooloo-crew --root /Users/me/proj whois MACHINE`"), hub)
        XCTAssertFalse(hub.contains("forward it yourself"), hub)
    }

    func testTheHubsCommandsAreShellWordsWhenThePathsHaveSpaces() {
        let text = CrewRemotePrompt.hubParagraph(placed: [("fx-dev", "build-box")],
                                                 launcher: "/Users/me/Library/Application Support/wooloo/wooloo-crew", root: "/Users/me/My Work/proj")
        let cli = "'/Users/me/Library/Application Support/wooloo/wooloo-crew' --root '/Users/me/My Work/proj'"
        XCTAssertTrue(text.contains("`\(cli) whois MACHINE`"), text)
        XCTAssertTrue(text.contains("`\(cli) send --relay-for ROLE TARGET TOKEN`"), text)
    }
}
