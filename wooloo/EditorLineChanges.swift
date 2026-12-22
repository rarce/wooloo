import AppKit
import SwiftUI
import CodeEditTextView
import CodeEditSourceEditor

/// The Git change bars beside the editor's line numbers. As in VS Code and Zed, the text being
/// edited is diffed against the index, so the bars show unsaved and unstaged changes as you type;
/// changes that are already staged (index differs from HEAD) are drawn as outlines, like Zed.
enum EditorLineChanges {
    /// Above this many inserted plus removed lines, the changed middle of the file is marked as
    /// one hunk instead of searching for the smallest edit, which costs O(D²) memory.
    static let maximumEditDistance = 1_000

    /// Changes of `text` for its Git bases, sorted by line. Nothing when the index has no version
    /// of the file (untracked, ignored, or outside a repository).
    static func changes(text: String, head: String?, index: String?) -> [GutterView.LineChange] {
        analyse(text: text, head: head, index: index).changes
    }

    /// The gutter's bars and the editor's hunks of `text` for its Git bases, from one pair of diffs (the text
    /// against the index, and against HEAD when HEAD differs from the index).
    ///
    /// - `changes`: every changed line, once. A HEAD hunk that no unstaged hunk touches is entirely staged and is
    ///   drawn as an outline; one that an unstaged hunk touches is drawn as unstaged, shaped by the HEAD hunk;
    ///   an unstaged hunk with no HEAD hunk (a staged change reverted in the editor) is drawn as it is.
    /// - `hunks`: every hunk of the index diff (base `.index`) and the HEAD hunks that no unstaged hunk touches
    ///   (base `.head`), sorted by line. Where they touch, only the unstaged hunk is kept, so the lines of a
    ///   staged hunk that overlaps it only in part are in `changes` but not in `hunks`.
    static func analyse(text: String, head: String?, index: String?)
        -> (changes: [GutterView.LineChange], hunks: [EditorHunk]) {
        guard let index else { return ([], []) }
        let unstaged = spans(from: index, to: text, base: .index)
        guard head != index else { return (unstaged.map { bar($0, isStaged: false) }, unstaged) }
        // Hunks against HEAD that no unstaged hunk touches are entirely staged.
        let all = spans(from: head ?? "", to: text, base: .head)
        var changes = all.map { hunk in bar(hunk, isStaged: !unstaged.contains { $0.touches(hunk) }) }
        // Unstaged hunks with no HEAD hunk, e.g. a staged change reverted in the editor.
        changes += unstaged.filter { hunk in !all.contains { $0.touches(hunk) } }.map { bar($0, isStaged: false) }
        changes.sort { $0.line < $1.line }
        let stagedOnly = all.filter { hunk in !unstaged.contains { $0.touches(hunk) } }
        return (changes, (unstaged + stagedOnly).sorted { $0.newLine < $1.newLine })
    }

    private static func bar(_ hunk: EditorHunk, isStaged: Bool) -> GutterView.LineChange {
        .init(line: hunk.newLine, count: hunk.newCount,
              kind: hunk.isDeletion ? .deleted : (hunk.isAddition ? .added : .modified), isStaged: isStaged)
    }

    /// Line hunks turning `base` into `text`, positioned in `text`'s lines.
    static func hunks(from base: String, to text: String) -> [GutterView.LineChange] {
        spans(from: base, to: text, base: .index).map { bar($0, isStaged: false) }
    }

    /// The same hunks, and with them what the rings of a change on disk need (#481 N10): each hunk's identity.
    static func unseenAnalysis(from base: String, to text: String) -> (hunks: [GutterView.LineChange], marks: [EditorUnseenHunk]) {
        let found = spans(from: base, to: text, base: .index)
        let extents = found.map { EditorUnseenSpan(newLine: $0.newLine, newCount: $0.newCount, oldLine: $0.oldLine, oldCount: $0.oldCount) }
        let marks = EditorUnseenMarks.hunks(of: extents, old: lines(of: base).map(String.init), new: lines(of: text).map(String.init))
        return (found.map { bar($0, isStaged: false) }, marks)
    }

