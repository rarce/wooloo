import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: New tab buttons

/// A tab bar button's icon with a small "+" at its top-left corner, cut out of the bar's
/// background so it stays legible over the symbol.
struct TabBarAddIcon: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: typography.secondary))
            .padding(.top, 4)
            .padding(.leading, 5)
            .overlay(alignment: .topLeading) {
                Image(systemName: "plus")
                    .font(.system(size: max(6, typography.tiny - 1), weight: .black))
                    .foregroundStyle(theme.accent)
                    .padding(1.5)
                    .background(theme.barBackground, in: Circle())
            }
    }
}

// MARK: Middle click

extension View {
    /// Runs `action` when the middle mouse button is clicked on the view. Other clicks, drags,
    /// context menus and scrolling reach the view as usual.
    func onMiddleClick(perform action: @escaping () -> Void) -> some View {
        overlay(MiddleClickCatcher(action: action))
    }
}

private struct MiddleClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> MiddleClickView {
        let view = MiddleClickView()
        view.action = action
        return view
    }

    func updateNSView(_ view: MiddleClickView, context: Context) {
        view.action = action
    }
}

/// Takes only middle button events: for any other event its hit test finds nothing, so the
/// SwiftUI content under it gets the event.
final class MiddleClickView: NSView {
    var action: () -> Void = {}
    private var pressed = false

    private static func isMiddle(_ event: NSEvent?) -> Bool {
        guard let event, [.otherMouseDown, .otherMouseUp, .otherMouseDragged].contains(event.type) else { return false }
        return event.buttonNumber == 2
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        Self.isMiddle(NSApp.currentEvent) ? super.hitTest(point) : nil
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseDown(with: event) }
        pressed = true
    }

    /// Acts on release over the view, as browsers and VS Code close tabs.
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseUp(with: event) }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if pressed && inside { action() }
        pressed = false
    }
}

// MARK: Reordering tabs

/// The tab bar's groups; a tab moves only within its own. Search is a group of one: it only
/// moves into a panel.
enum TabDragGroup {
    case terminal, document, search
}

/// The tab being dragged and where it would drop. Tab drags carry only types private to
/// wooloo, so the explorer and Finder ignore them, and the tab bar ignores theirs: terminal
/// tabs `type`, which the terminal view takes to split inside Herdr, and document and Search
/// tabs `panelType`, which the main area's panels take.
@MainActor
final class TabDragModel: ObservableObject {
    // Keep these data types exported in Info.plist: runtime-only types do not reach
    // SwiftUI drop destinations on macOS.
    static let type = UTType(exportedAs: "dev.wooloo.tab", conformingTo: .data)
    static let panelType = UTType(exportedAs: "dev.wooloo.panel-tab", conformingTo: .data)
    static let types = [type, panelType]

    static func type(of group: TabDragGroup) -> UTType {
        group == .terminal ? type : panelType
    }

    /// A drop place: before or after the tab at `index` of `group`.
    struct Target: Equatable {
        let group: TabDragGroup
        let index: Int
        let after: Bool

        /// The gap the tab goes into, 0 before the first tab, as `tab.move` takes it.
        var insertIndex: Int { index + (after ? 1 : 0) }
    }

    @Published private(set) var dragged: (group: TabDragGroup, id: String)?
    /// Published only when it changes, to move the insertion line.
    @Published private(set) var target: Target?

    @Published private(set) var isDraggingTerminalTab = false
    private var dragEndTimer: Timer?
    private(set) var spaceConnection: HerdrActionConnection?
    private(set) var spaceNonce: String?
    private(set) weak var spaceDestinations: HerdrDestinations?
    private(set) var spaceShouldFollow: () -> Bool = { true }

