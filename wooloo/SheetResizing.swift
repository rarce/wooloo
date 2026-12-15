import AppKit
import SwiftUI

/// Provides a drag control for sheets that ignore native edge drags.
struct SheetResizeGrip: NSViewRepresentable {
    let tint: Color
    let minimumSize: CGSize

    func makeNSView(context: Context) -> SheetResizeGripView {
        let view = SheetResizeGripView()
        view.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)
        view.toolTip = "Drag to resize"
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: SheetResizeGripView, context: Context) {
        view.contentTintColor = NSColor(tint)
        view.minimumSize = minimumSize
    }
}

final class SheetResizeGripView: NSImageView {
    var minimumSize = CGSize.zero
    private var dragStart: (pointer: NSPoint, size: NSSize, maximum: NSSize)?

    override func resetCursorRects() {
        if #available(macOS 15.0, *) {
            addCursorRect(bounds, cursor: .frameResize(position: .bottomRight, directions: .all))
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        // From here the size is the person's: nothing sizes the sheet for them again.
        NotificationCenter.default.post(name: .sheetResizeGripDidDrag, object: window)
        let frame = window.frame
        var maximum = window.contentMaxSize
        if let visible = window.screen?.visibleFrame {
            // Leave the grip reachable above the Dock as the attached sheet grows down.
            let available = NSRect(x: 0, y: 0, width: visible.width, height: max(0, frame.maxY - visible.minY))
            let content = window.contentRect(forFrameRect: available).size
            maximum = NSSize(width: min(maximum.width, content.width), height: min(maximum.height, content.height))
        }
        dragStart = (window.convertPoint(toScreen: event.locationInWindow),
                     window.contentRect(forFrameRect: frame).size, maximum)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let dragStart else { return }
        let pointer = window.convertPoint(toScreen: event.locationInWindow)
        let width = dragStart.size.width + pointer.x - dragStart.pointer.x
        let height = dragStart.size.height + dragStart.pointer.y - pointer.y
        let size = NSSize(width: max(minimumSize.width, min(dragStart.maximum.width, width)),
                          height: max(minimumSize.height, min(dragStart.maximum.height, height)))
        window.setContentSize(size)
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
    }
}

extension Notification.Name {
    /// Posted, with the sheet's window as its object, when the person takes hold of the resize grip.
    static let sheetResizeGripDidDrag = Notification.Name("dev.wooloo.sheetResizeGripDidDrag")
}

/// SwiftUI can leave a sheet's window at a fixed size; this lets it be dragged larger, and keeps
/// it no smaller than its content as the text size changes. With `initialSize` the window is also
/// grown to it when the sheet appears, whatever SwiftUI made of the content's ideal size.
struct ResizableSheet: NSViewRepresentable {
    let minimumSize: CGSize
    var initialSize: CGSize?

    func makeNSView(context: Context) -> ResizableSheetView { ResizableSheetView() }

    func updateNSView(_ view: ResizableSheetView, context: Context) {
        view.initialSize = initialSize
        view.minimumSize = minimumSize
    }
}

/// Sizes the window of the sheet it is the background of. SwiftUI sizes a sheet's window when it presents
/// it and may do so after this view has a window, so what is set at once may not stay: the minimum and the
/// opening size are set once the window is attached to its parent and on screen (tried again until it is,
/// a few times), and if SwiftUI shrinks the window again within a second of that, before the person has
/// touched the grip, it is grown back, a few times at most. After the person takes the grip, nothing here
/// sizes it again. The view is made again for each presentation, so each opens at its size.
final class ResizableSheetView: NSView {
    var minimumSize = CGSize.zero {
        didSet { if minimumSize != oldValue { enforceLater() } }
    }
    var initialSize: CGSize?

    private static let attempts = 10
    private static let retryDelay = 0.02
    private static let settleTime = 1.0
    private static let regrowths = 3

    /// The window has been grown to `initialSize`.
    private var opened = false
    private var tries = 0
    /// What the window was grown to, and until when a smaller one is SwiftUI's doing and is grown back.
    private var target: CGSize?
    private var settleUntil = Date.distantPast
    private var regrown = 0
    private var personResized = false
    private var observers: [NSObjectProtocol] = []

    /// Another window, or none, takes the observers of this one off before it can hear of the next.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        stopObserving()
        super.viewWillMove(toWindow: newWindow)
    }

    private func stopObserving() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopObserving()
        let center = NotificationCenter.default
        guard let window else { return }
        window.styleMask.insert(.resizable)
        tries = 0
        observers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.initialSize != nil { self?.enforce() } }
            },
            center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowResized() }
            },
            center.addObserver(forName: .sheetResizeGripDidDrag, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.personResized = true }
            },
            center.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.personResized = true }
            },
        ]
        enforceLater()
    }

    /// After SwiftUI's own update, which a window resize must not interrupt.
    private func enforceLater() {
        DispatchQueue.main.async { [weak self] in self?.enforce() }
    }

    private func enforce() {
        guard let window else { return }
        // The minimum holds whatever the person did to the size: it grows with the text size.
        window.contentMinSize = minimumSize
        let size = window.contentRect(forFrameRect: window.frame).size
        let plan = SheetSizing.plan(
            current: size, minimum: minimumSize, wanted: initialSize, opened: opened, personResized: personResized,
            // Attached to its parent, shown and placed on a screen: SwiftUI has finished with it.
            ready: window.sheetParent != nil && window.isVisible && window.screen != nil,
            available: { Self.room(of: window) })
        if plan.opens {
            opened = true
            target = plan.size
            settleUntil = Date().addingTimeInterval(Self.settleTime)
        }
        if plan.size != size { window.setContentSize(plan.size) }
        if plan.retry, tries < Self.attempts {
            tries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelay) { [weak self] in self?.enforce() }
        }
    }

    /// SwiftUI sized the window again soon after it was grown, to less: grown back.
    private func windowResized() {
        guard opened, !personResized, let window, let target, Date() < settleUntil, regrown < Self.regrowths else { return }
        let size = window.contentRect(forFrameRect: window.frame).size
        guard size.width < target.width || size.height < target.height else { return }
        regrown += 1
        window.setContentSize(CGSize(width: max(size.width, target.width), height: max(size.height, target.height)))
    }

    /// The content size the screen leaves the sheet: across it, and down from the sheet's top edge, as an
    /// attached sheet grows down. Read once the window is placed.
    private static func room(of window: NSWindow) -> CGSize? {
        guard let visible = window.screen?.visibleFrame else { return nil }
        let available = NSRect(x: 0, y: 0, width: visible.width, height: max(0, window.frame.maxY - visible.minY))
        return window.contentRect(forFrameRect: available).size
    }
}