    /// The lines of `text`, split at LF only (a "\r", a U+2028 or any other separator stays in its line). Splitting the
    /// `String` would not do: Swift reads "\r\n" as one `Character` that is not "\n", so a CRLF file would be one line.
    static func lines(of text: String) -> [Substring] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { Substring($0) }
    }

    /// The same hunks with both sides, tagged with the base they were made against.
    static func spans(from base: String, to text: String, base tag: EditorHunk.Base) -> [EditorHunk] {
        let old = lines(of: base)
        let new = lines(of: text)
        let edits = lineEdits(from: old, to: new)
        let (prefix, removed, inserted) = (edits.prefix, edits.removed, edits.inserted)
        var result: [EditorHunk] = []
        var i = 0, j = 0
        while i < removed.count || j < inserted.count {
            let (oldStart, start) = (i, j)
            var removedCount = 0, insertedCount = 0
            while (i < removed.count && removed[i]) || (j < inserted.count && inserted[j]) {
                if i < removed.count && removed[i] { i += 1; removedCount += 1 } else { j += 1; insertedCount += 1 }
            }
            if removedCount == 0 && insertedCount == 0 {
                i += 1; j += 1
                continue
            }
            result.append(EditorHunk(newLine: prefix + start, newCount: insertedCount,
                                     oldLine: prefix + oldStart, oldCount: removedCount, base: tag))
        }
        return result
    }

    /// Matches the unchanged prefix and suffix, then finds additions and removals in the middle.
    /// When the middle exceeds the diff budget, its lines are left unmatched.
    static func lineEdits(from old: [Substring], to new: [Substring])
        -> (prefix: Int, suffix: Int, removed: [Bool], inserted: [Bool], isExact: Bool) {
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, suffix < new.count - prefix,
              old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let oldMiddle = old[prefix..<(old.count - suffix)]
        let newMiddle = new[prefix..<(new.count - suffix)]

        // Compare numbered lines instead of strings.
        var numbers: [Substring: Int32] = [:]
        let number = { (line: Substring) -> Int32 in
            if let value = numbers[line] { return value }
            let value = Int32(numbers.count)
            numbers[line] = value
            return value
        }
        let a = oldMiddle.map(number), b = newMiddle.map(number)
        var removed = [Bool](repeating: true, count: a.count)
        var inserted = [Bool](repeating: true, count: b.count)
        let isExact = a.isEmpty || b.isEmpty
            || shortestEdit(a, b, maximumCost: maximumEditDistance, removed: &removed, inserted: &inserted)
        return (prefix, suffix, removed, inserted, isExact)
    }

    /// Myers' O(ND) diff. Clears `removed` and `inserted` for the lines it keeps, and returns false
    /// (keeping nothing) when more than `maximumCost` lines differ.
    private static func shortestEdit(_ a: [Int32], _ b: [Int32], maximumCost: Int,
                                     removed: inout [Bool], inserted: inout [Bool]) -> Bool {
        let n = a.count, m = b.count
        let limit = min(n + m, maximumCost)
        let offset = limit + 1
        var v = [Int](repeating: 0, count: 2 * limit + 3)
        // trace[d] holds v[k] for k in -d-1...d+1 before step d.
        var trace: [[Int]] = []
        var found: Int?
        search: for d in 0...limit {
            trace.append(Array(v[(offset - d - 1)...(offset + d + 1)]))
            for k in stride(from: -d, through: d, by: 2) {
                var x = k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1])
                    ? v[offset + k + 1] : v[offset + k - 1] + 1
                var y = x - k
                while x < n, y < m, a[x] == b[y] { x += 1; y += 1 }
                v[offset + k] = x
                if x >= n && y >= m { found = d; break search }
            }
        }
        guard let cost = found else { return false }

        var x = n, y = m
        for d in stride(from: cost, to: 0, by: -1) {
            let previous = trace[d]
            let at = { (k: Int) in previous[k + d + 1] }
            let k = x - y
            let down = k == -d || (k != d && at(k - 1) < at(k + 1))
            let previousK = down ? k + 1 : k - 1
            let previousX = at(previousK), previousY = previousX - previousK
            while x > previousX && y > previousY {
                x -= 1; y -= 1
                removed[x] = false; inserted[y] = false
            }
            if down { inserted[previousY] = true } else { removed[previousX] = true }
            x = previousX; y = previousY
        }
        while x > 0 && y > 0 {
            x -= 1; y -= 1
            removed[x] = false; inserted[y] = false
        }
        return true
    }
}

