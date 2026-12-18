import Foundation

/// A file whose changes the table does not hold: collapsed by the person, or its patch not read yet. The rotors list it as
/// one stand-in item so a search does not end early; the counts are the listing's numstat counts (nil when unknown), since
/// a collapsed file's patch is never read.
struct DiffAbsentFile: Equatable {
    enum Reason: Equatable { case collapsed, notLoaded }

    var reason: Reason
    var path: String
    var additions: Int?
    var deletions: Int?

    /// "src/b.txt, collapsed, 3 added, 1 removed"; the counts are left out when unknown.
    var label: String {
        var parts = [path, reason == .collapsed ? "collapsed" : "changes not loaded yet"]
        if let additions, let deletions { parts += ["\(additions) added", "\(deletions) removed"] }
        return parts.joined(separator: ", ")
    }
}

/// An item of a rotor: a row of the table, or the stand-in for a file whose changes the table does not hold (then `row` is
/// that file's header row).
struct DiffRotorItem: Equatable {
    var row: Int
    var standIn: DiffAbsentFile?
}

/// Who moved the selection (design 4 of #396): decides whether VoiceOver is told and whether a pending "and Next" is dropped.
enum DiffSelectionOrigin: Equatable {
    /// A person's key, command or click.
    case person
    /// The review's own: the next target after a refresh, a restored selection, the move after a stage.
    case review
    /// VoiceOver's own, through a rotor or an action: it is already there.
    case assistive

    /// Only a person's move tells VoiceOver, and only while VoiceOver is running: anything else would echo or steal the cursor.
    func postsFocus(voiceOverEnabled: Bool) -> Bool { self == .person && voiceOverEnabled }
    /// Only a person's move chooses something else than the "and Next" the review is waiting to finish.
    var dropsPendingNext: Bool { self == .person }
}

/// What VoiceOver moves through and acts on in the diff table (epic #385, issue #396). Foundation-only: the rotors'
/// items, their stepping, the actions of a header row and the review's file-list label are decided here and tested
/// without a table; the table turns them into `NSAccessibilityCustomRotor`s and custom actions.
enum DiffAccessibilityModel {
    /// The three rotors of the table.
    enum RotorKind: CaseIterable {
        case files, changes, changedLines

        var name: String {
            switch self {
            case .files: "Files"
            case .changes: "Changes"
            case .changedLines: "Changed Lines"
            }
        }
    }

    /// The items a rotor lists, in row order. `changes` leaves out a hunk with no added or removed line (context only, after the
    /// context was expanded); `changedLines` counts a split row when either side changed. For `changes` and `changedLines` a
    /// file in `absent` (collapsed or not loaded) is one stand-in item on its header row, where its changes would be.
    static func rotorItems(_ kind: RotorKind, items: [DiffRowItem], diff: ParsedDiff,
                           absent: [DiffFileKey: DiffAbsentFile] = [:]) -> [DiffRotorItem] {
        switch kind {
        case .files:
            return items.indices.filter { items[$0].id.kind == .fileHeader }.map { DiffRotorItem(row: $0) }
        case .changes:
            var hunks: [DiffFileKey: [DiffHunkID: Bool]] = [:]
            for file in diff.files {
                hunks[file.key] = Dictionary(file.hunks.map { ($0.id, $0.lines.contains { $0.kind != .context }) },
                                             uniquingKeysWith: { first, _ in first })
            }
            return items.indices.compactMap { index in
                let id = items[index].id
                switch id.kind {
                case .fileHeader: return absent[id.file].map { DiffRotorItem(row: index, standIn: $0) }
                case .hunkHeader:
                    guard let hunk = id.hunk, hunks[id.file]?[hunk] ?? false else { return nil }
                    return DiffRotorItem(row: index)
                default: return nil
                }
            }
        case .changedLines:
            return items.indices.compactMap { index in
                switch items[index].row {
                case .file: return absent[items[index].id.file].map { DiffRotorItem(row: index, standIn: $0) }
                case .line(let line, _): return line.kind != .context ? DiffRotorItem(row: index) : nil
                case .pair(let old, let new, _):
                    return (old?.kind ?? .context) != .context || (new?.kind ?? .context) != .context ? DiffRotorItem(row: index) : nil
                default: return nil
                }
            }
        }
    }

    /// The item a rotor steps to from the row `current`: the first after it (before it, going back), or the first (last) of all
    /// when no row is current. `current` need not be an item's row: stepping goes by position. Nil only at the real end, so
    /// VoiceOver says there is nothing more.
    static func step(_ items: [DiffRotorItem], from current: Int?, forward: Bool) -> DiffRotorItem? {
        guard let current else { return forward ? items.first : items.last }
        return forward ? items.first { $0.row > current } : items.last { $0.row < current }
    }

    /// What VoiceOver reads for an item: it names the file ("a.txt, hunk 2 of 5, …", "a.txt, line 6 added: text"), since a rotor
    /// item is read away from its file's header. A stand-in reads as its own sentence.
    static func label(of item: DiffRotorItem, kind: RotorKind, items: [DiffRowItem], diff: ParsedDiff) -> String {
        if let standIn = item.standIn { return standIn.label }
        let row = items[item.row]
        let own = DiffRowLabels.label(for: row, in: diff)
        guard kind != .files, let file = diff.files.first(where: { $0.key == row.id.file }) else { return own }
        return "\(file.path), \(own.prefix(1).lowercased() + own.dropFirst())"
    }

