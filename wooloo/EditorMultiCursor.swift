import AppKit
import Carbon.HIToolbox
import CodeEditSourceEditor
import CodeEditTextView

/// The editor's selections, sorted by location, and the one added last, which the multi-cursor
/// commands continue from.
struct MultiCursorSelection: Equatable {
    var ranges: [NSRange]
    var newest: NSRange
    var visualCarets: [Int: TextSelectionManager.TextSelection.VisualCaret]

    init(ranges: [NSRange], newest: NSRange,
         visualCarets: [Int: TextSelectionManager.TextSelection.VisualCaret] = [:]) {
        var seen = Set<NSRange>()
        self.ranges = ranges.filter { seen.insert($0).inserted }.sorted { $0.location < $1.location }
        self.newest = newest
        let cursors = Set(self.ranges.filter(\.isEmpty).map(\.location))
        self.visualCarets = visualCarets.filter { cursors.contains($0.key) }
    }
}

/// Multi-cursor commands as in Zed, on plain ranges so they can be tested without an editor.
/// Occurrences match case-sensitively; `wordwise` also requires word boundaries, which is how a
/// run started from a cursor (rather than a selection) matches. ⌥⌘↑/↓ keep their goal as a
/// display column (`DisplayColumns`) here, so tabs and wide characters do not shift it; the
/// editor measures it in points where it can (`EditorMultiCursorCoordinator`).
enum MultiCursor {
    /// ⌘D: selects the word under an empty newest selection (and under every other cursor), or
    /// adds the next occurrence of the newest selection after it, wrapping around. With
    /// `replaceNewest` (⌘K ⌘D) the newest selection is dropped in favor of the next occurrence.
    static func selectNext(_ selection: MultiCursorSelection, in text: NSString, wordwise: Bool,
                           replaceNewest: Bool = false) -> MultiCursorSelection? {
        selectOccurrence(selection, in: text, wordwise: wordwise, replaceNewest: replaceNewest, backward: false)
    }

    /// ⌃⌘G (or ⌃⌘D): as ⌘D, but adds the previous occurrence before the newest selection,
    /// wrapping around to the end. ⌘K ⌃⌘G (or ⌘K ⌃⌘D) replaces the newest selection.
    static func selectPrevious(_ selection: MultiCursorSelection, in text: NSString, wordwise: Bool,
                               replaceNewest: Bool = false) -> MultiCursorSelection? {
        selectOccurrence(selection, in: text, wordwise: wordwise, replaceNewest: replaceNewest, backward: true)
    }

    private static func selectOccurrence(_ selection: MultiCursorSelection, in text: NSString, wordwise: Bool,
                                         replaceNewest: Bool, backward: Bool) -> MultiCursorSelection? {
        if selection.newest.length == 0 {
            guard let newest = wordRange(at: selection.newest.location, in: text) else { return nil }
            let ranges = selection.ranges.map { $0.length == 0 ? wordRange(at: $0.location, in: text) ?? $0 : $0 }
            return MultiCursorSelection(ranges: ranges, newest: newest)
        }
        let query = text.substring(with: selection.newest)
        let others = selection.ranges.filter { !replaceNewest || $0 != selection.newest }
        let candidates = occurrences(of: query, in: text, wholeWord: wordwise).filter { match in
            match != selection.newest && !others.contains { NSIntersectionRange($0, match).length > 0 || $0 == match }
        }
        let found = backward
            ? candidates.last(where: { NSMaxRange($0) <= selection.newest.location }) ?? candidates.last
            : candidates.first(where: { $0.location >= NSMaxRange(selection.newest) }) ?? candidates.first
        guard let found else { return nil }
        return MultiCursorSelection(ranges: others + [found], newest: found)
    }

    /// ⇧⌘L: selects every occurrence of the newest selection, or of the word under it when empty.
    static func selectAll(_ selection: MultiCursorSelection, in text: NSString,
                          wordwise: Bool) -> MultiCursorSelection? {
        var newest = selection.newest
        var wholeWord = wordwise
        if newest.length == 0 {
            guard let word = wordRange(at: newest.location, in: text) else { return nil }
            newest = word
            wholeWord = true
        }
        let matches = occurrences(of: text.substring(with: newest), in: text, wholeWord: wholeWord)
        guard !matches.isEmpty else { return nil }
        return MultiCursorSelection(ranges: matches, newest: matches.contains(newest) ? newest : matches[0])
    }

    /// ⌥⌘↑ / ⌥⌘↓: adds a cursor on the line above the topmost selection or below the bottommost
    /// (below where it ends, when it spans lines), at display column `goalColumn` (clamped to the
    /// line). A selection on one line adds the same display columns, on the nearest line long
    /// enough to hold part of them. `width` overrides the base selection's own display width, so
    /// a run of presses keeps the width it started with after adding a shorter part on a short line.
    static func addCursor(_ selection: MultiCursorSelection, in text: NSString, above: Bool,
                          goalColumn: Int, width: Int? = nil, tabWidth: Int = 4) -> MultiCursorSelection? {
        guard let base = above ? selection.ranges.first : selection.ranges.last else { return nil }
        let width = width ?? displayWidth(of: base, in: text, tabWidth: tabWidth)
        return addCursor(selection, in: text, above: above) { line in
            let contents = text.substring(with: line)
            let start = DisplayColumns.offset(forColumn: goalColumn, in: contents, tabWidth: tabWidth)
            let end = width > 0 ? DisplayColumns.offset(forColumn: goalColumn + width, in: contents, tabWidth: tabWidth)
                : start
            return width > 0 && end <= start ? nil : (line.location + start, line.location + end)
        }
    }

    /// ⌥⌘↑ / ⌥⌘↓ with the goal measured by `span`, which gives the offsets a line's contents (its
    /// range without the line break) holds the goal between, or nil to skip a line too short for it.
    static func addCursor(_ selection: MultiCursorSelection, in text: NSString, above: Bool,
                          span: (_ line: NSRange) -> (start: Int, end: Int)?) -> MultiCursorSelection? {
        guard let base = above ? selection.ranges.first : selection.ranges.last else { return nil }
        let startLine = text.lineRange(for: NSRange(location: base.location, length: 0))
        var line = above ? startLine : text.lineRange(for: NSRange(location: NSMaxRange(base), length: 0))
        while true {
            if above {
                guard line.location > 0 else { return nil }
                line = text.lineRange(for: NSRange(location: line.location - 1, length: 0))
            } else {
                guard NSMaxRange(line) < text.length || (NSMaxRange(line) == text.length && endsWithNewline(line, text))
                else { return nil }
                if NSMaxRange(line) == text.length {
                    line = NSRange(location: text.length, length: 0)
                } else {
                    line = text.lineRange(for: NSRange(location: NSMaxRange(line), length: 0))
                }
            }
            let contents = NSRange(location: line.location, length: contentsEnd(of: line, in: text) - line.location)
            guard let (start, end) = span(contents) else { continue }
            let added = NSRange(location: start, length: end - start)
            return MultiCursorSelection(ranges: selection.ranges + [added], newest: added)
        }
    }

    /// The display columns a selection on one line covers; 0 for a cursor or one spanning lines,
    /// which ⌥⌘↑/↓ repeat as cursors.
    static func displayWidth(of range: NSRange, in text: NSString, tabWidth: Int) -> Int {
        let line = text.lineRange(for: NSRange(location: range.location, length: 0))
        guard range.length > 0, NSMaxRange(range) <= contentsEnd(of: line, in: text) else { return 0 }
        return DisplayColumns.column(of: NSMaxRange(range), in: text, tabWidth: tabWidth)
            - DisplayColumns.column(of: range.location, in: text, tabWidth: tabWidth)
    }

