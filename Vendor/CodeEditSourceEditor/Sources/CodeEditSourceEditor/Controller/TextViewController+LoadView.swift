//
//  TextViewController+LoadView.swift
//  CodeEditSourceEditor
//
//  Created by Khan Winter on 10/14/23.
//

import CodeEditTextView
import AppKit

extension TextViewController {
    // swiftlint:disable:next function_body_length
    override public func loadView() {
        scrollView = CornerlessScrollView()
        textView.postsFrameChangedNotifications = true
        textView.translatesAutoresizingMaskIntoConstraints = false

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.contentView.postsFrameChangedNotifications = true
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = !wrapLines
        // wooloo patch (#480 N6): a scroller that has nothing to scroll hides, and with it the corner square that legacy
        // scrollers draw where the two meet; when both show, `CornerlessScrollView` leaves the theme's background there.
        // The scroller style, which is the person's choice, is not touched.
        scrollView.autohidesScrollers = true
        scrollView.documentView = textView
        scrollView.contentView.postsBoundsChangedNotifications = true

        gutterView = GutterView(
            font: font.rulerFont,
            textColor: .secondaryLabelColor,
            textView: textView,
            delegate: self
        )
        gutterView.updateWidthIfNeeded()
        scrollView.addFloatingSubview(
            gutterView,
            for: .horizontal
        )

        self.view = scrollView
        if let _undoManager {
            textView.setUndoManager(_undoManager)
        }

        styleTextView()
        applyParagraphStyle() // wooloo patch: also to the text set before the view loads
        styleScrollView()
        styleGutterView()
        setUpHighlighter()
        setUpTextFormation()

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        if !cursorPositions.isEmpty {
            setCursorPositions(cursorPositions)
        }

        // Layout on scroll change
        NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.textView.updatedViewport(self?.scrollView.documentVisibleRect ?? .zero)
            self?.gutterView.needsDisplay = true
        }

        // Layout on frame change
        NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.textView.updatedViewport(self?.scrollView.documentVisibleRect ?? .zero)
            self?.gutterView.needsDisplay = true
            if self?.bracketPairHighlight == .flash {
                self?.removeHighlightLayers()
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: textView,
            queue: .main
        ) { [weak self] _ in
            self?.gutterView.frame.size.height = (self?.textView.frame.height ?? 0) + 10
            self?.gutterView.needsDisplay = true
        }

        NotificationCenter.default.addObserver(
            forName: TextSelectionManager.selectionChangedNotification,
            object: textView.selectionManager,
            queue: .main
        ) { [weak self] _ in
            self?.updateCursorPosition()
            self?.highlightSelectionPairs()
        }

        textView.updateFrameIfNeeded()

        NSApp.publisher(for: \.effectiveAppearance)
            .receive(on: RunLoop.main)
            .sink { [weak self] newValue in
                guard let self = self else { return }

                if self.systemAppearance != newValue.name {
                    self.systemAppearance = newValue.name
                }
            }
            .store(in: &cancellables)

        if let localEventMonitor = self.localEvenMonitor {
            NSEvent.removeMonitor(localEventMonitor)
        }
        self.localEvenMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard self?.view.window?.firstResponder == self?.textView else { return event }

            let tabKey: UInt16 = 0x30
            let modifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue

            if event.keyCode == tabKey {
                return self?.handleTab(event: event, modifierFalgs: modifierFlags)
            } else {
                return self?.handleCommand(event: event, modifierFlags: modifierFlags)
            }
        }
    }
    func handleCommand(event: NSEvent, modifierFlags: UInt) -> NSEvent? {
        let commandKey = NSEvent.ModifierFlags.command.rawValue

        switch (modifierFlags, event.charactersIgnoringModifiers) {
        // ⌘/ is wooloo's menu command (`EditorCommand.toggleLineComment`), which toggles every selection.
        case (commandKey, "["):
            handleIndent(inwards: true)
            return nil
        case (commandKey, "]"):
            handleIndent()
            return nil
        case (_, _):
            return event
        }
    }

    /// Handles the tab key event.
    /// If the Shift key is pressed, it handles unindenting. If no modifier key is pressed, it checks if multiple lines
    /// are highlighted and handles indenting accordingly.
    ///
    /// - Returns: The original event if it should be passed on, or `nil` to indicate handling within the method.
    func handleTab(event: NSEvent, modifierFalgs: UInt) -> NSEvent? {
        let shiftKey = NSEvent.ModifierFlags.shift.rawValue

        if modifierFalgs == shiftKey {
            handleIndent(inwards: true)
        } else {
            // Only allow tab to work if multiple lines are selected
            guard multipleLinesHighlighted() else { return event }
            handleIndent()
        }
        return nil
    }
}

/// A scroll view that does not draw the gray square where a legacy horizontal and vertical scroller meet: the square is
/// a private subview, hidden here by what it is (a square the width of a scroller at the lower right that is neither
/// a scroller, the clip view nor a ruler), so the scroll view's own background, the theme's, shows through.
public final class CornerlessScrollView: NSScrollView {
    override public func tile() {
        super.tile()
        for subview in subviews where Self.isCorner(subview, in: self) { subview.isHidden = true }
    }

    /// A scroller-sized square at the lower right that is neither a scroller, the clip view nor a ruler. "Lower" follows
    /// `isFlipped`: in a flipped scroll view (as the editor's is once hosted) the bottom edge is `maxY`.
    public static func isCorner(_ subview: NSView, in scrollView: NSScrollView) -> Bool {
        guard !(subview is NSScroller), !(subview is NSClipView), !(subview is NSRulerView) else { return false }
        let frame = subview.frame, bounds = scrollView.bounds
        let atBottom = scrollView.isFlipped ? abs(frame.maxY - bounds.maxY) < 0.5 : abs(frame.minY - bounds.minY) < 0.5
        return abs(frame.width - frame.height) < 0.5 && (8...24).contains(frame.width)
            && abs(frame.maxX - bounds.maxX) < 0.5 && atBottom
    }
}
