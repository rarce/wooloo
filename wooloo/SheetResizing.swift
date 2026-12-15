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

/// SwiftUI can leave a sheet's window at a fixed size; this lets it be dragged larger, and keeps
/// it no smaller than its content as the text size changes. With `initialSize` the window is also
/// grown to it when the sheet appears, once, whatever SwiftUI made of the content's ideal size.
struct ResizableSheet: NSViewRepresentable {
    let minimumSize: CGSize
    var initialSize: CGSize?

    func makeNSView(context: Context) -> ResizableSheetView { ResizableSheetView() }

    func updateNSView(_ view: ResizableSheetView, context: Context) {
        view.initialSize = initialSize
        view.minimumSize = minimumSize
    }
}

final class ResizableSheetView: NSView {
    var minimumSize = CGSize.zero {
        didSet { if minimumSize != oldValue { applyLater() } }
    }
    var initialSize: CGSize?
    /// Whether this sheet has opened: the view is made again for each presentation, so this is once per
    /// presentation, and the person's resizing, or a later layout, is never overridden by it.
    private var opened = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.styleMask.insert(.resizable)
        applyLater()
    }

    /// After SwiftUI's own update, which a window resize must not interrupt.
    private func applyLater() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.contentMinSize = self.minimumSize
            // A new minimum does not grow a window that is already smaller.
            let size = window.contentRect(forFrameRect: window.frame).size
            var grown = CGSize(width: max(size.width, self.minimumSize.width),
                               height: max(size.height, self.minimumSize.height))
            if !self.opened, let wanted = self.initialSize {
                self.opened = true
                grown = SheetSizing.openingSize(current: grown, wanted: wanted, available: Self.room(of: window))
            }
            if grown != size { window.setContentSize(grown) }
        }
    }

    /// The content size the screen leaves the sheet: across it, and down from the sheet's top edge, as an
    /// attached sheet grows down.
    private static func room(of window: NSWindow) -> CGSize? {
        guard let visible = window.screen?.visibleFrame else { return nil }
        let available = NSRect(x: 0, y: 0, width: visible.width, height: max(0, window.frame.maxY - visible.minY))
        return window.contentRect(forFrameRect: available).size
    }
}