    /// Option-drag: one selection per line from the line holding `anchor` to the one holding
    /// `head`, covering display columns `anchorColumn` to `headColumn` (either way round). As in
    /// Zed, a line whose display width is less than the left column is skipped, and one that
    /// ends inside the columns is selected to its end, so a line exactly as long as the left
    /// column gets a cursor at its end. The selection on the head's line is the newest; nil when
    /// every line is too short.
    static func columnSelection(in text: NSString, anchor: Int, anchorColumn: Int, head: Int, headColumn: Int,
                                tabWidth: Int = 4) -> MultiCursorSelection? {
        let anchorLine = text.lineRange(for: NSRange(location: min(max(anchor, 0), text.length), length: 0))
        let headLine = text.lineRange(for: NSRange(location: min(max(head, 0), text.length), length: 0))
        var line = anchorLine.location <= headLine.location ? anchorLine : headLine
        let last = max(anchorLine.location, headLine.location)
        var rows: [DisplayRow] = []
        while true {
            rows.append(DisplayRow(range: NSRange(location: line.location,
                                                  length: contentsEnd(of: line, in: text) - line.location),
                                   endsLine: true))
            guard line.location < last else { break }
            if NSMaxRange(line) < text.length {
                line = text.lineRange(for: NSRange(location: NSMaxRange(line), length: 0))
            } else if endsWithNewline(line, text) {
                line = NSRange(location: text.length, length: 0)
            } else {
                break
            }
        }
        let anchorFirst = anchorLine.location <= headLine.location
        return columnSelection(in: text, rows: rows, anchorColumn: anchorColumn,
                               headRow: anchorFirst ? rows.count - 1 : 0, headColumn: headColumn, tabWidth: tabWidth)
    }

    /// A row of text as the editor shows it: a whole line, or with line wrapping on, the part of
    /// one on a row of its own. `range` leaves out the line break.
    struct DisplayRow: Equatable {
        var range: NSRange
        /// Whether the row is the last of its line, rather than one the line wraps after.
        var endsLine: Bool
    }

    /// Option-drag over display rows, `rows` being every row from the top of the block to its
    /// bottom in order, the anchor's and the head's rows at either end: one selection per row
    /// covering display columns `anchorColumn` to `headColumn`, counted from the row's start, so
    /// that a block over wrapped lines is rectangular on screen, as in Zed. Rows too short for the left column are skipped and
    /// those ending inside the columns are selected to their end, as for whole lines; a wrapped
    /// row is skipped too when that would leave only a cursor at its end, which shows at the
    /// start of the next row. The selection on `headRow` is the newest.
    static func columnSelection(in text: NSString, rows: [DisplayRow], anchorColumn: Int,
                                headRow: Int, headColumn: Int, tabWidth: Int = 4) -> MultiCursorSelection? {
        let left = max(min(anchorColumn, headColumn), 0)
        let right = max(anchorColumn, headColumn, 0)
        var ranges: [NSRange] = []
        var newest: NSRange?
        for (index, row) in rows.enumerated() {
            let contents = text.substring(with: row.range)
            let width = DisplayColumns.column(ofUTF16Offset: contents.utf16.count, in: contents, tabWidth: tabWidth)
            guard width >= left else { continue }
            let start = DisplayColumns.offset(forColumn: left, in: contents, tabWidth: tabWidth)
            let stop = DisplayColumns.offset(forColumn: right, in: contents, tabWidth: tabWidth)
            if !row.endsLine, stop <= start, start == row.range.length { continue }
            let range = NSRange(location: row.range.location + start, length: max(stop - start, 0))
            ranges.append(range)
            if index == headRow { newest = range }
        }
        guard let fallback = ranges.last else { return nil }
        return MultiCursorSelection(ranges: ranges, newest: newest ?? fallback)
    }

    /// Esc: keeps only the newest selection.
    static func collapse(_ selection: MultiCursorSelection) -> MultiCursorSelection? {
        selection.ranges.count > 1 ? MultiCursorSelection(ranges: [selection.newest], newest: selection.newest,
                                                         visualCarets: selection.visualCarets) : nil
    }

    /// The word containing `offset`, or ending right before it.
    static func wordRange(at offset: Int, in text: NSString) -> NSRange? {
        var start = min(offset, text.length)
        var end = start
        while start > 0, isWordCharacter(text.character(at: start - 1)) { start -= 1 }
        while end < text.length, isWordCharacter(text.character(at: end)) { end += 1 }
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    /// Non-overlapping, case-sensitive occurrences of `query`.
    static func occurrences(of query: String, in text: NSString, wholeWord: Bool) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        var matches: [NSRange] = []
        var search = NSRange(location: 0, length: text.length)
        while search.length > 0 {
            let match = text.range(of: query, options: .literal, range: search)
            guard match.location != NSNotFound else { break }
            if !wholeWord || isWholeWord(match, in: text) { matches.append(match) }
            let next = wholeWord && !isWholeWord(match, in: text) ? match.location + 1 : NSMaxRange(match)
            search = NSRange(location: next, length: text.length - next)
        }
        return matches
    }

    private static func isWholeWord(_ range: NSRange, in text: NSString) -> Bool {
        (range.location == 0 || !isWordCharacter(text.character(at: range.location - 1)))
            && (NSMaxRange(range) == text.length || !isWordCharacter(text.character(at: NSMaxRange(range))))
    }

    private static func isWordCharacter(_ character: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(character) else { return true } // Surrogate halves belong to words.
        return scalar == "_" || CharacterSet.alphanumerics.contains(scalar)
    }

    static func contentsEnd(of line: NSRange, in text: NSString) -> Int {
        var end = NSMaxRange(line)
        while end > line.location, [0x0A, 0x0D].contains(text.character(at: end - 1)) { end -= 1 }
        return end
    }

    private static func endsWithNewline(_ line: NSRange, _ text: NSString) -> Bool {
        line.length > 0 && [0x0A, 0x0D].contains(text.character(at: NSMaxRange(line) - 1))
    }
}

/// The keys of the editor's text view, in one table (#481 N18).
enum EditorKeyTable {
    /// One key the text view's handler takes, as the table of every such key (`EditorKeyTable.aliases`) holds it.
    struct Row {
        enum Action: Equatable {
            /// The command of the same name, which the palette and the menus offer too.
            case command(EditorCommand)
            /// ⌘K, which waits for a second chord.
            case awaitsChord
            /// Escape with several cursors goes back to one.
            case collapse
        }

        let flags: NSEvent.ModifierFlags
        /// The key's character without modifiers, lowercased; nil when the row is by key code.
        let character: String?
        let keyCode: Int?
        let action: Action
        /// Taken only as the second chord after ⌘K.
        let afterPrefix: Bool

        init(_ flags: NSEvent.ModifierFlags, character: String? = nil, keyCode: Int? = nil, _ action: Action,
             afterPrefix: Bool = false) {
            self.flags = flags
            self.character = character
            self.keyCode = keyCode
            self.action = action
            self.afterPrefix = afterPrefix
        }

        func matches(flags pressed: NSEvent.ModifierFlags, character typed: String, code: Int) -> Bool {
            guard flags == pressed else { return false }
            if let character, character != typed { return false }
            if let keyCode, keyCode != code { return false }
            return true
        }
    }

