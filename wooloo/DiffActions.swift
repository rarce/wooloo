import Foundation

/// What a person can do with part of a diff.
enum DiffAction: String, CaseIterable, Sendable {
    case stage, unstage, discard, addNote, openAtLine, markViewed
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
}

struct NoDiffActions: DiffActions {
    func availability(of action: DiffAction, for target: DiffTarget) -> DiffActionAvailability {
        .unavailable(reason: nil)
    }

    func perform(_ action: DiffAction, on target: DiffTarget) async throws {}
}
