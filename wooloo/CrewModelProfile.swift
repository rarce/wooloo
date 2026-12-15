import Foundation

/// The models the editor offers, and the profiles that choose them together: three presets of
/// `model`, `effort` and `fallback_model` for the crew's coordinator and for its other roles.
///
/// A profile is not stored. Applying one writes ordinary values into the draft, in `crew.toml`'s own
/// keys, so a crew stays valid for herdr-crew and a saved crew shows "Custom" or the profile its
/// values happen to match. It never touches the other Claude options, so nothing it does is sensitive.
enum CrewModelCatalog {
    struct Entry: Equatable, Identifiable, Sendable {
        let name: String
        let note: String
        var id: String { name }
    }

    /// Aliases Claude Code takes for `--model`; any other name is accepted as written, since the
    /// catalog of a Claude account and of its gateways changes faster than wooloo does.
    static let aliases = [
        Entry(name: "opus", note: "Most capable"),
        Entry(name: "sonnet", note: "Balanced"),
        Entry(name: "haiku", note: "Fastest, cheapest"),
        Entry(name: "opusplan", note: "Opus to plan, Sonnet to build"),
        Entry(name: "sonnet[1m]", note: "Sonnet with the 1M context"),
        Entry(name: "opus[1m]", note: "Opus with the 1M context"),
    ]

    static let efforts = CrewManifest.ClaudeOptions.efforts

    /// Why a model name cannot be written; nil when it can. Anything herdr-crew reads is fine.
    static func problem(model: String) -> String? {
        CrewManifest.ClaudeOptions(model: model).problems.first
    }

    /// The note of an alias, for a model that is one.
    static func note(for model: String) -> String? { aliases.first { $0.name == model }?.note }
}

struct CrewModelProfile: Identifiable, Equatable, Sendable {
    /// A role's `model`, `effort` and `fallback_model`.
    struct Choice: Equatable, Sendable {
        var model: String?
        var effort: String?
        var fallbackModel: String?

        var options: CrewManifest.ClaudeOptions {
            CrewManifest.ClaudeOptions(model: model, effort: effort, fallbackModel: fallbackModel)
        }
    }

    let id: String
    let title: String
    let detail: String
    /// The board writer, which plans and reviews.
    let coordinator: Choice
    /// Every other role.
    let others: Choice

    /// The profiles. This is the one table to tune: values here are the only place that names a model.
    static let all = [
        CrewModelProfile(id: "economy", title: "Economy",
                         detail: "Sonnet coordinates; Haiku does the rest, at low effort.",
                         coordinator: Choice(model: "sonnet", effort: "low", fallbackModel: "haiku"),
                         others: Choice(model: "haiku", effort: "low", fallbackModel: nil)),
        CrewModelProfile(id: "balanced", title: "Balanced",
                         detail: "Opus coordinates; Sonnet does the rest, at medium effort.",
                         coordinator: Choice(model: "opus", effort: "medium", fallbackModel: "sonnet"),
                         others: Choice(model: "sonnet", effort: "medium", fallbackModel: "haiku")),
        CrewModelProfile(id: "quality", title: "Quality",
                         detail: "Opus everywhere, at high effort.",
                         coordinator: Choice(model: "opus", effort: "high", fallbackModel: "sonnet"),
                         others: Choice(model: "opus", effort: "high", fallbackModel: "sonnet")),
    ]

    /// Writes this profile into `draft`: the crew's defaults are the other roles' choice, and the
    /// coordinator gets its own where that differs. A role that already has model options of its own
    /// keeps them unless `overwritingRoles`, which clears them so the profile reaches every role.
    func apply(to draft: inout CrewDraft, overwritingRoles: Bool = false) {
        var defaults = draft.defaults
        defaults.model = others.model
        defaults.effort = others.effort
        defaults.fallbackModel = others.fallbackModel
        draft.defaults = defaults
        for index in draft.roles.indices {
            let isWriter = draft.roles[index].id == draft.writer
            let has = Self.hasOwnModelOptions(draft.roles[index].claude)
            guard overwritingRoles || !has else { continue }
            var settings = draft.roles[index].claude
            settings.model = nil
            settings.effort = nil
            settings.fallbackModel = nil
            if isWriter && coordinator != others {
                settings.model = coordinator.model
                settings.effort = coordinator.effort
                settings.fallbackModel = coordinator.fallbackModel
            }
            draft.roles[index].claude = settings
        }
    }

    /// The profile whose values `draft` has: the crew's defaults are the others' choice, the board
    /// writer's own come out as the coordinator's, and no other role has options of its own.
    static func matching(_ draft: CrewDraft) -> CrewModelProfile? {
        all.first { profile in
            guard profile.others.options == draft.defaults.manifestOptions else { return false }
            return draft.roles.allSatisfy { role in
                let own = role.claude.manifestOptions
                if role.id == draft.writer {
                    return own == (profile.coordinator == profile.others ? CrewManifest.ClaudeOptions() : profile.coordinator.options)
                }
                return own == CrewManifest.ClaudeOptions()
            }
        }
    }

    /// Whether a role has model options that a profile did not put there: the person's own, which a
    /// profile leaves alone. What a profile wrote earlier is the profile's, and the next one replaces it.
    static func hasOwnModelOptions(_ settings: CrewClaudeSettings) -> Bool {
        let options = settings.manifestOptions
        guard options != CrewManifest.ClaudeOptions() else { return false }
        return !all.contains { options == $0.coordinator.options || options == $0.others.options }
    }

    /// How many roles other than the one `profile` would set have model options a profile leaves alone.
    static func rolesKeepingTheirOwn(_ draft: CrewDraft) -> [String] {
        draft.roles.filter { hasOwnModelOptions($0.claude) }.map(\.name)
    }
}
