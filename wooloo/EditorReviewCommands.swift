import Foundation

/// The review commands the editor serves while its text has the keyboard (#448, #445, #450): Add Note…, Next Change,
/// Previous Change and Mark Viewed and Go to Next File (which marks and goes on to the next file there too, #481). A `PaletteCommandTarget` holds one owner, one availability and one handler, so the editor registers
/// once with this table, and a feature that serves another command adds a row, not a second registration (which would
/// replace this one and lose the others' keys). It is a value with closures so it can be built, and tested, without the view.
struct EditorReviewCommands {
    struct Row {
        var isAvailable: () -> Bool
        var perform: () -> Void
        /// What the command is called now, where that differs from its usual title: Add Note… of a buffer with unsaved edits
        /// is "Save and Add Note…" (#481).
        var title: () -> String? = { nil }
    }

    var rows: [ReviewCommand: Row]

    func isAvailable(_ command: ReviewCommand) -> Bool { rows[command]?.isAvailable() ?? false }

    func perform(_ command: ReviewCommand) { rows[command]?.perform() }

    func title(_ command: ReviewCommand) -> String? { rows[command]?.title() }

    /// The one registration: the target asks this table what applies and what to run.
    @MainActor
    func register(on target: ReviewCommandTarget, owner: UUID) {
        Self.register(on: target, owner: owner) { self }
    }

    /// As above, for a table made again at each question, which answers with the view's state as it is then.
    @MainActor
    static func register(on target: ReviewCommandTarget, owner: UUID, table: @escaping () -> EditorReviewCommands) {
        target.register(owner, available: { table().isAvailable($0) }, titles: { table().title($0) }) { table().perform($0) }
    }
}
