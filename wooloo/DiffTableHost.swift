import AppKit
import SwiftUI

// The SwiftUI side of the diff table (epic #385, #388): inputs in, a `DiffTableController` out. It owns what
// the table does not: the revealed gaps, the collapsed files and the whole-file sides of each file, which it
// loads when the file's rows first show.

/// The whole files around a file's patch, and the syntax found for them.
struct DiffFileSides: Sendable {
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
    let controller: DiffTableController
    var sideProvider: DiffSideProvider? = nil
    var syntaxOverride: String? = nil
    var associations: [SyntaxAssociation] = []
    var onSidesLoaded: (EditorSyntax?) -> Void = { _ in }
    var onSelectionChange: (DiffSelection) -> Void = { _ in }
    var pathOverride: String? = nil
    var showsFileStatus = true
    var effects = DiffTableEffects()
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DiffTableView {
        let table = DiffTableView(frame: .zero)
        context.coordinator.table = table
        controller.attach(table)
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
        if coordinator.identity != identity {
            coordinator.identity = identity
            coordinator.generation += 1
            coordinator.diff = diff
            coordinator.expansion = inputs.expansion
            coordinator.collapsed = inputs.collapsedFiles
            coordinator.sections.reset()
            coordinator.visible = diff.files.count == 1 ? Set(diff.files.map(\.key)) : []
        }
        coordinator.refresh()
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

        func refresh() {
            guard let table, let host, let theme else { return }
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

        func toggle(_ key: DiffFileKey) {
            if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
            refresh()
            requestSides()
        }

        func visibleFilesChanged(_ keys: Set<DiffFileKey>) {
            visible = keys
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
                }
                sections.finish(key)
                host.onSidesLoaded(sides.detected)
                refresh()
            }
        }
    }
}
