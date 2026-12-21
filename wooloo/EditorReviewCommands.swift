import Foundation

/// The review commands the editor serves while its text has the keyboard (#448, #445, #450): Add Note…, Next Change,
/// Previous Change and Mark Viewed and Go to Next File (which only marks there). A `PaletteCommandTarget` holds one owner, one availability and one handler, so the editor registers
/// once with this table, and a feature that serves another command adds a row, not a second registration (which would
/// replace this one and lose the others' keys). It is a value with closures so it can be built, and tested, without the view.
struct EditorReviewCommands {
    struct Row {
        var isAvailable: () -> Bool
        var perform: () -> Void
    }

    var rows: [ReviewCommand: Row]

    func isAvailable(_ command: ReviewCommand) -> Bool { rows[command]?.isAvailable() ?? false }

    func perform(_ command: ReviewCommand) { rows[command]?.perform() }

    /// The one registration: the target asks this table what applies and what to run.
    @MainActor
    func register(on target: ReviewCommandTarget, owner: UUID) {
        let table = self
        target.register(owner, available: { table.isAvailable($0) }) { table.perform($0) }
    }
}