/// Keeps the editor's gutter change bars current: the diff runs off the main thread shortly after
/// typing pauses, and again when the Git bases are reloaded.
///
/// What it finds is published: `changes` (the gutter's bars) and `hunks` (with their base, `EditorHunk`), only
/// when they differ from the last ones, then `onChange` runs. The editor view holds it in `@State`, not as an
/// observed object, so a publication does not redraw the whole editor; a view that shows something from it
/// observes it itself (`@ObservedObject`), as `EditorStatusBar` does.
final class EditorLineChangeCoordinator: TextViewCoordinator, ObservableObject {
    @Published private(set) var changes: [GutterView.LineChange] = []
    @Published private(set) var hunks: [EditorHunk] = []
    /// Whether Git has a version of the file in its index, once its bases were read (#445).
    @Published private(set) var tracking: EditorGitTracking = .unknown
    /// Runs on the main queue after `changes` or `hunks` took a new value. It has one owner, the editor view, which uses
    /// it to tell the menu that availability changed; a feature that reacts to the text uses its own hook.
    var onChange: (() -> Void)?
    /// Runs on the main queue with the text this coordinator is about to diff, once typing paused (#449): others that
    /// need the buffer's text take it from here instead of copying it again. It has one owner (`EditorNoteModel`,
    /// through the editor), so assign it only from there.
    var onText: ((String) -> Void)?

    private weak var controller: TextViewController?
    /// The texts the changes are against; nil until they are read.
    private(set) var bases: (head: String?, index: String?)?
    private var colors: (added: NSColor, modified: NSColor, deleted: NSColor)?
    private var pending: DispatchWorkItem?
    /// Incremented whenever the text or the bases change; a result is for the generation it was computed in (#446).
    private(set) var generation = 0
    private var publishedGeneration = -1
    weak var overview: EditorGitOverviewView? {
        didSet { refreshOverview() }
    }

    private func refreshOverview() {
        overview?.textView = controller?.textView
        overview?.changes = controller?.gutterView?.lineChanges ?? []
        if let colors { overview?.colors = colors }
    }
    /// Shared with `EditorLineChanges.unseenHunks` (#444): one queue for the diffs of the editor.
    static let queue = DispatchQueue(label: "dev.wooloo.line-changes", qos: .userInitiated)

    func prepareCoordinator(controller: TextViewController) {
        self.controller = controller
        // CodeEdit calls this before loadView creates the gutter. Restore cached colors
        // on the next main-queue turn, after the editor has finished loading.
        update(after: 0)
    }

    func textViewDidChangeText(controller: TextViewController) {
        update(after: 0.2)
    }

    func destroy() {
        pending?.cancel()
        generation += 1
        controller = nil
        refreshOverview()
    }

    func setBases(head: String?, index: String?) {
        bases = (head, index)
        let known: EditorGitTracking = index == nil ? .untracked : .tracked
        if tracking != known {
            tracking = known
            onChange?()
        }
        update(after: 0)
    }

    func setColors(added: NSColor, modified: NSColor, deleted: NSColor) {
        colors = (added, modified, deleted)
        controller?.gutterView?.lineChangeColors = (added, modified, deleted)
        refreshOverview()
    }

    /// Publishes what the diff found when it is not what was last published, and then calls `onChange`.
    private func publish(changes newChanges: [GutterView.LineChange], hunks newHunks: [EditorHunk]) {
        guard Self.differs(changes, newChanges, hunks, newHunks) else { return }
        changes = newChanges
        hunks = newHunks
        onChange?()
    }

