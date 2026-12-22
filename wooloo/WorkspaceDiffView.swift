import AppKit
import CodeEditLanguages
import CodeEditSourceEditor
import SwiftTreeSitter
import SwiftUI

// MARK: - View

/// Where a diff document's patch comes from, to load the whole files around it.
struct DiffSource: Equatable {
    let location: WorkspaceFileLocation
    let path: String
    let originalPath: String?
    let commit: String?
    let scope: WorkspaceDiffScope
    var snapshots: DiffSnapshotSides? = nil

    static func == (lhs: DiffSource, rhs: DiffSource) -> Bool {
        lhs.location.identity == rhs.location.identity && lhs.path == rhs.path && lhs.originalPath == rhs.originalPath
            && lhs.commit == rhs.commit && lhs.scope == rhs.scope && lhs.snapshots == rhs.snapshots
    }
}

/// Renders a unified diff as a GitHub-style unified or side-by-side view with line numbers,
/// syntax colors, word-level emphasis on edited lines, and expandable unchanged lines. The rows are drawn
/// by the diff table (`DiffTableHost`); this view loads and parses the patch and supplies the whole files.
struct WorkspaceDiffView: View {
    private struct LoadKey: Equatable {
        let text: String
        let source: DiffSource
        let syntaxOverride: String?
        let associations: [SyntaxAssociation]
        let placeholder: String?
    }

    @Environment(\.woolooTypography) private var typography
    @AppStorage(EditorLineWrapping.storageKey) private var wrapsLines = false
    let text: String
    let source: DiffSource
    let mode: DiffDisplayMode
    /// Shown in place of the diff of the file (the read was over the limit): "Too large to show (2 MB)".
    var placeholder: String? = nil
    /// False when the owner's own heading says which file this is (Compare with Disk).
    var showsFileHeaders = true
    /// The mode the table shows, when a narrow table shows Unified for a Split preference.
    var onEffectiveMode: (DiffDisplayMode) -> Void = { _ in }
    /// The link to Review Changes, which has this tab's look and the actions it lacks (#417 N2): called with the new
    /// line of the selected change, if any. Nil shows no link.
    var onOpenInReview: ((Int?) -> Void)? = nil
    var syntaxOverride: String? = nil
    var associations: [SyntaxAssociation] = []
    var onDetectedSyntax: (EditorSyntax) -> Void = { _ in }
    /// What the person can do with a hunk or a line. This view offers none yet; the review surface's table
    /// asks it (epic #385).
    var actions: any DiffActions = NoDiffActions()
    @State private var parsed: ParsedDiff?
    @State private var parsedKey: LoadKey?
    /// The banner of each file that has no text diff (binary, an LFS pointer, a submodule, too large).
    @State private var banners: [DiffFileKey: String] = [:]
    @State private var loadSerial = 0
    @State private var shownAt: UInt64 = 0
    @State private var controller = DiffTableController()

    private var key: LoadKey {
        LoadKey(text: text, source: source, syntaxOverride: syntaxOverride, associations: associations, placeholder: placeholder)
    }

    /// The table for a parsed diff. Kept out of `body`, with its arguments typed one by one: inline,
    /// Xcode 27.2's Release build (Swift 6.4.2, whole-module `-O`) fails with "failed to produce
    /// diagnostic for expression".
    private func table(_ parsed: ParsedDiff) -> DiffTableHost {
        let wraps: Bool = DiffWrapping.wraps(option: wrapsLines, mode: mode)
        let inputs = DiffRowInputs(decorations: decorations, showsFileHeaders: showsFileHeaders)
        var provider: DiffSideProvider?
        if parsed.files.count == 1, placeholder == nil { provider = sideProvider(for: key) }
        let path: String?
        if source.snapshots != nil {
            path = source.path
        } else if placeholder != nil {
            path = DiffFilePlaceholder.headerPath(source.path, commit: source.commit)
        } else {
            path = nil
        }
        let (onDetected, started, detail) = (onDetectedSyntax, shownAt, source.location.isLocal ? "local" : "ssh")
        let onSidesLoaded: (EditorSyntax?) -> Void = { detected in
            if let detected { onDetected(detected) }
            TerminalPipelineMetrics.spanShown("diff-highlighted", start: started, detail: detail)
        }
        return DiffTableHost(identity: loadSerial, diff: parsed, mode: mode, wraps: wraps, inputs: inputs,
                             inputsRevision: loadSerial, controller: controller, sideProvider: provider,
                             syntaxOverride: syntaxOverride, associations: associations,
                             onSidesLoaded: onSidesLoaded, pathOverride: path,
                             showsFileStatus: source.snapshots == nil, onEffectiveMode: onEffectiveMode)
    }