    /// The items whose label contains `text`, ignoring case and diacritics; all of them for an empty filter.
    static func filter(_ items: [DiffRotorItem], text: String, label: (DiffRotorItem) -> String) -> [DiffRotorItem] {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return items }
        return items.filter { label($0).range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

/// One action of a header row offered to assistive technology.
struct DiffRowActionSpec: Equatable {
    enum Kind: Equatable {
        case action(DiffAction, DiffTarget)
        /// The review's viewed mark, toggled: not a Git action, so not a `DiffAction` (no availability, no undo).
        case markViewed(DiffFileKey)
    }

    let kind: Kind
    /// What VoiceOver lists: "Stage Hunk", "Unstage File", "Add Note", "Mark as viewed" / "Mark as not viewed".
    let name: String
}

enum DiffRowActionSpecs {
    /// The actions of a file header row and a hunk header row, the ones their buttons have; none for any other row. A file has
    /// no Add Note (a note refuses a whole file). `viewed` is the file's mark where the host has one (nil: no viewed state, so no
    /// such action); the action is named for what it will do, as the file list's is. The table drops the `.action` ones the
    /// diff's actions refuse when VoiceOver asks.
    static func specs(for item: DiffRowItem, viewed: Bool?) -> [DiffRowActionSpec] {
        switch item.id.kind {
        case .fileHeader:
            let target = DiffTarget.file(item.id.file)
            var result = [action(.stage, target, "Stage File"), action(.unstage, target, "Unstage File"), action(.discard, target, "Discard File")]
            if let viewed {
                result.append(DiffRowActionSpec(kind: .markViewed(item.id.file), name: ReviewFileRowLabel.viewedActionName(viewed: viewed)))
            }
            return result
        case .hunkHeader:
            guard let hunk = item.id.hunk else { return [] }
            let target = DiffTarget.hunk(hunk)
            return [action(.stage, target, "Stage Hunk"), action(.unstage, target, "Unstage Hunk"), action(.discard, target, "Discard Hunk"),
                    action(.addNote, target, "Add Note")]
        default:
            return []
        }
    }

    private static func action(_ action: DiffAction, _ target: DiffTarget, _ name: String) -> DiffRowActionSpec {
        DiffRowActionSpec(kind: .action(action, target), name: name)
    }
}

/// What VoiceOver reads for a row of the review's file list: one sentence in place of a status letter, signs and a loose button.
enum ReviewFileRowLabel {
    /// "a.txt in src, modified, 3 added, 1 removed, not viewed".
    static func label(path: String, originalPath: String?, indexStatus: Character, worktreeStatus: Character, isUntracked: Bool,
                      additions: Int?, deletions: Int?, viewed: Bool, struckOut: Bool) -> String {
        let (directory, name) = split(path)
        var parts = [directory.isEmpty ? name : "\(name) in \(directory)"]
        parts.append(status(indexStatus: indexStatus, worktreeStatus: worktreeStatus, isUntracked: isUntracked))
        if let originalPath, originalPath != path { parts.append("from \(originalPath)") }
        if let additions, let deletions {
            parts.append("\(additions) added")
            parts.append("\(deletions) removed")
        }
        if struckOut { parts.append("no changes left") }
        parts.append(viewed ? "viewed" : "not viewed")
        return parts.joined(separator: ", ")
    }

    /// A path as (directory, name), by hand: swift-corelibs-foundation traps in `NSString.deletingLastPathComponent` on a one-character path,
    /// and the two platforms must agree. Trailing slashes are dropped first; a root-level name has directory "/"; no slash means no directory.
    static func split(_ path: String) -> (directory: String, name: String) {
        var trimmed = Substring(path)
        while trimmed.count > 1, trimmed.last == "/" { trimmed = trimmed.dropLast() }
        guard let slash = trimmed.lastIndex(of: "/") else { return ("", String(trimmed)) }
        let name = String(trimmed[trimmed.index(after: slash)...])
        guard slash != trimmed.startIndex else { return name.isEmpty ? ("", "/") : ("/", name) }
        return (String(trimmed[..<slash]), name)
    }

    /// The state in words: the worktree's letter when it has one, else the index's, as the list's letter does.
    static func status(indexStatus: Character, worktreeStatus: Character, isUntracked: Bool) -> String {
        if isUntracked { return "untracked" }
        let letter = worktreeStatus != " " ? worktreeStatus : indexStatus
        switch letter {
        case "A": return "added"
        case "D": return "deleted"
        case "R": return "renamed"
        case "C": return "copied"
        case "T": return "type changed"
        case "U": return "conflicted"
        default: return "modified"
        }
    }

    /// The action name of the row's viewed toggle.
    static func viewedActionName(viewed: Bool) -> String { viewed ? "Mark as not viewed" : "Mark as viewed" }
}