    func begin(_ group: TabDragGroup, id: String, connection: HerdrActionConnection? = nil,
               destinations: HerdrDestinations? = nil, shouldFollow: @escaping () -> Bool = { true }) -> NSItemProvider {
        spaceDestinations = destinations
        spaceShouldFollow = shouldFollow
        spaceConnection = connection
        spaceNonce = connection == nil ? nil : UUID().uuidString
        let payload = spaceNonce ?? id
        dragged = (group, id)
        target = nil
        dragEndTimer?.invalidate()
        isDraggingTerminalTab = group == .terminal
        if isDraggingTerminalTab {
            // SwiftUI retains its item provider after cancelled drags. Watch the physical
            // release as well as successful drops, including releases outside the window.
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                MainActor.assumeIsolated {
                    if NSEvent.pressedMouseButtons & 1 == 0 { self.finishDragging() }
                }
            }
            dragEndTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.type(of: group).identifier,
                                            visibility: .ownProcess) { completion in
            completion(Data(payload.utf8), nil)
            return nil
        }
        WoolooDragPasteboard.mark(provider)
        return provider
    }

    func accepts(_ group: TabDragGroup, _ info: DropInfo) -> Bool {
        // A layout wooloo can't read takes no reordering.
        if group == .terminal, spaceConnection?.store.layoutLocked == true { return false }
        return dragged?.group == group && info.hasItemsConforming(to: [Self.type(of: group)])
    }

    func hover(_ target: Target?) {
        if self.target != target { self.target = target }
    }

    func leave(_ group: TabDragGroup, index: Int) {
        if target?.group == group && target?.index == index { target = nil }
    }

    /// The terminal tab being dragged, which the panes can also take to split.
    var draggedTerminalTab: String? {
        dragged?.group == .terminal ? dragged?.id : nil
    }

    /// The dragged terminal tab, ending the drag, for a drop outside the tab bar.
    func dropTerminalTab() -> String? {
        defer { endDrag() }
        return draggedTerminalTab
    }

    /// The document or Search tab being dragged, which the main area's panels take.
    var draggedPanelTab: String? {
        dragged?.group == .terminal ? nil : dragged?.id
    }

    /// The dragged document or Search tab, ending the drag, for a drop on the panels.
    func dropPanelTab() -> String? {
        defer { endDrag() }
        return draggedPanelTab
    }

    func cancel() { endDrag() }

    /// Hide drag affordances on release without invalidating a drop loading its payload.
    func finishDragging() {
        dragEndTimer?.invalidate()
        dragEndTimer = nil
        isDraggingTerminalTab = false
    }

    private func endDrag() {
        finishDragging()
        spaceConnection = nil
        spaceDestinations = nil
        spaceNonce = nil
        spaceShouldFollow = { true }
        dragged = nil
        if target != nil { target = nil }
    }

    /// The dragged tab's ID and the gap it drops into, ending the drag.
    func drop() -> (id: String, insertIndex: Int)? {
        defer { endDrag() }
        guard let dragged, let target, target.group == dragged.group else { return nil }
        return (dragged.id, target.insertIndex)
    }
}

extension View {
    /// Makes a tab draggable within its group, showing where a dragged tab of the group would
    /// go: on the side of the tab under the pointer. `onMove` gets the dragged tab's ID and its
    /// gap, as `TabDragModel.Target.insertIndex`.
    func tabReorder(_ group: TabDragGroup, id: String, index: Int, drag: TabDragModel,
                    connection: HerdrActionConnection? = nil, destinations: HerdrDestinations? = nil,
                    shouldFollow: @escaping () -> Bool = { true }, onMove: @escaping (String, Int) -> Void) -> some View {
        modifier(TabReorderModifier(group: group, id: id, index: index, drag: drag, connection: connection, destinations: destinations, shouldFollow: shouldFollow, onMove: onMove))
    }

    /// Drops on the bar's space after a group's tabs, which put the dragged tab last in its
    /// group: after the tab at the group's `lastIndex`.
    func tabDropAtEnd(drag: TabDragModel, _ ends: [TabDragGroup: TabDropEnd]) -> some View {
        onDrop(of: TabDragModel.types, delegate: TabEndDropDelegate(drag: drag, ends: ends))
    }
}

/// Where a group's tabs end, and how one of them moves.
struct TabDropEnd {
    let lastIndex: Int
    let onMove: (String, Int) -> Void
}