    /// Whether a diff's result is news.
    static func differs(_ changes: [GutterView.LineChange], _ next: [GutterView.LineChange],
                        _ hunks: [EditorHunk], _ nextHunks: [EditorHunk]) -> Bool {
        changes != next || hunks != nextHunks
    }

    /// The hunks of the buffer as it is now, with the text they are for, for the peek (#446). The published hunks when they
    /// were computed for the current generation (no diff); else a diff on this coordinator's queue, called back on the main
    /// queue only if the text and the bases did not change meanwhile; otherwise the result is dropped and nothing is called
    /// (there is no retry: the person opens the change again).
    func currentHunks(_ completion: @escaping (_ hunks: [EditorHunk], _ text: String) -> Void) {
        guard let controller, let bases else { return }
        let text = controller.textView.string
        if publishedGeneration == generation { return completion(hunks, text) }
        let generation = generation
        Self.queue.async {
            let hunks = EditorLineChanges.analyse(text: text, head: bases.head, index: bases.index).hunks
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation else { return }
                completion(hunks, text)
            }
        }
    }

    private func update(after delay: TimeInterval) {
        pending?.cancel()
        generation += 1
        let generation = generation
        // Reading the text copies it, so wait until typing pauses.
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.generation == generation, let controller = self.controller else { return }
            if let colors { controller.gutterView?.lineChangeColors = colors }
            refreshOverview()
            guard let bases else { return }
            let text = controller.textView.string
            onText?(text)
            Self.queue.async {
                let (changes, hunks) = EditorLineChanges.analyse(text: text, head: bases.head, index: bases.index)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == generation else { return }
                    self.controller?.gutterView?.lineChanges = changes
                    self.refreshOverview()
                    self.publish(changes: changes, hunks: hunks)
                    // Current even when nothing changed, so a peek can use the hunks without a diff.
                    self.publishedGeneration = generation
                }
            }
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}

/// Watches a local Git directory the way VS Code and Zed watch `.git/index`. Git writes the index
/// and HEAD to a lock file and renames it into place, so the directory is watched rather than the
/// files, whose descriptors would keep pointing at the replaced inode.
final class GitDirectoryWatcher {
    private let source: DispatchSourceFileSystemObject
    private var pending: DispatchWorkItem?

    /// `onChange` runs on the main queue once a burst of writes settles.
    init?(directory: String, onChange: @escaping () -> Void) {
        let descriptor = open(directory, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            pending?.cancel()
            let item = DispatchWorkItem(block: onChange)
            pending = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
    }

    deinit {
        pending?.cancel()
        source.cancel()
    }
}

extension EditorChangeStop {
    init(_ change: GutterView.LineChange) {
        switch change.kind {
        case .added: self.init(line: change.line, count: change.count, kind: .added)
        case .modified: self.init(line: change.line, count: change.count, kind: .modified)
        case .deleted: self.init(line: change.line, count: 0, kind: .deleted)
        }
    }

    /// The gutter's changes as the keyboard walks them, in the order of the walk.
    static func stops(from changes: [GutterView.LineChange], lineCount: Int) -> [EditorChangeStop] {
        EditorChangeWalk.normalized(changes.map(EditorChangeStop.init), lineCount: lineCount)
    }
}

/// A separate rail leaves the native scroller usable with both overlay and legacy scrollbars.
struct EditorGitOverview: NSViewRepresentable {
    let coordinator: EditorLineChangeCoordinator
    /// Opens the review at a change, by its 1-based line and the scope it is in; nil while no review can open.
    var onReview: ((Int, ReviewScope) -> Void)?
    /// Opens the peek at a change of the ruler (#446): with the focus for a VoiceOver press, without it for a click.
    var onPeek: ((GutterView.LineChange, _ takesFocus: Bool) -> Void)?

