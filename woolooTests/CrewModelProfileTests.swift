import XCTest
@testable import wooloo

final class CrewModelProfileTests: XCTestCase {
    private let root = "/x/repo"

    private var text = ""

    private func draft(_ names: [String] = ["lead", "dev", "reviewer"]) throws -> CrewDraft {
        var text = """
        version = 1

        [workspace]
        label = "fx"

        [board]
        tab = "fx-status"
        writer = "\(names[0])"

        """
        for name in names { text += "\n[[roles]]\nname = \"\(name)\"\nprompt = \"{{NAME}}.\"\n" }
        self.text = text
        guard case .success(let manifest) = CrewManifest.parse(text: text, root: root) else { throw CrewSaveError.changed }
        return CrewDraft(reply: .native(root: root, manifest: manifest, exists: true, sibling: .missing))
    }

    func testEveryProfileIsValidForHerdrCrew() {
        XCTAssertEqual(CrewModelProfile.all.map(\.id), ["economy", "balanced", "quality"])
        for profile in CrewModelProfile.all {
            for choice in [profile.coordinator, profile.others] {
                XCTAssertEqual(choice.options.problems, [], profile.id)
                XCTAssertNotNil(choice.model)
                XCTAssertNotNil(choice.effort)
            }
        }
    }

    func testAProfileWritesValuesForTheCrewAndItsCoordinator() throws {
        var draft = try draft()
        let balanced = try XCTUnwrap(CrewModelProfile.all.first { $0.id == "balanced" })
        balanced.apply(to: &draft)
        XCTAssertEqual(draft.defaults.manifestOptions, balanced.others.options)
        XCTAssertEqual(draft.roles[0].claude.manifestOptions, balanced.coordinator.options, "The board writer")
        XCTAssertEqual(draft.roles[1].claude.manifestOptions, CrewManifest.ClaudeOptions())
        XCTAssertEqual(CrewModelProfile.matching(draft)?.id, "balanced")
        // Nothing else is touched: no permission, tool or directory option.
        XCTAssertNil(draft.defaults.permissionMode)
        XCTAssertEqual(draft.roles.map(\.claude.siblingValues.isEmpty), [true, true, true])
    }

    func testAProfileWithTheSameChoiceForEveryoneSetsNoRoleOptions() throws {
        var draft = try draft()
        try XCTUnwrap(CrewModelProfile.all.first { $0.id == "quality" }).apply(to: &draft)
        XCTAssertEqual(draft.roles.map(\.claude.manifestOptions), [CrewManifest.ClaudeOptions](repeating: .init(), count: 3))
        XCTAssertEqual(CrewModelProfile.matching(draft)?.id, "quality")
    }

    func testARoleWithOptionsOfItsOwnKeepsThemUnlessToldOtherwise() throws {
        var draft = try draft()
        draft.roles[1].claude.model = "opusplan"
        draft.roles[1].claude.permissionMode = "plan"
        let economy = try XCTUnwrap(CrewModelProfile.all.first { $0.id == "economy" })
        economy.apply(to: &draft)
        XCTAssertEqual(draft.roles[1].claude.model, "opusplan")
        XCTAssertNil(CrewModelProfile.matching(draft), "A crew whose role differs is Custom")
        XCTAssertEqual(CrewModelProfile.rolesKeepingTheirOwn(draft), ["dev"])
        economy.apply(to: &draft, overwritingRoles: true)
        XCTAssertNil(draft.roles[1].claude.model)
        XCTAssertEqual(draft.roles[1].claude.permissionMode, "plan", "Only the model options are a profile's to change")
        XCTAssertEqual(CrewModelProfile.matching(draft)?.id, "economy")
    }

    func testChangingProfileClearsTheWritersPreviousChoice() throws {
        var draft = try draft()
        try XCTUnwrap(CrewModelProfile.all.first { $0.id == "balanced" }).apply(to: &draft)
        // The coordinator's own options came from a profile, which is not the same as the person's own.
        try XCTUnwrap(CrewModelProfile.all.first { $0.id == "quality" }).apply(to: &draft, overwritingRoles: true)
        XCTAssertEqual(draft.roles[0].claude.manifestOptions, CrewManifest.ClaudeOptions())
        XCTAssertEqual(CrewModelProfile.matching(draft)?.id, "quality")
    }

    func testTheProfileSurvivesASave() throws {
        var draft = try draft()
        try XCTUnwrap(CrewModelProfile.all.first { $0.id == "economy" }).apply(to: &draft)
        let saved = try CrewManifestEditor.render(draft, over: text, root: root).text
        guard case .success(let manifest) = CrewManifest.parse(text: saved, root: root) else { return XCTFail(saved) }
        let reopened = CrewDraft(reply: .native(root: root, manifest: manifest, exists: true, sibling: .missing))
        XCTAssertEqual(CrewModelProfile.matching(reopened)?.id, "economy")
        XCTAssertEqual(manifest.roles.map(\.claude.model), ["sonnet", "haiku", "haiku"])
    }

    func testTheCatalogOffersAliasesAndAcceptsAnyName() {
        XCTAssertTrue(CrewModelCatalog.aliases.map(\.name).contains("opus"))
        XCTAssertNil(CrewModelCatalog.problem(model: "opus"))
        XCTAssertNil(CrewModelCatalog.problem(model: "claude-opus-5-5"))
        XCTAssertNil(CrewModelCatalog.problem(model: "my-gateway/model v2"))
        XCTAssertNotNil(CrewModelCatalog.problem(model: ""))
        XCTAssertNotNil(CrewModelCatalog.problem(model: "-x"))
        XCTAssertEqual(CrewModelCatalog.note(for: "haiku"), "Fastest, cheapest")
        XCTAssertNil(CrewModelCatalog.note(for: "something-else"))
        XCTAssertEqual(CrewModelCatalog.efforts, ["low", "medium", "high", "xhigh", "max"])
    }
}
