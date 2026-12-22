import Foundation

// What the diff table copies (epic #385, D1). Foundation-only: the controller hands the result to the
// pasteboard. The table has no native text selection, so these four commands are how text leaves it.

enum DiffCopyKind: CaseIterable, Sendable {
    case lines, oldSide, newSide, patch

    var title: String {
        switch self {
        case .lines: "Copy Lines"
        case .oldSide: "Copy Old Side"
        case .newSide: "Copy New Side"
        case .patch: "Copy Patch"
        }
    }
}

enum DiffCopyAvailability: Equatable, Sendable {
    case available
    case unavailable(reason: String)

    var isAvailable: Bool { self == .available }
}

enum DiffCopy {
    static let notUTF8Reason = "Not UTF-8: the patch can't be copied exactly"
    static let nothingSelectedReason = "Select lines first"

    /// The title of the patch command for this selection: only part of a hunk selected still copies the
    /// whole hunk until `HunkSelection.apply` exists (#392), and the title says so.
    static func patchTitle(selection: [DiffLineID], in diff: ParsedDiff) -> String {
        isPartialHunk(selection: selection, in: diff) ? "Copy Hunk Patch" : DiffCopyKind.patch.title
    }

    static func availability(_ kind: DiffCopyKind, selection: [DiffLineID], in diff: ParsedDiff) -> DiffCopyAvailability {
        let lines = selectedLines(selection, in: diff)
        guard !lines.isEmpty else { return .unavailable(reason: nothingSelectedReason) }
        switch kind {
        case .lines:
            return .available
        case .oldSide:
            return lines.contains { $0.kind != .added } ? .available : .unavailable(reason: "The selection has no old lines")
        case .newSide:
            return lines.contains { $0.kind != .removed } ? .available : .unavailable(reason: "The selection has no new lines")
        case .patch:
            guard let file = file(of: selection, in: diff) else { return .unavailable(reason: nothingSelectedReason) }
            return file.isLossless ? .available : .unavailable(reason: notUTF8Reason)
        }
    }

    /// The text to put on the pasteboard, or nil when the command is unavailable.
    static func text(_ kind: DiffCopyKind, selection: [DiffLineID], in diff: ParsedDiff) -> String? {
        guard availability(kind, selection: selection, in: diff).isAvailable else { return nil }
        let lines = selectedLines(selection, in: diff)
        switch kind {
        case .lines: return lines.map(\.text).joined(separator: "\n")
        case .oldSide: return lines.filter { $0.kind != .added }.map(\.text).joined(separator: "\n")
        case .newSide: return lines.filter { $0.kind != .removed }.map(\.text).joined(separator: "\n")
        case .patch: return patch(selection: selection, in: diff).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    /// The file's header bytes and each touched hunk's raw bytes, verbatim: CRLF, a BOM and the
    /// "\ No newline at end of file" marker are kept. Nil for a file that is not UTF-8.
    static func patch(selection: [DiffLineID], in diff: ParsedDiff) -> Data? {
        guard let file = file(of: selection, in: diff), file.isLossless else { return nil }
        let touched = Set(selection.compactMap(\.hunk))
        var data = file.headerRaw
        var any = false
        for hunk in file.hunks where touched.contains(hunk.id) {
            data.append(hunk.raw)
            any = true
        }
        return any ? data : nil
    }

    /// True when some line of a touched hunk is not selected.
    static func isPartialHunk(selection: [DiffLineID], in diff: ParsedDiff) -> Bool {
        guard let file = file(of: selection, in: diff) else { return false }
        let chosen = Set(selection)
        for hunk in file.hunks where selection.contains(where: { $0.hunk == hunk.id }) {
            for ordinal in hunk.lines.indices where !chosen.contains(.hunkLine(hunk.id, ordinal: ordinal)) {
                return true
            }
        }
        return false
    }

    private static func selectedLines(_ selection: [DiffLineID], in diff: ParsedDiff) -> [DiffLine] {
        selection.compactMap { diff.line($0) }
    }

    private static func file(of selection: [DiffLineID], in diff: ParsedDiff) -> DiffFile? {
        guard let key = selection.first?.file else { return nil }
        return diff.files.first { $0.key == key }
    }
}
