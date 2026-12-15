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

    // MARK: A fallback that is the model

    func testAFallbackThatIsTheModelBlocksTheSave() throws {
        var draft = try draft()
        XCTAssertNil(draft.saveBlocker)
        // By hand: the role's own model against the crew's fallback.
        draft.defaults.fallbackModel = "haiku"
        draft.roles[1].claude.model = "haiku"
        XCTAssertNil(draft.modelConflict(for: draft.roles[0]))
        XCTAssertTrue(draft.modelConflict(for: draft.roles[1])?.contains("the same as the model (haiku)") == true)
        XCTAssertTrue(draft.saveBlocker?.hasPrefix("dev: the fallback model is the same") == true, draft.saveBlocker ?? "nil")
        draft.roles[1].claude.model = "sonnet"
        XCTAssertNil(draft.saveBlocker)
        // The crew's own pair, and a list of fallbacks.
        draft.defaults.model = "haiku"
        XCTAssertTrue(draft.saveBlocker?.hasPrefix("Crew defaults: the fallback model") == true, draft.saveBlocker ?? "nil")
        draft.defaults.model = "opus"
        draft.roles[2].claude.fallbackModel = "sonnet, opus"
        XCTAssertTrue(draft.saveBlocker?.hasPrefix("reviewer: the fallback model") == true, draft.saveBlocker ?? "nil")
        draft.roles[2].claude.fallbackModel = "sonnet"
        XCTAssertNil(draft.saveBlocker)
    }

    func testApplyingAProfileOverARoleThatKeepsItsModelCanLeaveTheConflictAndSaysSo() throws {
        var draft = try draft()
        draft.roles[1].claude.model = "haiku"
        // Balanced makes haiku the crew's fallback; dev keeps its own model.
        try XCTUnwrap(CrewModelProfile.all.first { $0.id == "balanced" }).apply(to: &draft)
        XCTAssertEqual(draft.defaults.fallbackModel, "haiku")
        XCTAssertEqual(draft.roles[1].claude.model, "haiku")
        XCTAssertNotNil(draft.modelConflict(for: draft.roles[1]))
        XCTAssertNotNil(draft.saveBlocker, "It is not saved by accident")
        // Replacing the role's options is the way out, and the profile is then Balanced.
        try XCTUnwrap(CrewModelProfile.all.first { $0.id == "balanced" }).apply(to: &draft, overwritingRoles: true)
        XCTAssertNil(draft.saveBlocker)
        XCTAssertEqual(CrewModelProfile.matching(draft)?.id, "balanced")
    }

    func testEveryProfileIsFreeOfTheConflictItself() throws {
        for profile in CrewModelProfile.all {
            var draft = try draft()
            profile.apply(to: &draft)
            XCTAssertNil(draft.saveBlocker, profile.id)
        }
    }

    func testClearingACustomStartMessageKeepsItCustom() {
        typealias Text = CrewOptionsText
        XCTAssertEqual(Text.startMode(nil, custom: false), .inherit)
        XCTAssertEqual(Text.startMode("", custom: false), .noMessage, "An explicit None")
        XCTAssertEqual(Text.startMode("Hi", custom: true), .custom)
        XCTAssertEqual(Text.startMode("", custom: true), .custom, "Emptied while typing: the field stays")
        XCTAssertTrue(Text.startsCustom("Hi"))
        XCTAssertFalse(Text.startsCustom(""))
        XCTAssertFalse(Text.startsCustom(nil))
    }
}