    /// **Every** key the handler takes, including the ones that are only an alias of a command's key (the Emacs
    /// ⌃⌘P, ⌃⌘D, ⌘F2) and the two that are no command (⌘K, Escape). The handler reads this table and nothing
    /// else, so a key cannot be added without the clash test (`EditorKeyClashTests`) seeing it.
    static let aliases: [Row] = [
        Row(.command, character: "d", .command(.selectNextOccurrence)),
        // ⌃⌘D is Look Up in macOS, which takes it first unless that shortcut is off: ⌃⌘G is the command's own key.
        Row([.command, .control], character: "g", .command(.selectPreviousOccurrence)),
        Row([.command, .control], character: "d", .command(.selectPreviousOccurrence)),
        Row(.command, character: "k", .awaitsChord),
        Row([.command, .shift], character: "l", .command(.selectAllOccurrences)),
        Row(.command, keyCode: kVK_F2, .command(.selectAllOccurrences)),
        Row([.command, .option], keyCode: kVK_UpArrow, .command(.addCursorAbove)),
        Row([.command, .control], character: "p", .command(.addCursorAbove)),
        Row([.command, .option], keyCode: kVK_DownArrow, .command(.addCursorBelow)),
        // ⌃⌘N is New Untitled File: the handler runs before the menu, so an alias of Add Cursor Below here took it from the app.
        Row(.command, character: "u", .command(.undoSelection)),
        Row([.command, .shift], character: "u", .command(.redoSelection)),
        Row([], keyCode: kVK_Escape, .collapse),
        // After ⌘K: skip this occurrence and take the next or the previous.
        Row(.command, character: "d", .command(.selectNextOccurrence), afterPrefix: true),
        Row([.command, .control], character: "g", .command(.selectPreviousOccurrence), afterPrefix: true),
        Row([.command, .control], character: "d", .command(.selectPreviousOccurrence), afterPrefix: true)
    ]
}

/// Runs the multi-cursor shortcuts and Option-drag column selection while the document editor
/// has focus, keeps track of the newest selection, which the editor itself does not order, and
/// of the selection changes ⌘U goes back through and ⇧⌘U forward again.
final class EditorMultiCursorCoordinator: TextViewCoordinator {
    /// What changed the selections, for ⌘U: a cursor command, navigation keys (arrows, Home,
    /// End, Page Up and Down, with or without modifiers, and the Emacs-style ⌃F, ⌃B, ⌃N, ⌃P,
    /// ⌃A, ⌃E and ⌃V; a run of them is one step), the mouse (a click, or a click and its drag,
    /// as one step), or anything else, such as ⌘A, find or a reveal (each a step of its own).
    enum SelectionChange: Equatable { case command, keys, mouse, other }

    /// How many selection changes ⌘U can go back through, and ⇧⌘U forward again.
    static let historyLimit = 100
    /// How many ranges each of the two histories keeps across its steps, the selections before
    /// and after each, so that a few ⇧⌘L over tens of thousands of matches do not keep millions
    /// of them; the oldest steps go first, but the latest is always kept. Internal for tests.
    var historyRangeLimit = 100_000

    private weak var controller: TextViewController?
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    /// The selections last seen, sorted, and the newest of them.
    private var ranges: [NSRange] = []
    private var visualCarets: [Int: TextSelectionManager.TextSelection.VisualCaret] = [:]
    private var newest: NSRange?
    /// The text a ⌘D or ⇧⌘L run started from a cursor selected, matched as a whole word.
    private var wordwiseQuery: String?
    /// Where ⌥⌘↑/↓ add cursors: between two x positions in the editor's layout (`end` nil for a
    /// cursor), which follow how it draws tabs and characters from fallback fonts that are not a
    /// whole number of cells wide; or, with line wrapping on, where a line's x positions depend on
    /// the row it wraps to, a display column and width.
    enum CursorGoal: Equatable {
        case x(start: CGFloat, end: CGFloat?)
        case columns(start: Int, width: Int)
    }

    /// The goal ⌥⌘↑/↓ keep while adding cursors, whether lines wrapped, and the selection they
    /// left. A press that follows any other change starts over from the selection it adds to.
    /// Readable for tests.
    private(set) var addCursorGoal: (goal: CursorGoal, layout: GoalLayout, after: [NSRange])?

    /// What x positions depend on besides the text: a run of ⌥⌘↑/↓ ends when any of it changes
    /// between presses, as when the code font size or line wrapping does.
    struct GoalLayout: Equatable {
        var wraps: Bool
        var font: NSFont?
        var tabWidth: Int
        var left: CGFloat
    }