    func makeNSView(context: Context) -> EditorGitOverviewView {
        let view = EditorGitOverviewView()
        view.onReview = onReview
        view.onPeek = onPeek
        coordinator.overview = view
        return view
    }

    func updateNSView(_ view: EditorGitOverviewView, context: Context) {
        view.onReview = onReview
        view.onPeek = onPeek
        coordinator.overview = view
    }
}

/// Whole-document Git markers. Uses the line tree's current heights without forcing offscreen
/// layout; wrapped lines refine the mapping as the editor lays them out.
final class EditorGitOverviewView: NSView {
    weak var textView: TextView? {
        didSet {
            guard textView !== oldValue else { return }
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers.removeAll()
            if let textView, let scrollView = textView.enclosingScrollView {
                for (name, object) in [
                    (NSView.frameDidChangeNotification, textView as NSView),
                    (NSView.boundsDidChangeNotification, scrollView.contentView as NSView),
                    (NSView.frameDidChangeNotification, scrollView.contentView as NSView)
                ] {
                    observers.append(NotificationCenter.default.addObserver(forName: name, object: object,
                        queue: .main) { [weak self] _ in self?.needsDisplay = true })
                }
            }
            needsDisplay = true
        }
    }
    var changes: [GutterView.LineChange] = [] {
        didSet {
            needsDisplay = true
            if changes != oldValue { NSAccessibility.post(element: self, notification: .valueChanged) }
        }
    }
    var colors: (added: NSColor, modified: NSColor, deleted: NSColor)
        = (.systemGreen, .systemYellow, .systemRed) { didSet { needsDisplay = true } }
    private var observers: [NSObjectProtocol] = []
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Git changes — click a marker to reveal the change, ⌥-click to review it"
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Git changes in document")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Accessibility (#445)

    private var lineCount: Int { textView?.layoutManager?.lineCount ?? 0 }

    override func accessibilityValue() -> Any? {
        EditorChangeWalk.rulerValue(stops: EditorChangeStop.stops(from: changes, lineCount: lineCount), lineCount: lineCount)
    }

    /// One button for each marker, made when asked so they follow the ruler's changes and layout.
    override func accessibilityChildren() -> [Any]? {
        let total = lineCount
        let stops = EditorChangeStop.stops(from: changes, lineCount: total)
        return markers().compactMap { marker -> EditorChangeMarkerElement? in
            let change = marker.change
            // A change that shares its first line with another was folded into it: it has no button of its own.
            guard let index = stops.firstIndex(of: EditorChangeStop(change)) else { return nil }
            let element = EditorChangeMarkerElement()
            element.setAccessibilityParent(self)
            element.setAccessibilityFrame(window?.convertToScreen(convert(marker.rect, to: nil)) ?? .zero)
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel(EditorChangeWalk.announcement(index: index, of: stops.count, stop: stops[index], lineCount: total))
            element.onPress = { [weak self] in self?.revealMarker(marker, peeking: true) }
            return element
        }
    }

    /// Minimum height keeps single-line changes and deletions visible, including at EOF.
    static func markerRect(top: CGFloat, bottom: CGFloat, documentHeight: CGFloat,
                           bounds: CGRect) -> CGRect {
        guard documentHeight > 0, bounds.height > 0 else { return .zero }
        let height = min(bounds.height, max(3, (bottom - top) / documentHeight * bounds.height))
        let y = min(max(0, top / documentHeight * bounds.height), bounds.height - height)
        return CGRect(x: bounds.minX + 2, y: bounds.minY + y, width: max(0, bounds.width - 4), height: height)
    }

