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
    private var views: [NSView] = []
    /// Where the cursor was when the tint was drawn: with Reduce Motion the tint stays until it moves from there. The
    /// selection a reload resets is made before the tint is drawn, so it does not end it.
    private var staysWhileCursorAt: [NSRange]?

    func prepareCoordinator(controller: TextViewController) { self.controller = controller }

    func textViewDidChangeText(controller: TextViewController) { clear() }

    func textViewDidChangeSelection(controller: TextViewController, newPositions: [CursorPosition]) {
        guard let place = staysWhileCursorAt, newPositions.map(\.range) != place else { return }
        fadeOut(duration: 0.2)
    }

    func destroy() {
        clear()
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
        guard let textView = controller?.textView, let layout = textView.layoutManager else { return }
        for hunk in hunks {
            guard hunk.line >= 0, hunk.line < layout.lineCount, let first = layout.textLineForIndex(hunk.line) else { continue }
            var frame: NSRect
            if hunk.kind == .deleted || hunk.count == 0 {
                // Lines removed above this one: a rule on its top edge.
                frame = NSRect(x: 0, y: first.yPos - 1, width: textView.bounds.width, height: 2)
            } else {
                let lastIndex = min(hunk.line + hunk.count - 1, layout.lineCount - 1)
                let last = layout.textLineForIndex(lastIndex) ?? first
                frame = NSRect(x: 0, y: first.yPos, width: textView.bounds.width, height: last.yPos + last.height - first.yPos)
            }
            let view = EditorTintLayer(frame: frame)
            view.wantsLayer = true
            view.layer?.backgroundColor = color.withAlphaComponent(hunk.kind == .deleted ? 0.5 : 0.18).cgColor
            textView.addSubview(view)
            views.append(view)
        }
        if reduceMotion {
            staysWhileCursorAt = controller?.cursorPositions.map(\.range) ?? []
        } else {
            fadeOut(duration: Self.fadeDuration)
        }
    }

    private func fadeOut(duration: TimeInterval) {
        let fading = views
        views = []
        staysWhileCursorAt = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            fading.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: { fading.forEach { $0.removeFromSuperview() } })
    }

    private func clear() {
        views.forEach { $0.removeFromSuperview() }
        views = []
        staysWhileCursorAt = nil
    }
}
