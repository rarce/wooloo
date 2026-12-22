import AppKit
import SwiftUI

/// Find in Review (⌘F, #394): a plain-text search over the changes of the scope. Files whose patch is not read are
/// read in batches while the bar is open, and the search stops asking for more when it closes. A file the person
/// folded is skipped and counted, so a match is never hidden in silence.
extension ReviewSession {
    func openFind() {
        if !find.isOpen {
            find.isOpen = true
            findGeneration &+= 1
            // Every patch of the scope, in the batches the table's own loads use.
            loadPatches()
        }
        refreshFind()
        findFocusRequest &+= 1
    }

    func closeFind() {
        guard find.isOpen else { return }
        findGeneration &+= 1
        find = ReviewFindState(caseSensitive: find.caseSensitive)
        controller.focus()
    }

    func setFindQuery(_ query: String) {
        find.query = query
        find.current = nil
        refreshFind()
        // Typing goes to the first match, the way the editor's find does.
        if !find.result.matches.isEmpty { stepFind(1) }
    }

    func setFindCaseSensitive(_ value: Bool) {
        find.caseSensitive = value
        find.current = nil
        refreshFind()
    }

    func stepFind(_ delta: Int) {
        guard find.isOpen, let next = ReviewFind.step(from: find.current, delta: delta, count: find.result.matches.count) else { return }
        find.current = next
        controller.reveal(find.result.matches[next])
        announce(find.status)
    }

    /// The matches again, after the diff, the folded files or the query changed.
    func refreshFind() {
        guard find.isOpen else { return }
        let old = find.result.matches
        let result = ReviewFind.search(find.query, in: diff, collapsed: collapsed, caseSensitive: find.caseSensitive)
        find.current = ReviewFindState.keeping(find.current, from: old, in: result.matches)
        find.result = result
        let unread = state.needingPatch(visible: Set(state.files.map(\.path)))
        find.isLoading = !unread.isEmpty || state.isReading
        // No read is started here: each batch's completion asks for the next, so one batch is in flight at a time.
    }
}

/// The bar above the diff: the field, Case Sensitive, the count and the buttons for the next and previous match.
struct ReviewFindBar: View {
    @ObservedObject var session: ReviewSession
    @FocusState private var focused: Bool
    @Environment(\.woolooTypography) private var typography
    @State private var query = ""

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Find in changes", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: typography.secondary))
                .focused($focused)
                .onSubmit { session.stepFind(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1) }
                .onChange(of: query) { _, value in if value != session.find.query { session.setFindQuery(value) } }
                .accessibilityLabel("Find in changes")
                .accessibilityIdentifier("review-find-field")
            Toggle(isOn: Binding(get: { session.find.caseSensitive }, set: { session.setFindCaseSensitive($0) })) {
                Text("Aa").font(.system(size: typography.secondary, weight: .medium))
            }
            .toggleStyle(.button)
            .help("Match Case")
            .accessibilityLabel("Match case")
            Text(session.find.status)
                .font(.system(size: typography.secondary)).foregroundStyle(.secondary)
                .accessibilityIdentifier("review-find-status")
            Spacer(minLength: 0)
            Button { session.stepFind(-1) } label: { Image(systemName: "chevron.up") }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .help("Previous Match (⇧⌘G)")
                .accessibilityLabel("Previous match")
                .disabled(session.find.result.matches.isEmpty)
            Button { session.stepFind(1) } label: { Image(systemName: "chevron.down") }
                .keyboardShortcut("g", modifiers: .command)
                .help("Next Match (⌘G)")
                .accessibilityLabel("Next match")
                .disabled(session.find.result.matches.isEmpty)
            Button("Done") { session.closeFind() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("review-find-done")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .onAppear {
            query = session.find.query
            focused = true
        }
        // ⌘F again, or the command from the palette, puts the cursor back in the field.
        .onChange(of: session.findFocusRequest) { _, _ in focused = true }
        .onExitCommand { session.closeFind() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("review-find-bar")
    }
}
