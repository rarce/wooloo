import Foundation

/// What VoiceOver is told after a key stages, unstages or discards: a key says nothing on its own (design 2 of #394).
enum ReviewAnnouncement {
    /// "Discarded hunk 2 of 5 in a.txt; ⌘Z to undo".
    static func success(_ action: DiffAction, target: DiffTarget, in diff: ParsedDiff) -> String {
        let verb: String
        switch action {
        case .stage: verb = "Staged"
        case .unstage: verb = "Unstaged"
        case .discard: verb = "Discarded"
        default: return ""
        }
        return "\(verb) \(subject(of: target, in: diff)); ⌘Z to undo"
    }

    static func subject(of target: DiffTarget, in diff: ParsedDiff) -> String {
        switch target {
        case .file(let key):
            return diff.files.first { $0.key == key }?.path ?? "file"
        case .hunk(let id):
            guard let file = diff.files.first(where: { $0.key == id.file }),
                  let index = file.hunks.firstIndex(where: { $0.id == id }) else { return "hunk" }
            return "hunk \(index + 1) of \(file.hunks.count) in \(file.path)"
        case .lines(let ids):
            guard let first = ids.first, let file = diff.files.first(where: { $0.key == first.file }) else { return "lines" }
            let hunks = Set(ids.compactMap(\.hunk))
            // A selection of every changed line of one hunk is that hunk.
            if hunks.count == 1, let id = hunks.first, let hunk = file.hunks.first(where: { $0.id == id }),
               let range = DiffNavigation.changedRange(of: hunk), ids.contains(range.first), ids.contains(range.last) {
                return subject(of: .hunk(id), in: diff)
            }
            return "\(ids.count) \(ids.count == 1 ? "line" : "lines") in \(file.path)"
        }
    }
}

/// What the review's message strip shows after an action did something: the text VoiceOver is told, with an Undo
/// button for a stage, unstage or discard (#416). `id` tells a message from the one that replaced it.
struct ReviewResultMessage: Equatable, Identifiable, Sendable {
    let id: Int
    let text: String
    let canUndo: Bool
}
