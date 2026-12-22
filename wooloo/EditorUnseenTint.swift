import AppKit
import CodeEditSourceEditor
import CodeEditTextView

/// A view that never takes a click: the tint lies over the text and the editor still gets every event.
private final class EditorTintLayer: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { true }
}

/// Tints the lines a file's unseen hunks cover, right after a reload (#444): one view per hunk over the text
/// view, in the accent colour at low alpha, fading in about 2 s and then removed. With Reduce Motion it stays
/// until the cursor moves. Typing clears it at once, since the hunks are lines of the saved text.
final class EditorUnseenTintCoordinator: NSObject, TextViewCoordinator {
    static let fadeDuration: TimeInterval = 2
    private weak var controller: TextViewController?
    /// A view per hunk, with the hunk it covers, so a reflow can place it again.
    private var views: [(view: NSView, hunk: GutterView.LineChange)] = []
    private var observers: [NSObjectProtocol] = []
    /// Where the cursor was when the tint was drawn: with Reduce Motion the tint stays until it moves from there. The
    /// selection a reload resets is made before the tint is drawn, so it does not end it.
    private var staysWhileCursorAt: [NSRange]?

    /// This editor's own window is the key window (not merely some window of the app).
    var isInKeyWindow: Bool { controller?.textView?.window?.isKeyWindow == true }

    func prepareCoordinator(controller: TextViewController) { self.controller = controller }

    func textViewDidChangeText(controller: TextViewController) { clear() }

    func textViewDidChangeSelection(controller: TextViewController, newPositions: [CursorPosition]) {
        guard let place = staysWhileCursorAt, newPositions.map(\.range) != place else { return }
        fadeOut(duration: 0.2)
    }

    func destroy() {
        clear()
        removeObservers()
        controller = nil
    }

    /// Tints `hunks` (0-based lines of the text shown). `reduceMotion` keeps the tint until the cursor moves.
    func tint(_ hunks: [GutterView.LineChange], color: NSColor, reduceMotion: Bool) {
        // The reload's new text takes a moment to be laid out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.show(hunks, color: color, reduceMotion: reduceMotion)
        }
    }

    private func show(_ hunks: [GutterView.LineChange], color: NSColor, reduceMotion: Bool) {
        clear()
        guard let textView = controller?.textView else { return }
        for hunk in hunks {
            let view = EditorTintLayer(frame: .zero)
            view.wantsLayer = true
            view.layer?.backgroundColor = color.withAlphaComponent(hunk.kind == .deleted ? 0.5 : 0.18).cgColor
            textView.addSubview(view)
            views.append((view, hunk))
        }
        observe(textView)
        layout()
        if reduceMotion {
            staysWhileCursorAt = controller?.cursorPositions.map(\.range) ?? []
        } else {
            fadeOut(duration: Self.fadeDuration)
        }
    }

    /// A resize or a change of wrap moves the lines under the tint: it follows the text view's frame, as the margin's
    /// marks do (#449).
    private func observe(_ textView: NSView) {
        guard observers.isEmpty else { return }
        textView.postsFrameChangedNotifications = true
        observers = [NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: textView,
                                                             queue: .main) { [weak self] _ in self?.layout() }]
    }

    private func removeObservers() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }

    /// Places each view over the lines of its hunk as the text is laid out now; one whose lines are gone is hidden.
    func layout() {
        guard let textView = controller?.textView, let lines = textView.layoutManager else { return }
        for (view, hunk) in views {
            guard hunk.line >= 0, hunk.line < lines.lineCount, let first = lines.textLineForIndex(hunk.line) else {
                view.isHidden = true
                continue
            }
            if hunk.kind == .deleted || hunk.count == 0 {
                // Lines removed above this one: a rule on its top edge.
                view.frame = NSRect(x: 0, y: first.yPos - 1, width: textView.bounds.width, height: 2)
            } else {
                let lastIndex = min(hunk.line + hunk.count - 1, lines.lineCount - 1)
                let last = lines.textLineForIndex(lastIndex) ?? first
                view.frame = NSRect(x: 0, y: first.yPos, width: textView.bounds.width, height: last.yPos + last.height - first.yPos)
            }
            view.isHidden = false
        }
    }

    private func fadeOut(duration: TimeInterval) {
        let fading = views.map(\.view)
        views = []
        removeObservers()
        staysWhileCursorAt = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            fading.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: { fading.forEach { $0.removeFromSuperview() } })
    }

    private func clear() {
        views.forEach { $0.view.removeFromSuperview() }
        views = []
        removeObservers()
        staysWhileCursorAt = nil
    }
}