private struct TabReorderModifier: ViewModifier {
    @Environment(\.woolooTheme) private var theme
    let group: TabDragGroup
    let id: String
    let index: Int
    @ObservedObject var drag: TabDragModel
    let connection: HerdrActionConnection?
    let destinations: HerdrDestinations?
    let shouldFollow: () -> Bool
    let onMove: (String, Int) -> Void
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onDrag { drag.begin(group, id: id, connection: connection, destinations: destinations, shouldFollow: shouldFollow) }
            .onDrop(of: TabDragModel.types, delegate: TabDropDelegate(group: group, index: index, width: width,
                                                                       drag: drag, onMove: onMove))
            .overlay(alignment: drag.target?.after == true ? .trailing : .leading) {
                if let target = drag.target, target.group == group, target.index == index {
                    // In the 2-point gap between tabs.
                    Rectangle()
                        .fill(theme.accent)
                        .frame(width: 2)
                        .offset(x: target.after ? 2 : -2)
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct TabDropDelegate: DropDelegate {
    let group: TabDragGroup
    let index: Int
    /// The tab's width, to tell its halves apart; nil drops after it wherever the pointer is.
    let width: CGFloat?
    let drag: TabDragModel
    let onMove: (String, Int) -> Void

    private func target(_ info: DropInfo) -> TabDragModel.Target {
        TabDragModel.Target(group: group, index: index, after: width.map { info.location.x >= $0 / 2 } ?? true)
    }

    func validateDrop(info: DropInfo) -> Bool { drag.accepts(group, info) }

    func dropEntered(info: DropInfo) {
        if drag.accepts(group, info) { drag.hover(target(info)) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard drag.accepts(group, info) else { return nil }
        drag.hover(target(info))
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        drag.leave(group, index: index)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard drag.accepts(group, info) else { return false }
        drag.hover(target(info))
        guard let move = drag.drop() else { return false }
        onMove(move.id, move.insertIndex)
        return true
    }
}

private struct TabEndDropDelegate: DropDelegate {
    let drag: TabDragModel
    let ends: [TabDragGroup: TabDropEnd]

    /// The dragged tab's group, when it ends here.
    private func end(_ info: DropInfo) -> (TabDragGroup, TabDropEnd)? {
        guard let group = drag.dragged?.group, let end = ends[group], drag.accepts(group, info) else { return nil }
        return (group, end)
    }

    func validateDrop(info: DropInfo) -> Bool { end(info) != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard let (group, end) = end(info) else { return nil }
        drag.hover(TabDragModel.Target(group: group, index: end.lastIndex, after: true))
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if let (group, end) = end(info) { drag.leave(group, index: end.lastIndex) }
    }

    func performDrop(info: DropInfo) -> Bool {
        guard let (group, end) = end(info) else { return false }
        drag.hover(TabDragModel.Target(group: group, index: end.lastIndex, after: true))
        guard let move = drag.drop() else { return false }
        end.onMove(move.id, move.insertIndex)
        return true
    }
}

// MARK: Saving untitled files

/// Asks where to save an untitled document: a path relative to the Space root, the same for
/// a Space on this Mac or over SSH. Missing folders are created; an existing file is refused.
struct UntitledSaveSheet: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let title: String
    let location: WorkspaceFileLocation
    let save: (String) async -> String?
    let cancel: () -> Void
    @State private var path: String
    @State private var error: String?
    @State private var isSaving = false
    @FocusState private var fieldFocused: Bool

    init(title: String, location: WorkspaceFileLocation, save: @escaping (String) async -> String?,
         cancel: @escaping () -> Void) {
        self.title = title
        self.location = location
        self.save = save
        self.cancel = cancel
        _path = State(initialValue: title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Save “\(title)”")
                .font(.system(size: typography.heading, weight: .semibold))
            Text("Path relative to the Space root. Missing folders are created.")
                .font(.system(size: typography.secondary))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Image(systemName: location.isLocal ? "desktopcomputer" : "network")
                    .foregroundStyle(.secondary)
                Text("\(location.machineLabel) · \(location.root)/")
                    .font(.system(size: typography.secondary, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            TextField("File name", text: $path)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: typography.body, design: .monospaced))
                .focused($fieldFocused)
                .onSubmit(commit)
                .disabled(isSaving)
            if let error {
                Text(error)
                    .font(.system(size: typography.secondary))
                    .foregroundStyle(theme.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if isSaving { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || path.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 420)
        // Quitting backs up the draft; only a save under way holds it.
        .allowsQuitWhileShown(!isSaving)
        .onAppear { fieldFocused = true }
    }

    private func commit() {
        guard !isSaving else { return }
        isSaving = true
        error = nil
        Task {
            error = await save(path)
            isSaving = false
        }
    }
}

/// Compact, named tabs shared by Explorer, GitHub and the Agents section. The selected destination always fits;
/// the overflow menu retains every destination rather than reducing tabs to unlabeled icons.
struct PanelTab: Identifiable, Equatable {
    let id: String
    let title: String
    let icon: String
    var count: Int? = nil
    var displayTitle: String { title + (count.map { " (\($0.formatted()))" } ?? "") }
    /// "Changes 4", for a strip with no room for parentheses.
    var shortTitle: String { title + (count.map { " \($0.formatted())" } ?? "") }

    static let explorer = [
        PanelTab(id: "files", title: "Files", icon: "doc.text"),
        PanelTab(id: "changes", title: "Changes", icon: "arrow.left.arrow.right"),
        PanelTab(id: "history", title: "History", icon: "clock.arrow.circlepath"),
        PanelTab(id: "branches", title: "Branches", icon: "arrow.triangle.branch")
    ]
    static let github = [
        PanelTab(id: "issues", title: "Issues", icon: "circle.dotted"),
        PanelTab(id: "prs", title: "Pull Requests", icon: "arrow.triangle.pull")
    ]
    /// Pending crew decisions count on Board when that tab is visible, else on Crew.
    static func agents(crewDecisions: Int, showBoard: Bool = false) -> [PanelTab] {
        let badge = crewDecisions > 0 ? crewDecisions : nil
        if showBoard {
            return [
                PanelTab(id: "agents", title: "Agents", icon: "terminal"),
                PanelTab(id: "crew", title: "Crew", icon: "person.3"),
                PanelTab(id: "board", title: "Board", icon: "list.clipboard", count: badge)
            ]
        }
        return [
            PanelTab(id: "agents", title: "Agents", icon: "terminal"),
            PanelTab(id: "crew", title: "Crew", icon: "person.3", count: badge)
        ]
    }
}

struct PanelTabStrip: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let tabs: [PanelTab]
    @Binding var selection: String

    var prefersTitles = false
    /// Explorer's: titles keep their text, without icons, wherever they fit; when they do not,
    /// every tab is an icon. Either way no width depends on which tab is selected.
    var keepsTitles = false

    private func title(_ tab: PanelTab) -> String { keepsTitles ? tab.shortTitle : tab.displayTitle }

    /// Measured in the selected tab's weight, so selecting one never makes it wider.
    private func textWidth(_ tab: PanelTab) -> CGFloat {
        let font = NSFont.systemFont(ofSize: typography.secondary, weight: .semibold)
        return ceil((title(tab) as NSString).size(withAttributes: [.font: font]).width)
    }

    private func width(_ tab: PanelTab) -> CGFloat { textWidth(tab) + 38 }

    /// The room around each title when the strip shows text alone, or nil when it does not:
    /// every tab fits with its icon, or not even the titles fit.
    func titlePadding(in width: CGFloat) -> CGFloat? {
        guard prefersTitles || keepsTitles, !tabs.isEmpty,
              tabs.reduce(0, { $0 + self.width($1) }) > width else { return nil }
        let count = CGFloat(tabs.count)
        let room = ((width - tabs.reduce(0, { $0 + textWidth($1) })) / count).rounded(.down)
        // Explorer's titles close up before they give way to icons.
        return room >= (keepsTitles ? 8 : 14) ? min(room, 14) : nil
    }

    /// Whether every tab, the selected one too, is only its icon and count.
    func showsOnlyIcons(in width: CGFloat) -> Bool {
        keepsTitles && tabs.reduce(0, { $0 + self.width($1) }) > width && titlePadding(in: width) == nil
            && tabs.reduce(0, { $0 + compactWidth($1) }) <= width
    }

    /// An unselected tab shown as its icon, and its count, when the titles do not all fit.
    private func compactWidth(_ tab: PanelTab) -> CGFloat {
        guard let count = tab.count else { return 30 }
        let font = NSFont.systemFont(ofSize: typography.caption)
        return ceil((count.formatted() as NSString).size(withAttributes: [.font: font]).width) + 36
    }

    /// Whether the unselected tabs show as icons: the titles do not all fit, but the selected
    /// title and every other icon do, so no tab moves into the overflow menu.
    func isCompact(in width: CGFloat) -> Bool {
        guard tabs.reduce(0, { $0 + self.width($1) }) > width,
              let active = tabs.first(where: { $0.id == selection }) ?? tabs.first else { return false }
        return self.width(active) + tabs.filter { $0.id != active.id }.reduce(0, { $0 + compactWidth($1) }) <= width
    }

    func visibleTabs(in width: CGFloat) -> [PanelTab] {
        guard tabs.reduce(0, { $0 + self.width($1) }) > width, !isCompact(in: width) else { return tabs }
        guard let active = tabs.first(where: { $0.id == selection }) ?? tabs.first else { return [] }
        var remaining = width - 30 - self.width(active)
        var visible = Set([active.id])
        for tab in tabs where tab.id != active.id {
            if self.width(tab) <= remaining {
                visible.insert(tab.id)
                remaining -= self.width(tab)
            }
        }
        return tabs.filter { visible.contains($0.id) }
    }

    var body: some View {
        GeometryReader { geometry in
            let room = titlePadding(in: geometry.size.width)
            let allIcons = showsOnlyIcons(in: geometry.size.width)
            let visible = room != nil || allIcons ? tabs : visibleTabs(in: geometry.size.width)
            let compact = room == nil && isCompact(in: geometry.size.width)
            HStack(spacing: 0) {
                ForEach(visible) { tab in
                    let iconOnly = allIcons || (compact && selection != tab.id)
                    let tabWidth: CGFloat = iconOnly ? compactWidth(tab) : room.map { textWidth(tab) + $0 } ?? width(tab)
                    Button { selection = tab.id } label: {
                        Group {
                            if iconOnly {
                                HStack(spacing: 3) {
                                    Image(systemName: tab.icon)
                                    if let count = tab.count {
                                        Text(count.formatted()).font(.system(size: typography.caption)).monospacedDigit()
                                    }
                                }
                            } else if room != nil {
                                Text(title(tab)).lineLimit(1)
                            } else {
                                Label(title(tab), systemImage: tab.icon)
                            }
                        }
                            .font(.system(size: typography.secondary, weight: selection == tab.id ? .semibold : .regular))
                            .foregroundStyle(selection == tab.id ? Color.primary : .secondary)
                            .frame(width: tabWidth, height: typography.metric(32))
                            .background(selection == tab.id ? theme.barBackground : .clear)
                            .overlay(alignment: .bottom) {
                                if selection == tab.id { theme.accent.frame(height: 1) }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(iconOnly ? tab.displayTitle : "")
                    .accessibilityLabel(tab.displayTitle)
                    .accessibilityAddTraits(selection == tab.id ? .isSelected : [])
                }
                Spacer(minLength: 0)
                if visible.count < tabs.count {
                    Menu {
                        ForEach(tabs) { tab in
                            Button { selection = tab.id } label: {
                                Label(tab.displayTitle, systemImage: selection == tab.id ? "checkmark" : tab.icon)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 26, height: typography.metric(32))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("All tabs")
                    .accessibilityLabel("All tabs")
                }
            }
        }
        .frame(height: typography.metric(32))
    }
}


/// Shared geometry for terminal, search and document tabs; their existing actions and drag
/// groups remain owned by ContentView.
struct EditorTabStyle: ViewModifier {
    @Environment(\.woolooTheme) private var theme
    let selected: Bool
    let presence: Color

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    selected ? theme.sidebarBackground : theme.barBackground.opacity(0.45)
                    presence
                }
            }
            .overlay(alignment: .trailing) { Color.primary.opacity(0.08).frame(width: 1) }
            .overlay(alignment: .top) {
                if selected { theme.accent.opacity(0.8).frame(height: 1) }
            }
            .overlay(alignment: .bottom) {
                if !selected { Color.primary.opacity(0.08).frame(height: 1) }
            }
    }
}
