import Foundation

/// What a tab that kept its edits over a newer file on disk remembers (#451): the disk version it kept them over
/// (`keptOverVersion`), when the person chose Keep Mine (`keptAt`) and when that disk version was detected
/// (`changedAt`, the time #444's notice shows). All on this Mac's clock.
struct EditorKeptEdits: Equatable, Sendable {
    var overVersion: String
    var keptAt: Date
    var changedAt: Date
}

/// What the status bar says while the next save will overwrite a newer version on disk.
enum EditorKeepMine {
    /// "Unsaved · will overwrite the disk version from 12:03". `time` formats the clock time of this Mac when the
    /// change was detected; the message never names who wrote the file.
    static func text(changedAt: Date, time: (Date) -> String) -> String {
        "Unsaved · will overwrite the disk version from \(time(changedAt))"
    }

    /// The short form for a narrow bar.
    static func shortText(changedAt: Date, time: (Date) -> String) -> String {
        "Overwrites disk · \(time(changedAt))"
    }

    static func accessibilityLabel(changedAt: Date, time: (Date) -> String) -> String {
        "Unsaved changes. Saving will overwrite the version on disk from \(time(changedAt))"
    }

    /// Whether the message shows: the tab keeps its edits over a version still on disk, and has edits to lose.
    static func shows(kept: EditorKeptEdits?, isDirty: Bool) -> Bool { kept != nil && isDirty }

    /// Whether `kept` still holds: only while the disk version is the one it was kept over.
    static func holds(_ kept: EditorKeptEdits, diskVersion: String?) -> Bool { diskVersion == kept.overVersion }
}
