import AppKit
import SwiftUI

// The SwiftUI side of the diff table (epic #385, #388): inputs in, a `DiffTableController` out. It owns what
// the table does not: the revealed gaps, the collapsed files and the whole-file sides of each file, which it
// loads when the file's rows first show.

/// The whole files around a file's patch, and the syntax found for them. `EditorSyntax` is a plain value the
/// provider makes once and nobody mutates, so it crosses to the main actor safely.
struct DiffFileSides: @unchecked Sendable {
    var old: String?
    var new: String?
    var detected: EditorSyntax?
}

/// Supplies a file's whole-file sides: `WorkspaceDiffView` reads them with `WorkspaceFiles.diffSides`; the
/// review surface (#390) reads per worktree. It runs off the main thread.
typealias DiffSideProvider = @Sendable (DiffFile) async -> DiffFileSides?

struct DiffTableHost: NSViewRepresentable {
    /// Changes when `diff` is a new diff, not the same one re-rendered; revealed gaps and loaded sides reset.
    let identity: Int
    let diff: ParsedDiff
    let mode: DiffDisplayMode
    let wraps: Bool
    var inputs = DiffRowInputs()
    /// Bumped by an owner when the parts of `inputs` that cannot be compared (header formatting, decorations)
    /// change, so the table refreshes; the rest of `inputs` is compared.
    var inputsRevision = 0
    /// Bumped by an owner that has a newer version of the same diff (`identity` unchanged): files whose bytes are
    /// the same keep their loaded sides, and revealed gaps stay where their hunk still exists. `identity` changes
    /// only for another diff.
    var diffRevision = 0
    let controller: DiffTableController
    var sideProvider: DiffSideProvider? = nil
    var syntaxOverride: String? = nil
    var associations: [SyntaxAssociation] = []
    var onSidesLoaded: (EditorSyntax?) -> Void = { _ in }
    var onSelectionChange: (DiffSelection) -> Void = { _ in }
    /// The files whose rows are near the viewport, so an owner that loads patches lazily knows which to read.
    var onVisibleFiles: (Set<DiffFileKey>) -> Void = { _ in }
    /// The files shown by their header alone, after the reader toggled one, so an owner that renews `identity`
    /// can pass them back in `inputs`.
    var onCollapsedFiles: (Set<DiffFileKey>) -> Void = { _ in }
    var pathOverride: String? = nil
    var showsFileStatus = true
    /// The mode the table shows, when it differs from `mode` because the table is narrow (design 2). Called after
    /// the table's width is known, never during a SwiftUI update.
    var onEffectiveMode: (DiffDisplayMode) -> Void = { _ in }
    var effects = DiffTableEffects()
    /// What acts on the diff, and where its actions go: the review's stage, unstage and discard.
    var actions: any DiffActions = NoDiffActions()
    var onAction: (DiffAction, DiffTarget) -> Void = { _, _ in }
    /// Only the review has viewed marks: with this the file header offers a viewed action to VoiceOver (issue #396).
    var onToggleViewed: ((DiffFileKey) -> Void)? = nil
    /// What the rotors need of a review whose patches are read lazily (design 1 of #396).
    var fileCounts: (DiffFileKey) -> (additions: Int, deletions: Int)? = { _ in nil }
    var isNotLoaded: (DiffFileKey) -> Bool = { _ in false }
    var onNeedsPatch: (DiffFileKey) -> Void = { _ in }
    var reviewUndoManager: UndoManager?
    /// The review is the focused document: only then does its window answer undo with `reviewUndoManager`.
    var undoIsFocused = false
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DiffTableView {
        let table = DiffTableView(frame: .zero)
        wire(table, to: context.coordinator)
        return table
    }