    private var goalLayout: GoalLayout {
        let layout = controller?.textView.layoutManager
        return GoalLayout(wraps: layout?.wrapLines ?? false, font: controller?.font, tabWidth: tabWidth,
                          left: layout?.edgeInsets.left ?? 0)
    }
    /// Selections before each change, for ⌘U, with the ranges the change left.
    private struct SelectionState: Equatable {
        var ranges: [NSRange]
        var visualCarets: [Int: TextSelectionManager.TextSelection.VisualCaret]
        init(_ selection: MultiCursorSelection) {
            ranges = selection.ranges
            visualCarets = selection.visualCarets
        }
    }
    private var history: [(before: MultiCursorSelection, after: SelectionState, change: SelectionChange)] = []
    /// Steps ⌘U went back through, latest last, for ⇧⌘U: the ranges ⌘U left and the selections
    /// it left them for. Any newly recorded change clears it.
    private var redoHistory: [(before: SelectionState, after: MultiCursorSelection, change: SelectionChange)] = []
    /// ⌘U or ⇧⌘U moved through the history last, so the next change starts a step of its own
    /// rather than extending the step they returned to.
    private var steppedThroughHistory = false
    /// An edit happened in this turn of the run loop, which the next key or click in the
    /// editor's window also ends. The selection changes that come with it (the editor moving the
    /// cursors past the typed text, marked text, closing brackets) are not steps.
    private var isEditing = false
    private var editGeneration = 0
    /// The text storage the history belongs to; the editor swaps it when the document's text is
    /// replaced from outside, which does not report an edit.
    private var textStorageID: ObjectIdentifier?
    /// The mouse-down that began the last mouse gesture in the editor's window, and the one whose
    /// changes were last recorded, so that a click and its drag are one step but a later drag is not.
    private var mouseDown: TimeInterval?
    private var recordedMouseDown: TimeInterval?
    /// ⌘K was pressed and the next key may complete ⌘K ⌘D, ⌘K ⌃⌘G or ⌘K ⌃⌘D.
    private var awaitsChord = false
    /// An Option-drag: the offset and display column it started at, and whether it has left them.
    /// With line wrapping on, `row` is where the display row it started on starts.
    private var columnDrag: (anchor: Int, column: Int, row: Int, x: CGFloat, started: Bool)?
    /// Repeats the last drag event of an Option-drag while the mouse is held still, so that the
    /// block keeps growing as the editor scrolls under a mouse past its edge, or as it is scrolled.
    private var columnDragTimer: Timer?
    private var columnDragEvent: NSEvent?
    /// The coordinator is setting the selections itself and records them on its own.
    private var isApplying = false
    /// The coordinator is making an Option-click, which starts a mouse step its drag continues.
    private var isOptionClicking = false
    /// The event behind a selection change, which tells clicks and arrows from edits. Internal
    /// for tests, which have no real events.
    var currentEvent: () -> NSEvent? = { NSApp.currentEvent }
    /// The key event the key monitor last let through to the editor, until the end of the turn
    /// of the run loop that dispatches it. `NSApp.currentEvent` is still the last event handled
    /// long after it, so a change made in code later counts as made by a key only while that key
    /// is being handled.
    private var dispatchingKey: NSEvent?
    /// The same for mouse events in the editor's window. Between drag events the editor's
    /// autoscroll timer (`TextView.mouseDragTimer`) extends the selection with the last drag as
    /// the current event, which still counts as the drag; a change made in code after a click,
    /// with its mouse-up still the current event, does not count as the click.
    private var dispatchingMouse: NSEvent?
    /// The mouse went down on the text view and has not come up since, so a drag that is still
    /// the current event belongs to the editor's own drag rather than one elsewhere, such as a
    /// file dragged in the explorer, whose drop may leave its last drag the current event.
    private var holdsMouseInTextView = false
    /// Whether the left mouse button is down now. The monitor can miss the mouse-up, which a
    /// drag session (text dragged out of the editor) takes, so the flag above is not enough on
    /// its own. Internal for tests, which have no real mouse.
    var isMouseButtonDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }

    func prepareCoordinator(controller: TextViewController) {
        if self.controller !== controller {
            // A new editor, as when the document is reloaded or its Markdown mode changes: the
            // view keeps this coordinator, but the old selections and history mean nothing in it.
            endColumnDrag()
            ranges = []
            visualCarets = [:]
            newest = nil
            history.removeAll()
            redoHistory.removeAll()
            addCursorGoal = nil
            wordwiseQuery = nil
            isEditing = false
        }
        self.controller = controller
        textStorageID = ObjectIdentifier(controller.textView.textStorage)
        track(controller.textView.selectionManager.textSelections.map(\.range))
        keyMonitor = keyMonitor ?? NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
        mouseMonitor = mouseMonitor ?? NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            self?.handleMouse(event) == true ? nil : event
        }
    }

    func textViewDidChangeSelection(controller: TextViewController, newPositions: [CursorPosition]) {
        track(newPositions.map(\.range))
    }

    func textViewDidChangeText(controller: TextViewController) {
        history.removeAll()
        redoHistory.removeAll()
        addCursorGoal = nil
        // Called once per range an edit replaces, so once for each of many cursors: only the
        // first schedules the end of the turn.
        guard !isEditing else { return }
        isEditing = true
        editGeneration += 1
        let generation = editGeneration
        DispatchQueue.main.async { [weak self] in
            if self?.editGeneration == generation { self?.isEditing = false }
        }
    }

    func destroy() {
        // An editor being released no longer reads as `controller`, so one that is set belongs
        // to a newer editor, which SwiftUI made before releasing this one; it keeps the monitors.
        guard controller == nil else { return }
        endColumnDrag()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        keyMonitor = nil
        mouseMonitor = nil
        controller = nil
    }

    /// Puts a cursor on each range, e.g. every find match, and focuses the editor.
    func select(_ ranges: [NSRange], newest: NSRange?) {
        guard let textView = controller?.textView, !ranges.isEmpty else { return }
        textView.window?.makeFirstResponder(textView)
        set(ranges, newest: newest)
    }

    /// Selects a match the find bar stepped to and scrolls to it, as a ⌘U step of its own, and
    /// leaves the keyboard where it is. The editor does not report a selection set while it
    /// lacks the keyboard, as with Return or ⌘G in the find bar, so `syncSelection` would only
    /// see where a run of them ended. Returns false when there is no editor to select in.
    @discardableResult
    func reveal(_ range: NSRange) -> Bool {
        guard let textView = controller?.textView, NSMaxRange(range) <= textView.textStorage.length else { return false }
        set([range], newest: range)
        return true
    }

    private func set(_ ranges: [NSRange], newest: NSRange?) {
        guard let first = ranges.first else { return }
        syncSelection()
        let selection = MultiCursorSelection(ranges: ranges,
                                             newest: newest.flatMap { ranges.contains($0) ? $0 : nil } ?? first)
        record(selection.ranges, change: .other, continues: false)
        apply(selection)
    }

    /// The newest selection, which the find bar steps from; nil without an editor.
    var newestSelection: NSRange? {
        guard controller?.textView != nil else { return nil }
        syncSelection()
        return newest ?? ranges.last
    }

    /// Records a selection the editor took without reporting it, which it does while it does not
    /// have the keyboard: a reveal, or a selection set from outside the editor. Called before
    /// anything that reads or changes the selections, and by the document view after a reveal.
    func syncSelection() {
        guard let textView = controller?.textView else { return }
        let actual = textView.selectionManager.textSelections.map(\.range).sorted { $0.location < $1.location }
        guard actual != ranges || actualVisualCarets != visualCarets else { return }
        track(actual, change: (.other, false))
    }

    // MARK: Keys

    /// Runs the shortcut in `event`, returning whether it was used. Internal for tests.
    ///
    /// ⌃⌘D only arrives while macOS's Look Up shortcut is turned off: the system takes it first,
    /// so ⌃⌘G, which Zed's JetBrains keymap gives the same command, adds the previous occurrence too.
    func handle(_ event: NSEvent) -> Bool {
        guard let textView = controller?.textView, textView.isEditable, let window = textView.window,
              event.window === window || event.windowNumber == window.windowNumber,
              window.firstResponder === textView else {
            awaitsChord = false
            return false
        }
        // A new key ends the turn of any edit before it.
        isEditing = false
        dispatchingKey = event
        DispatchQueue.main.async { [weak self] in
            if self?.dispatchingKey === event { self?.dispatchingKey = nil }
        }
        syncSelection()
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let code = Int(event.keyCode)
        if awaitsChord {
            awaitsChord = false
            guard let row = EditorKeyTable.aliases.first(where: { $0.afterPrefix && $0.matches(flags: flags, character: key, code: code) }),
                  case .command(let command) = row.action else { return false }
            // ⌘K then the key: skip this occurrence and take the next or the previous, the command's own way.
            return perform(command, replacingNewest: true)
        }
        guard let row = EditorKeyTable.aliases.first(where: { !$0.afterPrefix && $0.matches(flags: flags, character: key, code: code) }) else {
            return false
        }
        switch row.action {
        case .command(let command):
            // What the command says: Undo and Redo Selection say whether there was a selection to step to. A row does nothing
            // else and swallows nothing, so a future row cannot behave differently from its command.
            return perform(command)
        case .awaitsChord:
            awaitsChord = true
        case .collapse:
            guard ranges.count > 1 else { return false }
            run { selection, _ in MultiCursor.collapse(selection) }
        }
        return true
    }

    // MARK: Mouse

    /// Option-click adds a cursor, or removes the selection under it, as the editor does; dragging
    /// on from there to another column or line selects that block of columns instead
    /// (`MultiCursor.columnSelection`), over display rows when lines wrap. The coordinator takes
    /// the whole gesture from the editor, whose own drag handling would replace the block with
    /// one range. Internal for tests.
    func handleMouse(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseDown || event.type == .leftMouseUp { holdsMouseInTextView = false }
        guard let textView = controller?.textView, let window = textView.window,
              event.window === window || event.windowNumber == window.windowNumber else {
            endColumnDrag()
            return false
        }
        dispatchingMouse = event
        DispatchQueue.main.async { [weak self] in
            if self?.dispatchingMouse === event { self?.dispatchingMouse = nil }
        }
        let point = textView.convert(event.locationInWindow, from: nil)
        let text = textView.textStorage.string as NSString
        switch event.type {
        case .leftMouseDown:
            holdsMouseInTextView = isOverTextView(event, textView)
            endColumnDrag()
            isEditing = false
            syncSelection()
            mouseDown = event.timestamp
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard flags == .option, event.clickCount == 1, textView.isEditable, isOverTextView(event, textView),
                  let offset = textView.layoutManager.textOffsetAtPoint(point) else { return false }
            // The window does not see the click, so it would not become key on its own.
            if !window.isKeyWindow { window.makeKey() }
            if window.firstResponder !== textView { window.makeFirstResponder(textView) }
            if textView.layoutManager.wrapLines, let position = wrappedPosition(at: point, in: text) {
                columnDrag = (offset, position.column, position.row.range.location, point.x, false)
            } else {
                columnDrag = (offset, displayColumn(at: point, offset: offset, in: text),
                              text.lineRange(for: NSRange(location: offset, length: 0)).location, point.x, false)
            }
            optionClick(at: offset)
            return true
        case .leftMouseDragged:
            guard columnDrag != nil else { return false }
            columnDragEvent = event
            dragColumns(to: event)
            textView.autoscroll(with: event)
            // Like the editor's own drag: mouse events stop while the mouse is held still past the
            // edge, but the selection should go on growing as the view scrolls.
            columnDragTimer = columnDragTimer ?? Timer.scheduledTimer(withTimeInterval: 0.022, repeats: true) {
                [weak self] _ in
                guard let self, let event = self.columnDragEvent, let textView = self.controller?.textView else { return }
                textView.autoscroll(with: event)
                self.dragColumns(to: event)
            }
            return true
        case .leftMouseUp:
            guard columnDrag != nil else { return false }
            endColumnDrag()
            return true
        default:
            return false
        }
    }

    /// Selects the block from where the Option-drag started to the mouse in `event`.
    private func dragColumns(to event: NSEvent) {
        guard var drag = columnDrag, let textView = controller?.textView else { return }
        let point = textView.convert(event.locationInWindow, from: nil)
        let text = textView.textStorage.string as NSString
        let block: MultiCursorSelection?
        guard let head = wrappedPosition(at: point, in: text) else { return }
        let headRow = head.row.range.location
        let rows = displayRows(from: min(drag.row, headRow), to: max(drag.row, headRow), in: text)
        let visual = visualColumnSelection(rows: rows, anchorX: drag.x, headX: point.x,
                                           headRow: headRow, in: text)
        if visual.hasRightToLeftText {
            if !drag.started {
                guard abs(point.x - drag.x) > 0.01 || headRow != drag.row else { return }
                drag.started = true
                columnDrag = drag
            }
            block = visual.selection
        } else if textView.layoutManager.wrapLines {
            if !drag.started {
                guard head.column != drag.column || head.row.range.location != drag.row else { return }
                drag.started = true
                columnDrag = drag
            }
            block = MultiCursor.columnSelection(in: text, rows: rows, anchorColumn: drag.column,
                                                headRow: headRow < drag.row ? 0 : rows.count - 1,
                                                headColumn: head.column, tabWidth: tabWidth)
        } else {
            let offset = textView.layoutManager.textOffsetAtPoint(point) ?? (point.y < 0 ? 0 : text.length)
            let column = displayColumn(at: point, offset: offset, in: text)
            let sameLine = text.lineRange(for: NSRange(location: offset, length: 0))
                == text.lineRange(for: NSRange(location: drag.anchor, length: 0))
            if !drag.started {
                guard column != drag.column || !sameLine else { return }
                drag.started = true
                columnDrag = drag
            }
            block = MultiCursor.columnSelection(in: text, anchor: drag.anchor, anchorColumn: drag.column,
                                                head: offset, headColumn: column, tabWidth: tabWidth)
        }
        guard let block, block != currentSelection else { return }
        record(block.ranges, visualCarets: block.visualCarets,
               change: .mouse, continues: mouseDown != nil && recordedMouseDown == mouseDown)
        recordedMouseDown = mouseDown
        apply(block)
    }

    /// A rectangle over bidi text may cover several disjoint logical ranges on each row. Every row in that
    /// block uses the same screen x positions, including its LTR rows. Ordinary LTR blocks keep their existing
    /// display-column behavior. Core Text's paired caret edges preserve bidi affinity and grapheme boundaries.
    private func visualColumnSelection(rows: [MultiCursor.DisplayRow], anchorX: CGFloat, headX: CGFloat,
                                       headRow: Int, in text: NSString)
        -> (hasRightToLeftText: Bool, selection: MultiCursorSelection?) {
        guard let layout = controller?.textView.layoutManager else { return (false, nil) }
        let shaped = rows.compactMap { row -> (MultiCursor.DisplayRow, Int, LineFragment?)? in
            guard let line = layout.textLineForOffset(row.range.location) else { return nil }
            let fragment = line.data.lineFragments.getLine(atOffset: row.range.location - line.range.location)?.data
            return (row, line.range.location, fragment)
        }
        guard shaped.contains(where: { $0.2?.hasRightToLeftText == true }) else { return (false, nil) }
        let left = min(anchorX, headX) - layout.edgeInsets.left
        let right = max(anchorX, headX) - layout.edgeInsets.left
        let head = headX - layout.edgeInsets.left
        var ranges: [NSRange] = []
        var visualCarets: [Int: TextSelectionManager.TextSelection.VisualCaret] = [:]
        var newest: NSRange?
        for (row, lineOffset, fragment) in shaped {
            if row.range.isEmpty {
                if left <= 0, row.endsLine {
                    ranges.append(row.range)
                    if row.range.location == headRow { newest = row.range }
                }
                continue
            }
            guard let fragment else { continue }
            let clusters = fragment.visualClusters(in: text, lineOffset: lineOffset).filter {
                $0.range.location + lineOffset < NSMaxRange(row.range) && $0.maxX > $0.minX
            }
            guard let maxX = clusters.map(\.maxX).max(), left <= maxX + 0.01 else { continue }
            let selected = clusters.filter {
                let middle = ($0.minX + $0.maxX) / 2
                return middle >= left && middle < right
            }
            var rowRanges: [NSRange] = []
            for cluster in selected.sorted(by: { $0.range.location < $1.range.location }) {
                let range = NSRange(location: lineOffset + cluster.range.location, length: cluster.range.length)
                if let last = rowRanges.last, range.location <= NSMaxRange(last) {
                    rowRanges[rowRanges.count - 1] = NSUnionRange(last, range)
                } else {
                    rowRanges.append(range)
                }
            }
            if rowRanges.isEmpty {
                // Both edges rounded to one caret, or a vertical block: keep a cursor at a whole-cluster edge.
                let carets = clusters.flatMap { cluster in
                    [(x: cluster.leadingX, offset: lineOffset + cluster.range.location,
                      marker: TextSelectionManager.TextSelection.VisualCaret(
                        anchorOffset: lineOffset + cluster.range.location, edge: .leading)),
                     (x: cluster.trailingX, offset: lineOffset + NSMaxRange(cluster.range),
                      marker: TextSelectionManager.TextSelection.VisualCaret(
                        anchorOffset: lineOffset + NSMaxRange(cluster.range) - 1, edge: .trailing))]
                }
                if let caret = carets.min(by: { abs($0.x - head) < abs($1.x - head) }) {
                    rowRanges = [NSRange(location: caret.offset, length: 0)]
                    visualCarets[caret.offset] = caret.marker
                }
            }
            ranges += rowRanges
            if row.range.location == headRow {
                // The newest logical piece is the one closest to the mouse's visual edge, in either direction.
                if let cluster = selected.min(by: {
                    abs(($0.minX + $0.maxX) / 2 - head) < abs(($1.minX + $1.maxX) / 2 - head)
                }) {
                    newest = rowRanges.first { NSLocationInRange(lineOffset + cluster.range.location, $0) }
                } else {
                    newest = rowRanges.last
                }
            }
        }
        guard let fallback = ranges.last else { return (true, nil) }
        return (true, MultiCursorSelection(ranges: ranges, newest: newest ?? fallback, visualCarets: visualCarets))
    }

    private func endColumnDrag() {
        columnDragTimer?.invalidate()
        columnDragTimer = nil
        columnDragEvent = nil
        columnDrag = nil
    }

    private func isOverTextView(_ event: NSEvent, _ textView: NSView) -> Bool {
        guard let contentView = textView.window?.contentView else { return false }
        let point = contentView.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let hit = contentView.hitTest(point) else { return false }
        return hit === textView || hit.isDescendant(of: textView)
    }

    /// The display column under `point`, at the character boundary `offset` the editor found
    /// there, plus the columns past the end of a short line.
    private func displayColumn(at point: NSPoint, offset: Int, in text: NSString) -> Int {
        let column = DisplayColumns.column(of: offset, in: text, tabWidth: tabWidth)
        let line = text.lineRange(for: NSRange(location: offset, length: 0))
        guard let controller, let layout = controller.textView.layoutManager,
              offset == MultiCursor.contentsEnd(of: line, in: text) else { return column }
        guard let endX = layout.rectForOffset(offset)?.minX
                ?? (offset > line.location ? layout.rectForOffset(offset - 1)?.maxX : nil) else { return column }
        return column + columnsPast(endX, to: point.x)
    }

    /// Whole character widths from `endX` to `x`, for the mouse past the end of a row.
    private func columnsPast(_ endX: CGFloat, to x: CGFloat) -> Int {
        guard let controller else { return 0 }
        let charWidth = (" " as NSString).size(withAttributes: [.font: controller.font]).width
        guard charWidth > 0, x > endX else { return 0 }
        return Int(((x - endX) / charWidth).rounded())
    }

    /// With line wrapping on, the display row under `point` (the first or last when the point is
    /// above or below the text), its top, and the display column under `point` counted from the
    /// row's start, plus the columns past its end.
    private func wrappedPosition(at point: NSPoint, in text: NSString) -> (row: MultiCursor.DisplayRow, column: Int)? {
        guard let layout = controller?.textView.layoutManager else { return nil }
        let y = min(max(point.y, 0), max(layout.estimatedHeight() - 1, 0))
        guard let line = layout.textLineForPosition(y) ?? layout.textLineForIndex(layout.lineCount - 1) else {
            return nil
        }
        let rows = displayRows(of: line, in: text)
        guard let under = rows.last(where: { $0.y <= y }) ?? rows.first else { return nil }
        let row = under.row
        let contents = text.substring(with: row.range)
        let found = layout.textOffsetAtPoint(NSPoint(x: point.x, y: under.y + 1)) ?? row.range.location
        let offset = min(max(found, row.range.location), NSMaxRange(row.range))
        var column = DisplayColumns.column(ofUTF16Offset: offset - row.range.location, in: contents,
                                          tabWidth: tabWidth)
        if offset == NSMaxRange(row.range) {
            let endX = offset > row.range.location
                ? layout.rectForOffset(offset - 1)?.maxX : layout.rectForOffset(row.range.location)?.minX
            if let endX { column += columnsPast(endX, to: point.x) }
        }
        return (row, column)
    }

    /// The display rows that start from offset `top` to offset `bottom`, in order. Rows are
    /// told apart by where they start rather than by their place on screen, which moves as
    /// lines scrolled into view are laid out.
    private func displayRows(from top: Int, to bottom: Int, in text: NSString) -> [MultiCursor.DisplayRow] {
        guard let layout = controller?.textView.layoutManager,
              let first = layout.textLineForOffset(top)?.index,
              let last = layout.textLineForOffset(bottom)?.index else { return [] }
        var rows: [MultiCursor.DisplayRow] = []
        for index in first...max(first, last) {
            guard let line = layout.textLineForIndex(index) else { break }
            rows += displayRows(of: line, in: text).map(\.row).filter {
                $0.range.location >= top && $0.range.location <= bottom
            }
        }
        return rows
    }

    /// The rows a line takes on screen, with their tops, laying it out first if it is not yet.
    private func displayRows(of line: TextLineStorage<TextLine>.TextLinePosition,
                             in text: NSString) -> [(row: MultiCursor.DisplayRow, y: CGFloat)] {
        let contentsEnd = MultiCursor.contentsEnd(of: line.range, in: text)
        let whole = (row: MultiCursor.DisplayRow(range: NSRange(location: line.range.location,
                                                                length: contentsEnd - line.range.location),
                                                 endsLine: true), y: line.yPos)
        guard let layout = controller?.textView.layoutManager else { return [whole] }
        if line.data.lineFragments.isEmpty { _ = layout.rectForOffset(line.range.location) }
        var rows: [(row: MultiCursor.DisplayRow, y: CGFloat)] = []
        for fragment in line.data.lineFragments {
            let start = line.range.location + fragment.range.location
            let end = start + fragment.range.length
            // A row holding nothing but the line break belongs to the row before it.
            if start >= contentsEnd, !rows.isEmpty {
                rows[rows.count - 1].row.endsLine = true
                continue
            }
            let range = NSRange(location: start, length: max(min(end, contentsEnd) - start, 0))
            rows.append((MultiCursor.DisplayRow(range: range, endsLine: end >= NSMaxRange(line.range)),
                         line.yPos + fragment.yPos))
        }
        return rows.isEmpty ? [whole] : rows
    }

    /// The editor's Option-click, which `track` records as a click.
    private func optionClick(at offset: Int) {
        guard let textView = controller?.textView else { return }
        isOptionClicking = true
        defer { isOptionClicking = false }
        textView.unmarkText()
        let selections = textView.selectionManager.textSelections.map(\.range)
        if selections.count > 1, let hit = selections.firstIndex(where: {
            $0.length == 0 ? $0.location == offset : NSLocationInRange(offset, $0)
        }) {
            textView.selectionManager.setSelectedRanges(selections.indices.filter { $0 != hit }.map { selections[$0] })
        } else {
            textView.selectionManager.addSelectedRange(NSRange(location: offset, length: 0))
        }
        textView.needsDisplay = true
    }

    // MARK: Commands

    /// Runs a cursor command, from its key or the command palette, giving the editor the keyboard.
    /// Returns false when there is nothing to do, such as no selection to undo.
    @discardableResult
    func perform(_ command: EditorCommand, replacingNewest: Bool = false) -> Bool {
        guard let textView = controller?.textView, textView.isEditable else { return false }
        if textView.window?.firstResponder !== textView { textView.window?.makeFirstResponder(textView) }
        syncSelection()
        switch command {
        case .selectNextOccurrence:
            run { self.selectOccurrence($0, text: $1, backward: false, replaceNewest: replacingNewest) }
        case .selectPreviousOccurrence:
            run { self.selectOccurrence($0, text: $1, backward: true, replaceNewest: replacingNewest) }
        case .selectAllOccurrences:
            run { selection, text in
                let result = MultiCursor.selectAll(selection, in: text, wordwise: self.isWordwise(selection, text))
                if selection.newest.length == 0, let result { self.wordwiseQuery = text.substring(with: result.newest) }
                return result
            }
        case .addCursorAbove:
            run { self.addCursor($0, text: $1, above: true) }
        case .addCursorBelow:
            run { self.addCursor($0, text: $1, above: false) }
        case .undoSelection:
            return undoSelection()
        case .redoSelection:
            return redoSelection()
        case .toggleLineComment:
            toggleLineComment()
        case .indentLines:
            controller?.handleIndent()
        case .outdentLines:
            controller?.handleIndent(inwards: true)
        case .save, .find, .findAndReplace, .findNext, .findPrevious, .goToLine, .showChange, .revertChange, .reviewFile,
             .reviewChange, .goBack, .goForward, .toggleOutline, .toggleBlame:
            return false
        }
        return true
    }

    /// The marks Toggle Line Comment writes for the syntax shown: its line comment, else its range comment, else none.
    var lineCommentMarks: EditorLineComment.Marks?

    /// Every selection's lines, decided once (`EditorLineComment`), in one undo group. The selections are the text view's own
    /// (`selectionManager.textSelections`), which are never behind the text as the `cursorPositions` binding can be.
    private func toggleLineComment() {
        guard let textView = controller?.textView, let marks = lineCommentMarks else { return }
        let edits = EditorLineComment.toggle(textView.selectionManager.textSelections.map(\.range),
                                             in: textView.textStorage.string as NSString, marks: marks)
        guard !edits.isEmpty else { return }
        textView.undoManager?.beginUndoGrouping()
        for edit in edits { textView.replaceCharacters(in: edit.range, with: edit.string) }
        textView.undoManager?.endUndoGrouping()
    }

    private func selectOccurrence(_ selection: MultiCursorSelection, text: NSString, backward: Bool,
                                  replaceNewest: Bool) -> MultiCursorSelection? {
        let wordwise = isWordwise(selection, text)
        let result = backward
            ? MultiCursor.selectPrevious(selection, in: text, wordwise: wordwise, replaceNewest: replaceNewest)
            : MultiCursor.selectNext(selection, in: text, wordwise: wordwise, replaceNewest: replaceNewest)
        if selection.newest.length == 0, let result { wordwiseQuery = text.substring(with: result.newest) }
        return result
    }

    /// Keeps the first press's goal and width while each press adds to what the last one left,
    /// so a part clamped to a short line does not narrow the lines after it. A run also ends when
    /// the layout the goal was measured in changes (`GoalLayout`).
    private func addCursor(_ selection: MultiCursorSelection, text: NSString, above: Bool) -> MultiCursorSelection? {
        guard let base = above ? selection.ranges.first : selection.ranges.last else { return nil }
        let layout = goalLayout
        let goal = addCursorGoal.flatMap { $0.after == selection.ranges && $0.layout == layout ? $0.goal : nil }
            ?? cursorGoal(for: base, in: text)
        let result: MultiCursorSelection?
        switch goal {
        case .columns(let column, let width):
            result = MultiCursor.addCursor(selection, in: text, above: above, goalColumn: column, width: width,
                                           tabWidth: tabWidth)
        case .x(let start, let end):
            let lineEnd = asciiLineEnd()
            result = MultiCursor.addCursor(selection, in: text, above: above) { line in
                // A selection skips lines that end before it; plain ASCII lines are measured
                // without laying them out, so a run past many short lines stays cheap.
                if end != nil, let x = lineEnd(line, text), x <= start + 0.5 { return nil }
                return self.span(from: start, to: end, on: line, in: text)
            }
        }
        guard let result else { return nil }
        addCursorGoal = (goal, layout, result.ranges)
        return result
    }

    /// The goal of a run of ⌥⌘↑/↓ that starts from `base`: its x positions, or its display
    /// columns with line wrapping on or no layout to measure.
    func cursorGoal(for base: NSRange, in text: NSString) -> CursorGoal {
        let width = MultiCursor.displayWidth(of: base, in: text, tabWidth: tabWidth)
        if let layout = controller?.textView.layoutManager, !layout.wrapLines,
           let start = layout.rectForOffset(base.location)?.minX {
            if width == 0 { return .x(start: start, end: nil) }
            if let end = layout.rectForOffset(NSMaxRange(base))?.minX, end > start { return .x(start: start, end: end) }
        }
        return .columns(start: DisplayColumns.column(of: base.location, in: text, tabWidth: tabWidth), width: width)
    }

    /// The offsets a line's contents (`line`, without its break) take between x positions
    /// `start` and `end` (a cursor at `start` when `end` is nil), laying the line out first if it
    /// is not yet: the character boundaries nearest to them, clamped to the line. When both are
    /// nearest to one boundary inside the line, a single character spans the goal, and the one
    /// under its middle is selected. Nil when a selection finds the line too short.
    private func span(from start: CGFloat, to end: CGFloat?, on line: NSRange,
                      in text: NSString) -> (start: Int, end: Int)? {
        // The empty last line has no layout of its own to measure.
        guard line.length > 0 else { return end == nil ? (line.location, line.location) : nil }
        guard let layout = controller?.textView.layoutManager,
              let row = layout.rectForOffset(line.location) else { return nil }
        func offset(atX x: CGFloat) -> Int? {
            layout.textOffsetAtPoint(NSPoint(x: x, y: row.minY + 1)).map { min(max($0, line.location), NSMaxRange(line)) }
        }
        guard let first = offset(atX: start) else { return nil }
        guard let end else { return (first, first) }
        guard let last = offset(atX: end) else { return nil }
        if last > first { return (first, last) }
        guard first < NSMaxRange(line), let boundary = layout.rectForOffset(first)?.minX else { return nil }
        let under = boundary > (start + end) / 2 && first > line.location ? first - 1 : first
        let character = text.rangeOfComposedCharacterSequence(at: under)
        return (character.location, NSMaxRange(character))
    }

    /// Where a line made only of printable ASCII and tabs ends in the editor's layout, without
    /// laying it out: with a fixed-pitch font, no letter spacing and tab stops every `tabWidth`
    /// spaces, its width is its display columns times a space's. Nil for any other line or font.
    private func asciiLineEnd() -> (NSRange, NSString) -> CGFloat? {
        guard let controller, controller.font.isFixedPitch, controller.textView.kern == 0 else { return { _, _ in nil } }
        let space = (" " as NSString).size(withAttributes: [.font: controller.font]).width
        let left = controller.textView.layoutManager.edgeInsets.left
        let tabWidth = tabWidth
        return { line, text in
            for index in line.location..<NSMaxRange(line) {
                let unit = text.character(at: index)
                guard unit == 0x09 || (unit >= 0x20 && unit < 0x7F) else { return nil }
            }
            let columns = DisplayColumns.column(ofUTF16Offset: line.length, in: text.substring(with: line),
                                                tabWidth: tabWidth)
            return left + CGFloat(columns) * space
        }
    }

    private var tabWidth: Int { max(controller?.tabWidth ?? 4, 1) }

    /// Whether the newest selection is still the word a ⌘D run started from a cursor selected.
    private func isWordwise(_ selection: MultiCursorSelection, _ text: NSString) -> Bool {
        selection.newest.length > 0 && wordwiseQuery == text.substring(with: selection.newest)
    }

    // MARK: Selection history

    /// ⌘U: returns to the selections before the last change, while they are unchanged since.
    private func undoSelection() -> Bool {
        guard let last = history.last, last.after == SelectionState(currentSelection) else {
            history.removeAll()
            return false
        }
        history.removeLast()
        redoHistory.append((SelectionState(last.before), currentSelection, last.change))
        trim(&redoHistory) { $0.before.ranges.count + $0.after.ranges.count }
        steppedThroughHistory = true
        apply(last.before)
        return true
    }

    /// ⇧⌘U: goes forward again through a change ⌘U went back from, while the selections are
    /// still the ones ⌘U left.
    private func redoSelection() -> Bool {
        guard let next = redoHistory.last, next.before == SelectionState(currentSelection) else {
            redoHistory.removeAll()
            return false
        }
        redoHistory.removeLast()
        history.append((currentSelection, SelectionState(next.after), next.change))
        trimHistory()
        steppedThroughHistory = true
        apply(next.after)
        return true
    }

    private var currentSelection: MultiCursorSelection {
        MultiCursorSelection(ranges: ranges, newest: newest ?? ranges.last ?? NSRange(location: 0, length: 0),
                             visualCarets: visualCarets)
    }

    private var actualVisualCarets: [Int: TextSelectionManager.TextSelection.VisualCaret] {
        var result: [Int: TextSelectionManager.TextSelection.VisualCaret] = [:]
        for selection in controller?.textView.selectionManager.textSelections ?? [] {
            if selection.range.isEmpty, let caret = selection.visualCaret {
                result[selection.range.location] = caret
            }
        }
        return result
    }

    /// Records a change from the current selections to `after`, which ends what ⇧⌘U could go
    /// forward through. With `continues`, a change of the same kind right after the last one
    /// extends that step instead of adding one, and a step that ends where it began is dropped.
    private func record(_ after: [NSRange],
                        visualCarets afterCarets: [Int: TextSelectionManager.TextSelection.VisualCaret] = [:],
                        change: SelectionChange, continues: Bool) {
        let state = SelectionState(MultiCursorSelection(ranges: after,
                                                       newest: after.last ?? NSRange(location: 0, length: 0),
                                                       visualCarets: afterCarets))
        let current = SelectionState(currentSelection)
        guard state != current else { return }
        redoHistory.removeAll()
        defer { steppedThroughHistory = false }
        if continues, !steppedThroughHistory, let last = history.last, last.change == change, last.after == current {
            if SelectionState(last.before) == state {
                history.removeLast()
            } else {
                history[history.count - 1].after = state
                trimHistory()
            }
            return
        }
        history.append((currentSelection, state, change))
        trimHistory()
    }

    private func trimHistory() {
        trim(&history) { $0.before.ranges.count + $0.after.ranges.count }
    }

    /// Drops the oldest steps past `historyLimit`, then while the steps hold more than
    /// `historyRangeLimit` ranges in all, keeping the latest step whatever its size.
    private func trim<Step>(_ steps: inout [Step], ranges: (Step) -> Int) {
        if steps.count > Self.historyLimit { steps.removeFirst(steps.count - Self.historyLimit) }
        var total = steps.reduce(0) { $0 + ranges($1) }
        var dropped = 0
        while total > historyRangeLimit, dropped < steps.count - 1 {
            total -= ranges(steps[dropped])
            dropped += 1
        }
        steps.removeFirst(dropped)
    }

    /// The kind of change the current event makes, and whether it continues the last step: more
    /// navigation keys, or more of the click (and its drag) that started the step. Changes with
    /// no event of the editor behind them, such as a find match or a reveal, are steps of their
    /// own.
    private func userChange() -> (change: SelectionChange, continues: Bool) {
        if isOptionClicking {
            recordedMouseDown = mouseDown
            return (.mouse, false)
        }
        guard let event = currentEvent() else { return (.other, false) }
        switch event.type {
        case .keyDown:
            // Only while the key is being handled: a change made in code after it is a step of
            // its own, not part of the key's run.
            guard event === dispatchingKey else { return (.other, false) }
            return Self.isNavigationKey(event) ? (.keys, true) : (.other, false)
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp:
            guard event === dispatchingMouse || event.type == .leftMouseDragged && holdsMouseInTextView && isMouseButtonDown()
            else { return (.other, false) }
            if event.type == .leftMouseDown { mouseDown = event.timestamp }
            // A drag continues its click's step only when that click was recorded: a click that
            // left the selections alone must not join its drag to an earlier click.
            let continues = mouseDown != nil && recordedMouseDown == mouseDown
            recordedMouseDown = mouseDown
            return (.mouse, continues)
        default:
            return (.other, false)
        }
    }

    /// Arrows, Home, End, Page Up and Page Down, which move or extend the selections, and the
    /// Emacs-style keys that do the same: ⌃F, ⌃B, ⌃N, ⌃P, ⌃A, ⌃E and ⌃V, with or without ⇧.
    static func isNavigationKey(_ event: NSEvent) -> Bool {
        if [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown]
            .contains(Int(event.keyCode)) { return true }
        guard event.modifierFlags.intersection([.command, .option, .control]) == .control,
              let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        return ["f", "b", "n", "p", "a", "e", "v"].contains(key)
    }

    private func run(_ command: (MultiCursorSelection, NSString) -> MultiCursorSelection?) {
        guard let textView = controller?.textView else { return }
        let current = currentSelection
        guard let result = command(current, textView.textStorage.string as NSString), result != current else { return }
        record(result.ranges, visualCarets: result.visualCarets, change: .command, continues: false)
        apply(result)
    }

    private func apply(_ selection: MultiCursorSelection) {
        guard let textView = controller?.textView else { return }
        newest = selection.newest
        ranges = selection.ranges
        visualCarets = selection.visualCarets
        isApplying = true
        textView.selectionManager.setSelectedRanges(selection.ranges, visualCarets: selection.visualCarets)
        isApplying = false
        textView.needsDisplay = true
        EditorScrolling.settle(on: {
            guard let newest = textView.selectionManager.textSelections.first(where: { $0.range == selection.newest })
            else { return nil }
            return textView.selectionManager.caretRect(for: newest)
        }) { rect in
            textView.scrollCaretToVisible(rect, verticalPadding: rect.height)
        }
    }

    /// Follows the selections as the editor changes them, keeping `newest` on the same cursor
    /// across edits and on the cursor an Option-click adds, and records every change that is not
    /// part of an edit for ⌘U, as `change` says or as the current event tells.
    private func track(_ new: [NSRange], change: (change: SelectionChange, continues: Bool)? = nil) {
        let sorted = new.sorted { $0.location < $1.location }
        let carets = actualVisualCarets
        let storageID = controller.map { ObjectIdentifier($0.textView.textStorage) }
        if storageID != textStorageID {
            // New text from outside: the old selections mean nothing in it.
            textStorageID = storageID
            history.removeAll()
            redoHistory.removeAll()
        } else if !isApplying, !isEditing, (sorted != ranges || carets != visualCarets), !ranges.isEmpty {
            let user = change ?? userChange()
            record(sorted, visualCarets: carets, change: user.change, continues: user.continues)
        }
        defer {
            ranges = sorted
            visualCarets = carets
        }
        if let newest, sorted.contains(newest) { return }
        if sorted.count == ranges.count, let index = newest.flatMap({ ranges.firstIndex(of: $0) }) {
            newest = sorted[index]
        } else if sorted.count == ranges.count + 1, let added = sorted.first(where: { !ranges.contains($0) }) {
            newest = added
        } else {
            newest = sorted.last
        }
    }
}

/// Scrolling an editor lays out the lines that come into view. With line wrapping on they grow
/// taller than estimated and move what was scrolled to.
enum EditorScrolling {
    /// Scrolls with `scroll` to the rect `rect` gives, again while that moves, at most 20 times.
    static func settle(on rect: () -> CGRect?, scroll: (CGRect) -> Void) {
        var target: CGRect?
        for _ in 0..<20 {
            guard let next = rect(), next != target else { return }
            target = next
            scroll(next)
        }
    }
}
