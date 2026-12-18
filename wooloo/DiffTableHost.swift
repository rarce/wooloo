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
    var effects = DiffTableEffects()
    /// What acts on the diff, and where its actions go: the review's stage, unstage and discard.
    var actions: any DiffActions = NoDiffActions()
    var onAction: (DiffAction, DiffTarget) -> Void = { _, _ in }
    var reviewUndoManager: UndoManager?
    /// The review is the focused document: only then does its window answer undo with `reviewUndoManager`.
    var undoIsFocused = false
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DiffTableView {
        let table = DiffTableView(frame: .zero)
        context.coordinator.table = table
        table.bind(controller)
        controller.expansion = DiffExpansionControl(
            canExpandAfter: { [weak coordinator = context.coordinator] in coordinator?.gapAfter($0) != nil },
            expandAfter: { [weak coordinator = context.coordinator] in coordinator?.expandAfter($0) ?? false },
            canCollapse: { [weak coordinator = context.coordinator] in coordinator?.hasReveals(in: $0) ?? false },
            collapse: { [weak coordinator = context.coordinator] in coordinator?.collapseReveals(in: $0) ?? false })
        table.onReveal = { [weak coordinator = context.coordinator] gap in coordinator?.reveal(gap) }
        table.onToggleFile = { [weak coordinator = context.coordinator] key in coordinator?.toggle(key) }
        table.onVisibleFiles = { [weak coordinator = context.coordinator] keys in coordinator?.visibleFilesChanged(keys) }
        table.onSelectionChange = { [weak coordinator = context.coordinator] selection in coordinator?.host?.onSelectionChange(selection) }
        return table
    }

    func updateNSView(_ table: DiffTableView, context: Context) {
        let coordinator = context.coordinator
        coordinator.host = self
        coordinator.theme = theme
        coordinator.typography = typography
        table.effects = effects
        table.actions = actions
        table.onAction = onAction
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
            return RefreshKey(identity: identity, diffRevision: diffRevision, mode: host.mode, wraps: host.wraps,
                              options: host.inputs.options, inputsRevision: host.inputsRevision, expansion: expansion,
                              collapsed: collapsed, theme: theme, typography: typography, pathOverride: host.pathOverride,
                              showsFileStatus: host.showsFileStatus)
        }

        func refresh() {
            guard let table, let host, let theme else { return }
            shown = key()
            var rowInputs = host.inputs
            rowInputs.expansion = expansion
            rowInputs.collapsedFiles = collapsed
            let items = DiffRows.build(diff, mode: host.mode, inputs: rowInputs)
            table.apply(DiffTableContent(diff: diff, items: items, mode: host.mode, wraps: host.wraps, typography: typography,
                                         palette: DiffPalette(theme: theme), collapsedFiles: collapsed,
                                         pathOverride: host.pathOverride, showsFileStatus: host.showsFileStatus))
        }

        func reveal(_ gap: DiffGap) {
            guard diff.files.indices.contains(gap.file) else { return }
            let file = diff.files[gap.file]
            expansion.revealAll(DiffGapKey(file: file.key, before: file.hunks.indices.contains(gap.hunk) ? file.hunks[gap.hunk].id : nil))
            refresh()
        }

        /// The gap after `hunk`, when it has lines still hidden: the one before the next hunk, or the file's last.
        func gapAfter(_ hunk: DiffHunkID) -> (gap: DiffGapInfo, file: DiffFile)? {
            guard let file = diff.files.first(where: { $0.key == hunk.file }),
                  let index = file.hunks.firstIndex(where: { $0.id == hunk }) else { return nil }
            let before = index + 1 < file.hunks.count ? file.hunks[index + 1].id : nil
            guard let gap = DiffExpansion.gaps(of: file).first(where: { $0.key.before == before }),
                  expansion.hidden(in: gap) > 0 else { return nil }
            return (gap, file)
        }

        /// Reveals one more step below `hunk`.
        func expandAfter(_ hunk: DiffHunkID) -> Bool {
            guard let (gap, _) = gapAfter(hunk) else { return false }
            expansion.expand(gap.key, .down, size: gap.size)
            refresh()
            return true
        }

        func hasReveals(in file: DiffFileKey) -> Bool { expansion.revealed.keys.contains { $0.file == file } }

        /// Folds every reveal of the file.
        func collapseReveals(in file: DiffFileKey) -> Bool {
            guard hasReveals(in: file) else { return false }
            expansion.collapse(file: file)
            refresh()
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
                // A file whose sides never matched its patch stays as it was, as before.
                if self.diff.files.indices.contains(index), self.diff.files[index].key == key, merged.files.indices.contains(index) {
                    self.diff.files[index] = merged.files[index]
                    diffRevision += 1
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
}
