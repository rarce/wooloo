import SwiftUI

/// Find in the selected terminal pane of a herdr-core connection: wooloo searches the screen
/// and scrollback it emulates, scrolls to the match and highlights it. Return goes to the
/// next older match and Shift-Return to the next newer one, as in other terminals; Escape
/// closes the bar and removes the highlight.
struct TerminalFindBar: View, FindNavigation {
    /// Not observed: the bar reads none of the store's published state, and would redraw on each change.
    let store: HerdrStore
    /// Keep the field mounted so the shortcut can give it the next key event synchronously.
    let isPresented: Bool
    /// Whether the terminal's stream is up. It goes down and up again on a reconnect, which
    /// brings a new emulator with no search: the bar runs its query again then.
    let established: Bool
    /// The selected pane, which the bar searches: when it changes, the query runs again there.
    let paneID: String?
    /// The query each pane last searched, kept by the window.
    let queries: TerminalFindQueries
    /// The terminal that had the keyboard when the bar opened, which gets it back on close.
    let returnFocus: WeakView
    let onClose: () -> Void

    @Environment(\.woolooTheme) private var theme
    @State private var query = ""
    /// The search's own progress, read about every 200 ms while the bar is open with a query.
    @State private var status: TerminalFindStatus?
    @State private var searched = false
    @State private var searching: Task<Void, Never>?
    /// How many lines the search reaches, once it is complete: the bar says so.
    @State private var reach: Int?
    /// Set when `close` clears the field, which is not a query the pane should forget.
    @State private var keepsRemembered = false
    /// A find that waited for an input method to commit its marked text.
    @State private var waitsForComposition = false

    final class WeakView {
        weak var view: NSView?
        weak var field: NSTextField?
    }