    /// Connects a table to the coordinator that feeds it. Apart from `makeNSView` so a test can host a table
    /// without SwiftUI.
    func wire(_ table: DiffTableView, to coordinator: Coordinator) {
        coordinator.table = table
        table.bind(controller)
        controller.expansion = DiffExpansionControl(
            canExpandAfter: { [weak coordinator] in coordinator?.gapAfter($0) != nil },
            expandAfter: { [weak coordinator] in coordinator?.expandAfter($0) ?? false },
            canCollapse: { [weak coordinator] in coordinator?.hasReveals(in: $0) ?? false },
            collapse: { [weak coordinator] in coordinator?.collapseReveals(in: $0) ?? false },
            canCollapseAll: { [weak coordinator] in coordinator?.hasAnyReveals ?? false },
            collapseAll: { [weak coordinator] in coordinator?.collapseAllReveals() ?? false },
            canFoldAllFiles: { [weak coordinator] in coordinator?.canFoldAllFiles(collapsed: $0) ?? false },
            foldAllFiles: { [weak coordinator] in coordinator?.foldAllFiles(collapsed: $0) ?? false })
        table.onReveal = { [weak coordinator] gap in coordinator?.reveal(gap) }
        table.onStep = { [weak coordinator] gap, direction in coordinator?.step(gap, direction) }
        table.onFoldContext = { [weak coordinator] key in _ = coordinator?.collapseReveals(in: key) }
        table.onToggleFile = { [weak coordinator] key in coordinator?.toggle(key) }
        table.onVisibleFiles = { [weak coordinator] keys in coordinator?.visibleFilesChanged(keys) }
        table.onSelectionChange = { [weak coordinator] selection in coordinator?.host?.onSelectionChange(selection) }
        table.onWidth = { [weak coordinator] width in coordinator?.widthChanged(width) }
    }

    func updateNSView(_ table: DiffTableView, context: Context) {
        update(table, coordinator: context.coordinator, theme: theme, typography: typography)
    }

    func update(_ table: DiffTableView, coordinator: Coordinator, theme: WoolooTheme, typography: WoolooTypography) {
        coordinator.host = self
        coordinator.theme = theme
        coordinator.typography = typography
        table.effects = effects
        table.actions = actions
        table.onAction = onAction
        table.onToggleViewed = onToggleViewed
        table.fileCounts = fileCounts
        table.isNotLoaded = isNotLoaded
        table.onNeedsPatch = onNeedsPatch
        table.reviewUndoManager = reviewUndoManager
        table.undoIsFocused = undoIsFocused
        if coordinator.identity != identity {
            coordinator.identity = identity
            coordinator.generation += 1
            coordinator.diff = diff
            coordinator.expansion = inputs.expansion
            coordinator.collapsed = inputs.collapsedFiles
            coordinator.sections.reset()
            coordinator.visible = diff.files.count == 1 ? Set(diff.files.map(\.key)) : []
            coordinator.acceptedRevision = diffRevision
        } else if coordinator.acceptedRevision != diffRevision {
            coordinator.acceptedRevision = diffRevision
            coordinator.accept(diff)
        }
        // SwiftUI calls this on every pass of the owner, and the closures here are never equal: refresh only
        // when something the rows or their drawing depend on has changed.
        if coordinator.key() != coordinator.shown { coordinator.refresh() }
        coordinator.requestSides()
    }

    @MainActor
    final class Coordinator {
        weak var table: DiffTableView?
        var host: DiffTableHost?
        var theme: WoolooTheme?
        var typography = WoolooTypography()
        var identity: Int?
        var generation = 0
        var diff = ParsedDiff("")
        var expansion = DiffExpansion()
        var collapsed: Set<DiffFileKey> = []
        var sections = DiffFileSections()
        var visible: Set<DiffFileKey> = []
        /// Bumped when a file's sides are merged into `diff`.
        var diffRevision = 0
        var shown: RefreshKey?
        /// The table's width as it last reported it; 0 until it is laid out, which shows the preference.
        var tableWidth = 0.0
        /// How many times the rows were rebuilt, for tests of the effective mode.
        private(set) var refreshes = 0
        private var reportedMode: DiffDisplayMode?
        /// The mode the rows are built in: the preference unless the table is narrow.
        var effectiveMode: DiffDisplayMode {
            DiffDisplayMode.effective(preferred: host?.mode ?? .unified, width: tableWidth)
        }

        func widthChanged(_ width: Double) {
            guard width != tableWidth else { return }
            tableWidth = width
            if key() != shown { refresh() }
        }

        /// The owner's `diffRevision` this coordinator has taken.
        var acceptedRevision = 0

