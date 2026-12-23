import AppKit
import CodeEditSourceEditor
import CodeEditTextView
import SwiftUI

/// What a note mark is drawn with (#480 N8): the theme's accent and the type scale's sizes, never above semibold.
struct EditorNoteMarkStyle: Equatable {
    var accent: NSColor
    /// The note glyph (`typography.caption`) and the digit of several notes (`typography.tiny`, the scale's size for
    /// marks inside small shapes).
    var symbolSize: CGFloat
    var digitSize: CGFloat
    static let digitWeight = NSFont.Weight.semibold

    init(theme: WoolooTheme, typography: WoolooTypography) {
        accent = NSColor(theme.accent)
        symbolSize = typography.caption
        digitSize = typography.tiny
    }

    /// Before the editor has told it a theme: the default theme and scale.
    static var standard: EditorNoteMarkStyle {
        EditorNoteMarkStyle(theme: WoolooTheme.named(WoolooTheme.fallbackID) ?? WoolooTheme.all[0], typography: WoolooTypography())
    }
}

/// A note's mark in the editor's margin (#449): wooloo's own view, a subview of the gutter in the 20 pt it keeps to
/// the left of the line numbers. The change bars use x 0–3 and the deletion wedge reaches 6, the numbers start at
/// 20, so the mark is at 7 and ends at 19. It takes its own click, so the margin's other handling (the change
/// peek, #446) never sees it.
final class EditorNoteMarkView: NSView {
    static let size = EditorNoteMarksGeometry.size
    static let leading = EditorNoteMarksGeometry.leading

    private(set) var mark: EditorNoteMark
    var onPress: ((EditorNoteMarkView) -> Void)?
    var style = EditorNoteMarkStyle.standard {
        didSet { if style != oldValue { needsDisplay = true } }
    }

    init(mark: EditorNoteMark) {
        self.mark = mark
        super.init(frame: NSRect(x: Self.leading, y: 0, width: Self.size, height: Self.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ next: EditorNoteMark) {
        guard next != mark else { return }
        mark = next
        refresh()
    }

    private func refresh() {
        let label = EditorNoteMarks.label(for: mark)
        setAccessibilityLabel(label)
        toolTip = label
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let symbol = NSImage(systemSymbolName: "note.text", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: style.symbolSize, weight: .regular)) else { return }
        let color = style.accent
        let tinted = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: NSRect(x: (bounds.width - symbol.size.width) / 2, y: (bounds.height - symbol.size.height) / 2,
                               width: symbol.size.width, height: symbol.size.height))
        if mark.noteIDs.count > 1 {
            let text = NSAttributedString(string: "\(min(mark.noteIDs.count, 9))", attributes: [
                .font: NSFont.systemFont(ofSize: style.digitSize, weight: EditorNoteMarkStyle.digitWeight), .foregroundColor: color])
            text.draw(at: NSPoint(x: bounds.width - text.size().width, y: bounds.height - text.size().height))
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The click is the mark's: it is not passed up to the gutter.
    override func mouseDown(with event: NSEvent) { onPress?(self) }

    override func accessibilityPerformPress() -> Bool {
        onPress?(self)
        return true
    }

    /// Whether `point`, in the gutter's coordinates, is on a mark. The gutter's own click handling asks this in
    /// `gestureRecognizerShouldBegin` and does not begin when it is true: a recogniser on a view also sees the
    /// events that land on its subviews.
    static func isMark(at point: NSPoint, in gutter: NSView) -> Bool {
        gutter.subviews.contains { $0 is EditorNoteMarkView && !$0.isHidden && $0.frame.contains(point) }
    }
}

/// Keeps the marks in the gutter: one view per mark, put at the line's top, and moved again only when the text is
/// laid out or resized (the gutter scrolls with the text, so a scroll moves nothing).
final class EditorNoteMarksCoordinator: NSObject, TextViewCoordinator {
    var marks: [EditorNoteMark] = [] {
        didSet {
            guard marks != oldValue else { return }
            sync()
        }
    }
    /// A mark was pressed, at the view to anchor what is shown to.
    var onPress: ((EditorNoteMark, NSView) -> Void)?
    /// The theme and scale the marks are drawn with, told by the editor.
    var style = EditorNoteMarkStyle.standard {
        didSet { if style != oldValue { views.forEach { $0.style = style } } }
    }

    private weak var controller: TextViewController?
    private var views: [EditorNoteMarkView] = []
    private var observers: [NSObjectProtocol] = []

    func prepareCoordinator(controller: TextViewController) {
        self.controller = controller
        // The text view joins its scroll view and the gutter is made after this returns.
        DispatchQueue.main.async { [weak self] in
            self?.observe()
            self?.sync()
        }
    }

    func textViewDidChangeText(controller: TextViewController) {
        // The layout settles after the notification.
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

    /// One view per mark, reused.
    private func sync() {
        guard let gutter = controller?.gutterView else {
            DispatchQueue.main.async { [weak self] in if self?.controller?.gutterView != nil { self?.sync() } }
            return
        }
        while views.count > marks.count { views.removeLast().removeFromSuperview() }
        for (index, mark) in marks.enumerated() {
            if index < views.count {
                views[index].update(mark)
            } else {
                let view = EditorNoteMarkView(mark: mark)
                view.style = style
                view.onPress = { [weak self] view in self?.onPress?(view.mark, view) }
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
            guard view.mark.line >= 1, view.mark.line <= layoutManager.lineCount,
                  let line = layoutManager.textLineForIndex(view.mark.line - 1) else {
                view.isHidden = true
                continue
            }
            let inset = max(0, (min(line.height, row) - EditorNoteMarkView.size) / 2)
            view.frame = NSRect(x: EditorNoteMarkView.leading, y: line.yPos + inset,
                                width: EditorNoteMarkView.size, height: EditorNoteMarkView.size)
            view.isHidden = false
        }
    }
}

/// What a mark shows when it is pressed: the notes on the line and the way to the tray.
struct EditorNoteMarkPopover: View {
    let texts: [String]
    let more: Int
    let openInTray: () -> Void

    /// Shows the popover pointing at `mark`, the note's icon.
    @discardableResult
    static func show(texts: [String], more: Int, at mark: NSView, openInTray: (() -> Void)?) -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .transient
        let host = NSHostingController(rootView: EditorNoteMarkPopover(texts: texts, more: more, openInTray: { [weak popover] in
            popover?.close()
            openInTray?()
        }))
        popover.contentViewController = host
        // Sized before it is placed. SwiftUI's controller says 320 by 320 until it is laid out, and AppKit keeps the top
        // edge when the popover then shrinks, which left it above the icon by half the difference (#575).
        popover.contentSize = host.sizeThatFits(in: NSSize(width: 1000, height: 1000))
        popover.show(relativeTo: mark.bounds, of: mark, preferredEdge: .maxX)
        return popover
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(texts.enumerated()), id: \.offset) { index, text in
                Text(text).lineLimit(6).frame(maxWidth: .infinity, alignment: .leading)
                if index < texts.count - 1 { Divider() }
            }
            if more > 0 { Text("and \(more) more").foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Open in Tray", action: openInTray).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("editor-note-mark-open")
            }
        }
        .padding(12)
        .frame(width: 320)
        .accessibilityElement(children: .contain)
    }
}