    /// Takes the keyboard from `window`'s terminal, if it has it, and returns that terminal,
    /// which does not take it back on its own until it is made first responder again.
    static func releaseKeyboard(in window: NSWindow?) -> NSView? {
        guard let window, let terminal = window.firstResponder as? HerdrTerminalTextView else { return nil }
        terminal.yieldsKeyboard = true
        window.makeFirstResponder(nil)
        return terminal
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            row
            if let reachNote {
                Text(reachNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("terminal-find-reach")
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(theme.sidebarBackground, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        .opacity(isPresented ? 1 : 0)
        .allowsHitTesting(isPresented)
        .accessibilityHidden(!isPresented)
        .onChange(of: paneID) { _, new in paneChanged(to: new) }
        .onChange(of: isPresented) { was, now in
            if now, !was { restoreRememberedQuery() }
        }
        .onChange(of: established) { was, now in
            guard Self.runsAgain(established: was, now: now, presented: isPresented, query: query) else { return }
            status = nil
            find(older: true)
        }
        .task(id: PollKey(active: isPresented && established && !query.isEmpty, paneID: paneID)) {
            guard isPresented, established, !query.isEmpty else { return }
            while !Task.isCancelled {
                // The composition ended with the same text, so the query did not change: search now.
                if Self.searchesAfterComposition(waiting: waitsForComposition, composing: Self.isComposing(returnFocus.field)) {
                    waitsForComposition = false
                    find(older: true)
                }
                let next = await BlockingWork.run(priority: .userInitiated) { store.terminalFindStatus() }
                let lines = await BlockingWork.run(priority: .userInitiated) { store.terminalSearchedLines() }
                if next != status { status = next }
                if lines != reach { reach = lines }
                try? await Task.sleep(for: .milliseconds(Self.pollMilliseconds))
            }
        }
        .onDisappear {
            searching?.cancel()
            store.endTerminalFind()
            store.cancelTerminalFindWidening()
        }
    }

    /// "Searched the last N lines" once the search is complete: it reaches the screen and the scrollback the
    /// emulator holds, no further.
    private var reachNote: String? {
        guard isPresented, established, !query.isEmpty else { return nil }
        return Self.reachNote(status: status, lines: reach)
    }

    /// A find put off by marked text runs once the input method has committed it.
    static func searchesAfterComposition(waiting: Bool, composing: Bool) -> Bool { waiting && !composing }

    static func reachNote(status: TerminalFindStatus?, lines: Int?) -> String? {
        guard let status, status.complete, let lines, lines > 0 else { return nil }
        return "Searched the last \(lines.formatted(.number)) lines"
    }

    private var row: some View {
        FindNavigationRow(model: self, shortcuts: isPresented, nextIsOlder: true) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            PickerField(text: $query, placeholder: "Find in Terminal", font: .systemFont(ofSize: NSFont.systemFontSize),
                        onMove: { find(older: $0 < 0) },
                        onSubmit: { find(older: !Self.shiftHeld(NSApp.currentEvent)) }, onCancel: close,
                        prepareField: { field in
                            field.setAccessibilityIdentifier("terminal-find-field")
                            returnFocus.field = field
                        })
                .frame(width: 180)
                .onChange(of: query) { _, new in
                    remember(new)
                    find(older: true)
                }
        } actions: {
            Button { close() } label: { Image(systemName: "xmark") }
                .help("Close (Escape)")
                .accessibilityLabel("Close Find")
        }
    }

    private func remember(_ text: String) {
        if keepsRemembered {
            keepsRemembered = false
            return
        }
        guard let paneID else { return }
        queries.set(text, connection: store.contextID, pane: paneID)
    }

    /// The bar opens on a pane that has a remembered query: it shows it, selected, and searches.
    private func restoreRememberedQuery() {
        guard let paneID, let kept = queries.openingQuery(connection: store.contextID, pane: paneID) else { return }
        query = kept
        DispatchQueue.main.async { returnFocus.field?.currentEditor()?.selectAll(nil) }
        find(older: true)
    }

    /// With the bar open on another pane: that pane's own query if it has one, and otherwise the text carries over.
    private func paneChanged(to new: String?) {
        status = nil
        reach = nil
        searched = false
        guard isPresented, let new else { return }
        let moved = queries.moving(to: new, connection: store.contextID, current: query)
        if moved.changed {
            query = moved.query
            return  // the query's change searches
        }
        find(older: true)
    }

    /// Shift on the Return that submitted the field: read from that key event, since the
    /// keyboard's state by the time SwiftUI calls `onSubmit` may already be another.
    static func shiftHeld(_ event: NSEvent?) -> Bool {
        (event?.modifierFlags ?? NSEvent.modifierFlags).contains(.shift)
    }

    var canMoveMatch: Bool { !query.isEmpty }

    func move(_ delta: Int) { find(older: delta > 0) }

    private struct PollKey: Equatable {
        let active: Bool
        let paneID: String?
    }

    static let pollMilliseconds = 200

    /// Whether the search runs again when the stream's state changes: when it comes back (a new emulator
    /// with no search) while the bar is open with a query.
    static func runsAgain(established was: Bool, now: Bool, presented: Bool, query: String) -> Bool {
        now && !was && presented && !query.isEmpty
    }

    var matchStatus: String {
        guard established, !query.isEmpty else { return "" }
        return TerminalFindStatus.label(status, searched: searched)
    }

    private func find(older: Bool) {
        // An input method's marked text is not a query yet: the search runs when it is committed.
        if Self.isComposing(returnFocus.field) {
            waitsForComposition = true
            return
        }
        waitsForComposition = false
        searching?.cancel()
        let text = query
        guard !text.isEmpty else {
            status = nil
            searched = false
            store.endTerminalFind()
            return
        }
        searching = Task {
            _ = await store.findInTerminal(text, older: older)
            guard !Task.isCancelled, text == query else { return }
            // The search ends when its find returns; its status is then final.
            status = store.terminalFindStatus()
            searched = true
        }
    }

    private func close() {
        searching?.cancel()
        store.endTerminalFind()
        store.cancelTerminalFindWidening()
        // The pane keeps what it searched, to show it again when the bar reopens.
        if !query.isEmpty { keepsRemembered = true }
        query = ""
        status = nil
        reach = nil
        searched = false
        onClose()
        // Return subsequent keystrokes to the terminal that opened Find.
        if let view = returnFocus.view, let window = view.window {
            DispatchQueue.main.async { window.makeFirstResponder(view) }
        }
    }
}

/// The query each pane of each connection last searched, so reopening the bar (or coming back to the pane)
/// shows it again. Owned by the window and not published: nothing draws it.
///
/// A connection is its `HerdrStore.contextID` (machine, session and backend: the id `HerdrConnectionCatalog` and the
/// window's saved state use), never the store's address. Core pane ids (`t1`) repeat across connections, so a pane id
/// alone is not a key, and a freed store's address can be handed to the next store, which would then inherit the queries
/// of a connection that is gone (#485). The window forgets a connection's entries when the connection leaves it.
@MainActor
final class TerminalFindQueries {
    private struct Key: Hashable {
        let connection: String
        let pane: String
    }

    private var queries: [Key: String] = [:]

    func query(connection: String, pane: String) -> String? {
        queries[Key(connection: connection, pane: pane)]
    }

    func set(_ query: String, connection: String, pane: String) {
        let key = Key(connection: connection, pane: pane)
        if query.isEmpty { queries[key] = nil } else { queries[key] = query }
    }

    /// Forgets the queries of panes a connection no longer has.
    func prune(connection: String, keeping panes: Set<String>) {
        queries = queries.filter { $0.key.connection != connection || panes.contains($0.key.pane) }
    }

    /// Prunes with a loaded tree only: no snapshot, or one with no panes (a reconnect in between), forgets nothing.
    func prune(connection: String, loadedPanes panes: [String]?) {
        guard let panes, !panes.isEmpty else { return }
        prune(connection: connection, keeping: Set(panes))
    }

    /// Forgets every query of the connections the window no longer has.
    func keep(connections: Set<String>) {
        queries = queries.filter { connections.contains($0.key.connection) }
    }

    /// What the bar opens on a pane with: its remembered query, when it has one.
    func openingQuery(connection: String, pane: String) -> String? {
        guard let kept = query(connection: connection, pane: pane), !kept.isEmpty else { return nil }
        return kept
    }

    /// The bar moves to `pane` while showing `current`: the pane's own query if it has a different one (`changed`),
    /// and otherwise the text carries over and becomes that pane's.
    func moving(to pane: String, connection: String, current: String) -> (query: String, changed: Bool) {
        if let kept = query(connection: connection, pane: pane), kept != current { return (kept, true) }
        set(current, connection: connection, pane: pane)
        return (current, false)
    }

    var count: Int { queries.count }
}

extension TerminalFindBar {
    /// Whether the field is composing text (an input method's marked text): nothing is searched until it commits.
    static func isComposing(_ field: NSTextField?) -> Bool {
        (field?.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
    }
}