        /// Takes a newer version of the diff, keeping what it can of the old one's loaded state.
        func accept(_ incoming: ParsedDiff) {
            let merged = DiffRefresh.merge(current: diff, incoming: incoming, expansion: expansion, sections: sections)
            diff = merged.diff
            expansion = merged.expansion
            sections = merged.sections
            collapsed = collapsed.intersection(Set(diff.files.map(\.key)))
            diffRevision += 1
        }

        struct RefreshKey: Equatable {
            var identity: Int?
            var diffRevision: Int
            var mode: DiffDisplayMode
            var wraps: Bool
            var options: DiffOptions
            var inputsRevision: Int
            var expansion: DiffExpansion
            var collapsed: Set<DiffFileKey>
            var theme: WoolooTheme?
            var typography: WoolooTypography
            var pathOverride: String?
            var showsFileStatus: Bool
        }

        func key() -> RefreshKey? {
            guard let host else { return nil }
            return RefreshKey(identity: identity, diffRevision: diffRevision, mode: effectiveMode, wraps: host.wraps,
                              options: host.inputs.options, inputsRevision: host.inputsRevision, expansion: expansion,
                              collapsed: collapsed, theme: theme, typography: typography, pathOverride: host.pathOverride,
                              showsFileStatus: host.showsFileStatus)
        }

        func refresh() {
            guard let table, let host, let theme else { return }
            shown = key()
            refreshes += 1
            let mode = effectiveMode
            if mode != reportedMode {
                reportedMode = mode
                let report = host.onEffectiveMode
                Task { @MainActor in report(mode) }
            }
            var rowInputs = host.inputs
            rowInputs.expansion = expansion
            rowInputs.collapsedFiles = collapsed
            // A file with revealed lines says so in its header's decoration, so the header shows Fold and is
            // configured again when that changes (#417 F8).
            for key in Set(expansion.revealed.keys.map(\.file)) {
                rowInputs.decorations.files[key, default: DiffFileDecoration()].contextRevealed = true
            }
            let items = DiffRows.build(diff, mode: mode, inputs: rowInputs)
            table.apply(DiffTableContent(diff: diff, items: items, mode: mode, wraps: host.wraps, typography: typography,
                                         palette: DiffPalette(theme: theme), collapsedFiles: collapsed,
                                         pathOverride: host.pathOverride, showsFileStatus: host.showsFileStatus))
        }

        func reveal(_ gap: DiffGap) {
            guard diff.files.indices.contains(gap.file) else { return }
            let file = diff.files[gap.file]
            expansion.revealAll(DiffGapKey(file: file.key, before: file.hunks.indices.contains(gap.hunk) ? file.hunks[gap.hunk].id : nil))
            refresh()
        }

        /// One step of 20 lines at one end of a gap (the separator's ↑20 and ↓20, #417 F8).
        func step(_ gap: DiffGap, _ direction: DiffExpansion.Direction) {
            guard diff.files.indices.contains(gap.file) else { return }
            let file = diff.files[gap.file]
            let key = DiffGapKey(file: file.key, before: file.hunks.indices.contains(gap.hunk) ? file.hunks[gap.hunk].id : nil)
            guard let info = DiffExpansion.gaps(of: file).first(where: { $0.key == key }) else { return }
            expansion.expand(key, direction, size: info.size)
            refresh()
        }

        /// The gap after `hunk`, when it has lines still hidden: the one before the next hunk, or the file's last.
        func gapAfter(_ hunk: DiffHunkID) -> (gap: DiffGapInfo, file: DiffFile)? { expansion.gapAfter(hunk, in: diff) }

        /// Reveals one more step below `hunk`.
        func expandAfter(_ hunk: DiffHunkID) -> Bool {
            guard expansion.expandAfter(hunk, in: diff) else { return false }
            refresh()
            return true
        }

        func hasReveals(in file: DiffFileKey) -> Bool { expansion.hasReveals(in: file) }

        var hasAnyReveals: Bool { !expansion.revealed.isEmpty }

        /// Folds every reveal of every file.
        func collapseAllReveals() -> Bool {
            guard hasAnyReveals else { return false }
            expansion.collapseAll()
            refresh()
            return true
        }

