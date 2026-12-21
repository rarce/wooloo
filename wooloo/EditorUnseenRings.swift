import AppKit
import CodeEditSourceEditor
import CodeEditTextView

// The rings of an unseen change on disk in the gutter (#481 N10). The rules are `EditorUnseenMarks`.

/// Where a ring sits in the gutter: git's bars use x 0–3 and the deletion wedge reaches 6, note marks are at 7–19 and the
/// line numbers start at 20, so a 6 pt ring at x 10 ends at 16, clear of the bars and inside the note marks' column (a line
/// with a note mark has no ring). Kept here, where tests can pin it.
enum EditorUnseenRingGeometry {
    static let size: CGFloat = 6
    static let leading: CGFloat = 10
}

/// One ring. It is no control: it takes no click (`hitTest` is nil, so the margin's click, the change peek of #446, sees
/// the event as before) and is not an `EditorNoteMarkView`, which the margin's own click handling looks for.
final class EditorUnseenRingView: NSView {
    private(set) var ring: EditorUnseenRing

    init(ring: EditorUnseenRing) {
        self.ring = ring
        super.init(frame: NSRect(x: EditorUnseenRingGeometry.leading, y: 0, width: EditorUnseenRingGeometry.size,
                                 height: EditorUnseenRingGeometry.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ next: EditorUnseenRing) {
        guard next != ring else { return }
        ring = next
        refresh()
    }

    private func refresh() {
        setAccessibilityLabel(ring.label)
        needsDisplay = true
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75))
        path.lineWidth = 1.5
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}

/// Keeps the rings in the gutter: one view per ring at its line, moved again when the text is laid out or resized, as
/// the note marks are (#449).
final class EditorUnseenRingsCoordinator: NSObject, TextViewCoordinator {
    var rings: [EditorUnseenRing] = [] {
        didSet {
            guard rings != oldValue else { return }
            sync()
        }
    }

    private weak var controller: TextViewController?
    private var views: [EditorUnseenRingView] = []
    private var observers: [NSObjectProtocol] = []

    /// The views now in the gutter, for tests.
    var ringViews: [EditorUnseenRingView] { views }

    func prepareCoordinator(controller: TextViewController) {
        self.controller = controller
        // The text view joins its scroll view and the gutter is made after this returns.
        DispatchQueue.main.async { [weak self] in
            self?.observe()
            self?.sync()
        }
    }

    func textViewDidChangeText(controller: TextViewController) {
        DispatchQueue.main.async { [weak self] in self?.layout() }
    }

    func destroy() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        views.forEach { $0.removeFromSuperview() }
        views = []
        controller = nil
    }

    private func observe() {
        guard observers.isEmpty, let textView = controller?.textView else { return }
        var targets: [NSView] = [textView]
        if let clip = textView.enclosingScrollView?.contentView { targets.append(clip) }
        observers = targets.map { view in
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) {
                [weak self] _ in self?.layout()
            }
        }
        targets.forEach { $0.postsFrameChangedNotifications = true }
    }

    func sync() {
        guard let gutter = controller?.gutterView else {
            DispatchQueue.main.async { [weak self] in if self?.controller?.gutterView != nil { self?.sync() } }
            return
        }
        while views.count > rings.count { views.removeLast().removeFromSuperview() }
        for (index, ring) in rings.enumerated() {
            if index < views.count {
                views[index].update(ring)
            } else {
                let view = EditorUnseenRingView(ring: ring)
                gutter.addSubview(view)
                views.append(view)
            }
        }
        layout()
    }

    func layout() {
        guard let controller, let layoutManager = controller.textView?.layoutManager else { return }
        let font = controller.font
        let row = ceil(font.ascender - font.descender + font.leading) * controller.lineHeightMultiple
        for view in views {
            guard view.ring.line >= 1, view.ring.line <= layoutManager.lineCount,
                  let line = layoutManager.textLineForIndex(view.ring.line - 1) else {
                view.isHidden = true
                continue
            }
            let inset = max(0, (min(line.height, row) - EditorUnseenRingGeometry.size) / 2)
            view.frame = NSRect(x: EditorUnseenRingGeometry.leading, y: line.yPos + inset,
                                width: EditorUnseenRingGeometry.size, height: EditorUnseenRingGeometry.size)
            view.isHidden = false
        }
    }
}
