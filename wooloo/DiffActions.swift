import Foundation

/// What a person can do with part of a diff.
enum DiffAction: String, CaseIterable, Sendable {
    case stage, unstage, discard, addNote, openAtLine
}

/// What an action is aimed at.
enum DiffTarget: Equatable, Sendable {
    case file(DiffFileKey)
    case hunk(DiffHunkID)
    case lines([DiffLineID])
}

enum DiffActionAvailability: Equatable, Sendable {
    case available
    /// Not now, and why when there is something to say (a binary file, a scope that only reads).
    case unavailable(reason: String?)

    var isAvailable: Bool { self == .available }
}

/// The part of a diff view that acts, so the table asks it instead of knowing about Git or notes.
/// A view with no actions has `NoDiffActions`.
protocol DiffActions: Sendable {
    func availability(of action: DiffAction, for target: DiffTarget) -> DiffActionAvailability
    func perform(_ action: DiffAction, on target: DiffTarget) async throws
    /// Whether a header row shows a button for the action at all. A view that never runs it here leaves it out rather
    /// than show it disabled; its menu item and key still say why (#417 N8).
    func offersButton(_ action: DiffAction, for target: DiffTarget) -> Bool
}

extension DiffActions {
    func offersButton(_ action: DiffAction, for target: DiffTarget) -> Bool { true }
}

struct NoDiffActions: DiffActions {
    func availability(of action: DiffAction, for target: DiffTarget) -> DiffActionAvailability {
        .unavailable(reason: nil)
    }

    func perform(_ action: DiffAction, on target: DiffTarget) async throws {}
}