        /// Folds every reveal of the file.
        func collapseReveals(in file: DiffFileKey) -> Bool {
            guard expansion.collapseReveals(in: file) else { return false }
            refresh()
            return true
        }

        /// Whether some file is not yet as `collapsed` says: Collapse All needs an open file, Expand All a folded one.
        func canFoldAllFiles(collapsed folded: Bool) -> Bool {
            diff.files.contains { collapsed.contains($0.key) != folded }
        }

        /// Folds every file to its header, or opens every one (Collapse All Files and Expand All Files of the review menu).
        /// One refresh and one report, as a click on a header makes; opening asks only for the sides near the viewport.
        func foldAllFiles(collapsed folded: Bool) -> Bool {
            guard canFoldAllFiles(collapsed: folded) else { return false }
            collapsed = folded ? Set(diff.files.map(\.key)) : []
            host?.onCollapsedFiles(collapsed)
            refresh()
            requestSides()
            return true
        }

        func toggle(_ key: DiffFileKey) {
            if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
            host?.onCollapsedFiles(collapsed)
            refresh()
            requestSides()
        }

        func visibleFilesChanged(_ keys: Set<DiffFileKey>) {
            visible = keys
            host?.onVisibleFiles(keys)
            requestSides()
        }

        func requestSides() {
            for key in sections.needing(visible: visible, collapsed: collapsed) { load(key) }
        }

        private func load(_ key: DiffFileKey) {
            guard let host, let provider = host.sideProvider, let index = diff.files.firstIndex(where: { $0.key == key }) else {
                sections.finish(key)
                return
            }
            let file = diff.files[index]
            let generation = generation
            let (override, associations) = (host.syntaxOverride, host.associations)
            Task { @MainActor [weak self] in
                let sides = await provider(file)
                guard let self, generation == self.generation else { return }
                guard let sides else {
                    sections.finish(key)
                    return
                }
                let current = self.diff
                let merged = await Task.detached(priority: .userInitiated) {
                    current.withSides(file: index, old: sides.old, new: sides.new, syntaxOverride: override, associations: associations)
                }.value
                guard generation == self.generation else { return }
                switch DiffRefresh.sides(of: key, at: index, merged: merged, readFrom: current, now: self.diff) {
                case .apply(let file):
                    self.diff.files[index] = file
                    diffRevision += 1
                case .stale:
                    // A lazy load or a refresh replaced the file while its sides were merged: `accept` forgot its
                    // section, so it is asked for again with the new file, and the old merge must not overwrite it.
                    requestSides()
                    return
                case .keep:
                    break
                }
                sections.finish(key)
                host.onSidesLoaded(sides.detected)
                refresh()
            }
        }
    }
}

/// What the review's keyboard asks of the host's expansion state (design 6 of #394): one step below a hunk, and
/// folding a file. Closures, so the controller's API says nothing about the host.
struct DiffExpansionControl {
    var canExpandAfter: (DiffHunkID) -> Bool
    var expandAfter: (DiffHunkID) -> Bool
    var canCollapse: (DiffFileKey) -> Bool
    var collapse: (DiffFileKey) -> Bool
    /// Any reveal in the diff, and folding them all (Collapse Context with nothing selected).
    var canCollapseAll: () -> Bool = { false }
    var collapseAll: () -> Bool = { false }
    /// Folding every file (the Review menu's Expand All Files and Collapse All Files): `true` folds.
    var canFoldAllFiles: (_ collapsed: Bool) -> Bool = { _ in false }
    var foldAllFiles: (_ collapsed: Bool) -> Bool = { _ in false }
}

/// "Narrow: shown as Unified": next to a display picker while a Split preference reads as Unified because the
/// table is narrow (issue #395). One text for every host; VoiceOver reads it as the picker's neighbour.
struct DiffNarrowHint: View {
    static let text = "Narrow: shown as Unified"
    let preferred: DiffDisplayMode
    let effective: DiffDisplayMode?

    var body: some View {
        if preferred == .split, effective == .unified {
            Text(Self.text).font(.caption).foregroundStyle(.secondary)
                .accessibilityLabel(Self.text).accessibilityIdentifier("diff-narrow-hint")
        }
    }
}