    var body: some View {
        Group {
            if let parsed, parsedKey == key {
                if parsed.files.isEmpty {
                    Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.system(size: typography.emphasis))
                        .foregroundStyle(.secondary)
                        .padding(16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else if let onOpenInReview {
                    VStack(spacing: 0) {
                        reviewLink(parsed, open: onOpenInReview)
                        table(parsed)
                    }
                } else {
                    table(parsed)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: key) {
            let key = key
            let start = TerminalPipelineMetrics.now()
            let detail = key.source.location.isLocal ? "local" : "ssh"
            let (plain, found) = await Task.detached(priority: .userInitiated) { () -> (ParsedDiff, [DiffFileKey: String]) in
                if let placeholder = key.placeholder {
                    var file = DiffFile()
                    file.oldPath = key.source.path
                    file.newPath = key.source.path
                    file.newPathBytes = Data(key.source.path.utf8)
                    var single = ParsedDiff("")
                    single.files = [file]
                    return (single, [file.key: placeholder])
                }
                return DiffFilePlaceholder.apply(to: ParsedDiff(key.text))
            }.value
            guard !Task.isCancelled else { return }
            shownAt = start
            loadSerial += 1
            banners = found
            parsed = plain
            parsedKey = key
            TerminalPipelineMetrics.spanShown("diff-patch", start: start, detail: detail)
        }
    }

    @Environment(\.woolooTheme) private var theme

    /// "Stage, discard and notes are in Review Changes. Open in Review Changes" above the table.
    private func reviewLink(_ parsed: ParsedDiff, open: @escaping (Int?) -> Void) -> some View {
        HStack(spacing: 8) {
            Text("Stage, discard and notes for this file are in Review Changes.")
                .foregroundStyle(theme.subtext).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            Button("Open in Review Changes") { open(Self.reviewLine(of: controller.selectedHunk, in: parsed)) }
                .buttonStyle(.link).fixedSize()
                .accessibilityIdentifier("diff-open-in-review")
        }
        .font(.system(size: typography.secondary))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(theme.barBackground)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.muted.opacity(0.35)).frame(height: 1) }
    }

    /// The new line the review reveals for a selected hunk: its first new line (nil with no hunk selected).
    static func reviewLine(of hunk: DiffHunkID?, in diff: ParsedDiff) -> Int? {
        guard let hunk else { return nil }
        return diff.files.lazy.flatMap(\.hunks).first { $0.id == hunk }?.newFirst
    }

    private var decorations: DiffRowDecorations {
        var result = DiffRowDecorations.none
        for (key, banner) in banners { result.files[key] = DiffFileDecoration(banner: banner) }
        return result
    }

    /// Reads the whole files around the patch and finds their syntax, off the main thread; the table asks for
    /// them when the file's rows first show, so the patch is on screen before the colours arrive.
    private func sideProvider(for key: LoadKey) -> DiffSideProvider {
        let (source, associations) = (key.source, key.associations)
        return { _ in
            try? await WorkspaceFiles.blocking(at: source.location, priority: .utility, { () -> DiffFileSides in
                let sides: (old: String?, new: String?)
                if let snapshots = source.snapshots {
                    sides = (snapshots.old, snapshots.new)
                } else {
                    sides = WorkspaceFiles.diffSides(source.path, originalPath: source.originalPath, commit: source.commit,
                                                    scope: source.scope, at: source.location)
                }
                let detected = EditorSyntax.resolve(path: source.path, text: sides.new ?? sides.old ?? "", associations: associations)
                return DiffFileSides(old: sides.old, new: sides.new, detected: detected)
            })
        }
    }
}

/// The editor theme's syntax colors, mapped from captures as `EditorTheme.colorFor` does.
struct SyntaxPalette {
    let keywords, comments, numbers, strings, types, attributes: Color

    init(_ theme: EditorTheme) {
        keywords = Color(nsColor: theme.keywords)
        comments = Color(nsColor: theme.comments)
        numbers = Color(nsColor: theme.numbers)
        strings = Color(nsColor: theme.strings)
        types = Color(nsColor: theme.types)
        attributes = Color(nsColor: theme.attributes)
    }

    func color(_ capture: CaptureName) -> Color? {
        switch capture {
        case .include, .constructor, .keyword, .boolean, .variableBuiltin,
             .keywordReturn, .keywordFunction, .repeat, .conditional, .tag: keywords
        case .textTitle, .textStrong, .textStrongEmphasis: keywords
        case .textLiteral, .textURI: strings
        case .textReference, .textEmphasis: attributes
        case .punctuation: comments
        case .comment: comments
        case .number, .float: numbers
        case .string: strings
        case .type: types
        case .typeAlternate: attributes
        default: nil
        }
    }
}
