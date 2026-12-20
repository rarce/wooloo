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
    /// The terminal that had the keyboard when the bar opened, which gets it back on close.
    let returnFocus: WeakView
    let onClose: () -> Void

    @Environment(\.woolooTheme) private var theme
    @State private var query = ""
    /// The search's own progress, read about every 200 ms while the bar is open with a query.
    @State private var status: TerminalFindStatus?
    @State private var searched = false
    @State private var searching: Task<Void, Never>?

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
                .onChange(of: query) { _, _ in find(older: true) }
        } actions: {
            Button { close() } label: { Image(systemName: "xmark") }
                .help("Close (Escape)")
                .accessibilityLabel("Close Find")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(theme.sidebarBackground, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        .opacity(isPresented ? 1 : 0)
        .allowsHitTesting(isPresented)
        .accessibilityHidden(!isPresented)
        .onChange(of: paneID) { _, _ in
            if isPresented { find(older: true) }
        }
        .onChange(of: established) { was, now in
            guard Self.runsAgain(established: was, now: now, presented: isPresented, query: query) else { return }
            status = nil
            find(older: true)
        }
        .task(id: PollKey(active: isPresented && established && !query.isEmpty, paneID: paneID)) {
            guard isPresented, established, !query.isEmpty else { return }
            while !Task.isCancelled {
                let next = await BlockingWork.run(priority: .userInitiated) { store.terminalFindStatus() }
                if next != status { status = next }
                try? await Task.sleep(for: .milliseconds(Self.pollMilliseconds))
            }
        }
        .onDisappear {
            searching?.cancel()
            store.endTerminalFind()
        }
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
        query = ""
        status = nil
        searched = false
        onClose()
        // Return subsequent keystrokes to the terminal that opened Find.
        if let view = returnFocus.view, let window = view.window {
            DispatchQueue.main.async { window.makeFirstResponder(view) }
        }
    }
}
