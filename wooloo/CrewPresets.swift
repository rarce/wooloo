import Foundation

/// The four workflows `herdr-crew init` offers, ported from its `init.rs` (pinned revision): their roles,
/// the responsibilities, reporting and isolation sentences of each role's prompt, and the workflow line of
/// the crew's `common_prompt`. `CrewInitManifestTests` renders every preset and compares it with what the
/// helper wrote, byte for byte, so a change here that the helper does not make is caught.
enum CrewPreset: String, CaseIterable, Identifiable, Sendable {
    case solo, review, parallel, research

    var id: String { rawValue }

    /// What a role does in a workflow.
    enum Duty: Sendable { case solo, lead, developer, reviewer, researcher }

    struct RoleSpec: Equatable, Sendable {
        let suffix: String
        let duty: Duty
    }

    /// How a preset uses worktrees.
    enum Checkout: Sendable {
        /// Everyone shares the main checkout.
        case shared
        /// The developers and the reviewer may have worktrees of their own, or share the checkout.
        case either
        /// The developers and the reviewer always have worktrees of their own.
        case worktrees
    }

    /// The workflow in the helper's words: its name, how many sessions, and the shape of the work.
    var summary: String {
        switch self {
        case .solo: "Solo developer (1 session): focused fixes and sequential work; start here if unsure"
        case .review: "Reviewed delivery (3 sessions): lead, developer, reviewer; implement -> review -> integrate"
        case .parallel: "Parallel implementation (4 sessions): lead, two developers, reviewer; separate components in worktrees"
        case .research: "Investigation (3 sessions): lead and two researchers; independent hypotheses -> evidence -> one decision"
        }
    }

    var title: String {
        switch self {
        case .solo: "Solo developer"
        case .review: "Reviewed delivery"
        case .parallel: "Parallel implementation"
        case .research: "Investigation"
        }
    }

    var roles: [RoleSpec] {
        switch self {
        case .solo: [RoleSpec(suffix: "dev", duty: .solo)]
        case .review: [RoleSpec(suffix: "lead", duty: .lead), RoleSpec(suffix: "dev", duty: .developer),
                       RoleSpec(suffix: "reviewer", duty: .reviewer)]
        case .parallel: [RoleSpec(suffix: "lead", duty: .lead), RoleSpec(suffix: "dev-a", duty: .developer),
                         RoleSpec(suffix: "dev-b", duty: .developer), RoleSpec(suffix: "reviewer", duty: .reviewer)]
        case .research: [RoleSpec(suffix: "lead", duty: .lead), RoleSpec(suffix: "research-a", duty: .researcher),
                         RoleSpec(suffix: "research-b", duty: .researcher)]
        }
    }

    var checkout: Checkout {
        switch self {
        case .solo, .research: .shared
        case .review: .either
        case .parallel: .worktrees
        }
    }

    /// The crew's first line of `common_prompt`, after "Workflow: ".
    var workflow: String {
        switch self {
        case .solo: "Understand -> implement -> validate -> deliver. Use a separate review only when it answers a concrete question."
        case .review: "Acceptance -> implementation -> review -> corrections -> integration -> combined validation. The reviewer waits for a specific commit; sessions need not work simultaneously."
        case .parallel: "Acceptance and common base -> agreed interfaces -> independent components -> commit review -> ordered integration -> combined validation. Assign dev-a and dev-b distinct files; give shared models, schemas and lockfiles one owner."
        case .research: "Common reproduction -> independent hypotheses -> evidence reports -> comparison by the lead -> one implementation decision. Researchers do not produce competing patches by default; the lead assigns or performs the chosen fix afterwards."
        }
    }

    /// `duty_responsibilities`.
    func responsibilities(of duty: Duty) -> String {
        switch duty {
        case .solo:
            "Own the full task: clarify acceptance, reproduce or understand the problem, implement a focused change, and validate it using the repository's actual commands. Keep investigation, editing and test feedback in one loop. Report the result and remaining limitations to the user."
        case .lead where self == .research:
            "Define a common reproduction and independent hypotheses for research-a and research-b. Assign a bounded question, expected evidence and stopping condition to each researcher. Compare their reports, resolve contradictions with observations, and select one implementation decision. Perform or assign the chosen fix after consolidation, and validate the result before reporting it to the user."
        case .lead:
            "Coordinate the user's task. Define acceptance, dependencies, base commit, file ownership and a bounded assignment for each worker. Agree interfaces before parallel edits. Collect evidence and exact commits, request corrections, and integrate only reviewed deliveries in dependency order. Validate the combined result before accepting it. Handle requirements and architecture decisions yourself unless a separate investigation is useful."
        case .developer:
            "Implement only your assigned component. Reproduce relevant failures, preserve interfaces and file ownership, make focused changes, and run relevant reproduction and regression checks. Deliver the exact commit, affected files, commands and results, and limitations to the coordinator. Address reviewer findings; do not integrate another worker's changes yourself."
        case .reviewer:
            "Review the exact delivered commit against its acceptance criteria. Check correctness, regressions, interfaces and missing validation. Return actionable findings with file locations, consequences and reproduction steps. Request changes or explicitly accept with evidence. Do not silently fix the implementation; the developer owns corrections and the coordinator owns integration."
        case .researcher:
            "Investigate only the assigned hypothesis or question. Gather commands, observations, relevant code locations and primary references. Explain evidence for and against the hypothesis, uncertainty and a recommended next step. Report to the coordinator before any implementation. Do not edit source files, change Git state, or start shared services."
        }
    }

    /// The isolation sentence of a role's prompt.
    static func isolation(worktree: Bool) -> String {
        worktree
            ? "You work in an isolated worktree. New worktrees start with detached HEAD from the configured remote base and do not inherit the lead's local edits. Check the assigned base and existing changes, then create a task branch before committing. For review, inspect the delivered commit and validate that exact version in your worktree without discarding local work. Git references are shared: never reset or delete another session's branch."
            : "You share the main checkout. Preserve the user's changes and do not switch or reset branches while other sessions use it. Only the assigned implementer edits source files; review and research are read-only. Coordinate validation commands that generate files with the implementer."
    }
}