    func markers() -> [(change: GutterView.LineChange, rect: CGRect)] {
        guard let textView, let layout = textView.layoutManager, layout.lineCount > 0 else { return [] }
        let height = max(layout.estimatedHeight(), textView.enclosingScrollView?.contentSize.height ?? 0)
        return changes.compactMap { change in
            let firstIndex = min(max(change.line, 0), layout.lineCount - 1)
            let lastIndex = min(firstIndex + max(change.count - 1, 0), layout.lineCount - 1)
            guard let first = layout.textLineForIndex(firstIndex),
                  let last = layout.textLineForIndex(lastIndex) else { return nil }
            let top = change.line >= layout.lineCount ? last.yPos + last.height : first.yPos
            let bottom = change.kind == .deleted ? top : last.yPos + last.height
            return (change, Self.markerRect(top: top, bottom: bottom, documentHeight: height, bounds: bounds))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for (change, rect) in markers() {
            let color: NSColor
            switch change.kind {
            case .added: color = colors.added
            case .modified: color = colors.modified
            case .deleted: color = colors.deleted
            }
            color.setFill()
            color.setStroke()
            if change.isStaged {
                let path = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
                path.lineWidth = 1
                path.stroke()
            } else {
                rect.fill()
            }
        }
    }

    /// Opens the review at a change (⌥-click or the menu); a plain click reveals the marker and opens its peek.
    var onReview: ((Int, ReviewScope) -> Void)?
    /// Opens the peek at a change, once it is scrolled into view (#446).
    var onPeek: ((GutterView.LineChange, _ takesFocus: Bool) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.option), let onReview, let marker = marker(at: point) {
            onReview(marker.change.line + 1, marker.change.isStaged ? .staged : .unstaged)
            return
        }
        revealMarker(at: point)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard onReview != nil, let marker = marker(at: convert(event.locationInWindow, from: nil)) else { return nil }
        let menu = NSMenu()
        let item = NSMenuItem(title: "Review This Change", action: #selector(reviewChange(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = marker.change
        menu.addItem(item)
        return menu
    }

    @objc private func reviewChange(_ item: NSMenuItem) {
        if let change = item.representedObject as? GutterView.LineChange { onReview?(change.line + 1, change.isStaged ? .staged : .unstaged) }
    }

    private func marker(at point: CGPoint) -> (change: GutterView.LineChange, rect: CGRect)? {
        markers().filter { $0.rect.insetBy(dx: -2, dy: -3).contains(point) }
            .min(by: { abs($0.rect.midY - point.y) < abs($1.rect.midY - point.y) })
    }

    func revealMarker(at point: CGPoint) {
        guard let marker = markers().filter({ $0.rect.insetBy(dx: -2, dy: -3).contains(point) })
            .min(by: { abs($0.rect.midY - point.y) < abs($1.rect.midY - point.y) }) else { return }
        revealMarker(marker, peeking: false)
    }

    /// Scrolls the marker's change to the middle of the editor, and opens its peek once it is there (#446): `peeking` says
    /// whether the peek takes the focus (a VoiceOver press) or not (a click); nil opens none.
    func revealMarker(_ marker: (change: GutterView.LineChange, rect: CGRect), peeking takesFocus: Bool? = nil) {
        guard let textView, let scrollView = textView.enclosingScrollView,
              let line = textView.layoutManager.textLineForIndex(
                min(max(marker.change.line, 0), textView.layoutManager.lineCount - 1)) else { return }
        let offset = marker.change.line >= textView.layoutManager.lineCount ? textView.length : line.range.location
        EditorScrolling.settle(on: { textView.layoutManager.rectForOffset(offset) }) { rect in
            let clip = scrollView.contentView
            let origin = CGPoint(x: clip.bounds.minX, y: rect.midY - clip.bounds.height / 2)
            clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: origin, size: clip.bounds.size)).origin)
            scrollView.reflectScrolledClipView(clip)
        }
        // On the next main turn, once the scroll has settled, so the peek is anchored to the rect the change has after it.
        if let takesFocus { DispatchQueue.main.async { [weak self] in self?.onPeek?(marker.change, takesFocus) } }
    }

    override func scrollWheel(with event: NSEvent) { textView?.scrollWheel(with: event) }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }
}

/// A marker of the changes ruler as VoiceOver sees it: a button that does what a click on the marker does.
final class EditorChangeMarkerElement: NSAccessibilityElement {
    var onPress: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }
}
