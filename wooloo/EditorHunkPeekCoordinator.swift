import AppKit
import SwiftUI
import CodeEditTextView
import CodeEditSourceEditor

/// The peek at a change (#446): the popover and the click on the gutter's change strip that opens it.
///
/// The click is an `NSClickGestureRecognizer` on the editor's gutter, so nothing in `Vendor/` changes. It begins only for a
/// click on a change in the leading strip (`EditorGutterHit`); the line numbers start 20 pt in and never hit. A note mark of the
/// margin notes (#449) is a subview of the gutter inside the strip: a click on one is the mark's, so the recognizer declines
/// before it asks what change is under it.
///
/// Any edit closes the popover, so what it shows is what the buffer has until it closes.
@MainActor
final class EditorHunkPeekCoordinator: NSObject, @preconcurrency TextViewCoordinator, NSGestureRecognizerDelegate, NSPopoverDelegate {
    private weak var controller: TextViewController?
    private weak var recognizerView: NSView?
    private var recognizer: NSClickGestureRecognizer?
    private var popover: NSPopover?
    private var pending: DispatchWorkItem?
    /// The popover was opened with the focus, so whoever closes it gives the keyboard back to the editor.
    private var restoresFocus = false

    /// The changes the gutter draws, to find what a click hit.
    var changes: () -> [GutterView.LineChange] = { [] }
    /// Whether the point (in the gutter) is on a note mark of #449, which takes the click. It is the mark view's own hit
    /// test by default, so a recogniser on the gutter never begins over a mark and the wiring cannot be forgotten.
    var isNoteMark: (_ point: CGPoint, _ gutter: NSView) -> Bool = { EditorNoteMarkView.isMark(at: $0, in: $1) }
    /// A click hit this change: open its peek (without the focus: the keyboard stays in the editor).
    var onClick: ((GutterView.LineChange) -> Void)?
    /// The peek closed: give the keyboard back to the editor when it had taken it.
    var onClose: (() -> Void)?
    /// The theme and type scale the popover draws with: a popover's content is its own window and does not inherit the
    /// editor's environment, so the editor tells it (#480 N9).
    var theme: WoolooTheme?
    var typography = WoolooTypography()

    var isShown: Bool { popover?.isShown == true }

    // MARK: TextViewCoordinator

    func prepareCoordinator(controller: TextViewController) {
        self.controller = controller
        // The gutter is made after this is called: install on the next main-queue turn, as the line-change coordinator does.
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.installRecognizer() }
        pending = item
        DispatchQueue.main.async(execute: item)
    }

    func textViewDidChangeText(controller: TextViewController) { close() }

    func destroy() {
        pending?.cancel()
        close()
        if let recognizer { recognizerView?.removeGestureRecognizer(recognizer) }
        recognizer = nil
        controller = nil
    }

    private func installRecognizer() {
        guard recognizer == nil, let gutter = controller?.gutterView else { return }
        let click = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
        click.numberOfClicksRequired = 1
        click.delegate = self
        // Whatever else the gutter does with a click still happens.
        click.delaysPrimaryMouseButtonEvents = false
        gutter.addGestureRecognizer(click)
        recognizer = click
        recognizerView = gutter
    }

    // MARK: The click

    /// The change a click at `point` of `gutter` opens, nil when the click is a note mark's or hits nothing.
    func change(at point: CGPoint, in gutter: NSView) -> GutterView.LineChange? {
        if isNoteMark(point, gutter) { return nil }
        guard let textView = controller?.textView else { return nil }
        return EditorGutterHit.change(at: point, in: changes(), textView: textView)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: NSGestureRecognizer) -> Bool {
        guard let gutter = gestureRecognizer.view else { return false }
        return change(at: gestureRecognizer.location(in: gutter), in: gutter) != nil
    }

    @objc private func clicked(_ recognizer: NSClickGestureRecognizer) {
        guard let gutter = recognizer.view, let change = change(at: recognizer.location(in: gutter), in: gutter) else { return }
        onClick?(change)
    }

    // MARK: The popover

    /// Shows `content` anchored to the hunk's rect over the change strip. With `takesFocus` the popover becomes key, so the
    /// keyboard is in it; Esc (or any edit) closes it and `onClose` gives the keyboard back.
    func show(_ content: EditorHunkPeekContent, at hunk: EditorHunk, takesFocus: Bool) {
        guard let textView = controller?.textView,
              let rect = EditorHunkGeometry.rect(of: hunk, in: textView) else { return }
        close()
        // Brings the change into view first; the popover opens after, so its own scroll cannot close it.
        if !textView.visibleRect.intersects(rect) { textView.scrollToVisible(rect.insetBy(dx: 0, dy: -80)) }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        var content = content
        content.close = { [weak self] in self?.close(restoringFocus: true) }
        let host = NSHostingController(rootView: EditorHunkPeekHost(content: content, theme: theme, typography: typography))
        popover.contentViewController = host
        let anchor = CGRect(x: 0, y: rect.minY, width: EditorGutterHit.stripWidth, height: max(rect.height, 12))
        popover.show(relativeTo: anchor, of: textView, preferredEdge: .maxX)
        self.popover = popover
        restoresFocus = takesFocus
        if takesFocus { host.view.window?.makeKey() }
    }

    func close(restoringFocus: Bool = false) {
        guard let popover else { return }
        self.popover = nil
        restoresFocus = false
        popover.delegate = nil
        popover.close()
        if restoringFocus { onClose?() }
    }

    /// AppKit closed it (Esc, a click outside): a peek that had the keyboard hands it back to the editor.
    func popoverDidClose(_ notification: Notification) {
        let restores = restoresFocus
        popover = nil
        restoresFocus = false
        if restores { onClose?() }
    }
}

/// The peek with the editor's theme and type scale, which a popover's own window does not inherit (#480 N9).
struct EditorHunkPeekHost: View {
    let content: EditorHunkPeekContent
    let theme: WoolooTheme?
    let typography: WoolooTypography

    var body: some View {
        if let theme {
            EditorHunkPeekView(content: content).environment(\.woolooTypography, typography).environment(\.woolooTheme, theme)
        } else {
            EditorHunkPeekView(content: content).environment(\.woolooTypography, typography)
        }
    }
}
