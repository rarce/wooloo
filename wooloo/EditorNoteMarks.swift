import Foundation

// Which lines of the editor carry a note (#449): the notes of the file's worktree that are found in the saved
// file, each at its last line, then moved onto the buffer's lines when it has unsaved edits. Foundation only.

/// One mark in the margin: a line of the buffer and the notes that end on it.
struct EditorNoteMark: Equatable, Sendable {
    /// 1-based, in the buffer shown.
    var line: Int
    /// The notes ending on the line, in the inbox's order.
    var noteIDs: [UUID]
}

enum EditorNoteMarks {
    /// What the marks are and how many notes could not be placed on the buffer.
    struct Result: Equatable, Sendable {
        var marks: [EditorNoteMark] = []
        /// Notes found in the saved file whose line the unsaved edits changed, or whose place cannot be followed.
        var hiddenForEdits = 0
    }

    /// The notes of `path` that are found in the saved file, each with the 1-based line it is at now (its last
    /// line). A note on the file counts when it resolves; a note of a diff counts when its scope's new side is the
    /// work tree and its last line is a new-side line found in the file. Everything else (the Staged scope, a
    /// removed line, an outdated note, another path) is not on a line of this file.
    static func located(_ notes: [ReviewNote], path: String, savedLines: [String]) -> [(id: UUID, line: Int)] {
        notes.compactMap { note in
            guard note.path == path else { return nil }
            switch note.anchoring {
            case .workTree:
                guard case .inFile(_, let end) = ReviewNoteWorkTree.resolve(note, file: .lines(savedLines)) else { return nil }
                return (note.id, end)
            case .diff:
                guard note.scope.newSideIsWorkTree, note.end.side == .new,
                      let end = ReviewNoteWorkTree.locate(note.end, in: savedLines) else { return nil }
                return (note.id, end)
            }
        }
    }

    /// The marks for `notes` in a file whose saved text has `savedLines`. `through` maps a saved line to the line it
    /// is at in the buffer, nil when the unsaved edits left it no place; nil means the buffer is the saved file.
    static func compute(notes: [ReviewNote], path: String, savedLines: [String],
                        through map: ((Int) -> Int?)? = nil) -> Result {
        var byLine: [Int: [UUID]] = [:]
        var hidden = 0
        for (id, saved) in located(notes, path: path, savedLines: savedLines) {
            guard let line = map?(saved) ?? (map == nil ? saved : nil) else {
                hidden += 1
                continue
            }
            byLine[line, default: []].append(id)
        }
        return Result(marks: byLine.keys.sorted().map { EditorNoteMark(line: $0, noteIDs: byLine[$0] ?? []) },
                      hiddenForEdits: hidden)
    }

    /// "Note on line 42" or "3 notes on line 42", for VoiceOver.
    static func label(for mark: EditorNoteMark) -> String {
        mark.noteIDs.count == 1 ? "Note on line \(mark.line)" : "\(mark.noteIDs.count) notes on line \(mark.line)"
    }
}
