import AppKit

/// The buttons of a header row (epic #385, issue #392): Stage, Unstage and Discard, for the ones the view offers.
/// They never take keyboard focus: a click acts and the keyboard stays with the table.
final class DiffActionBar: NSView {
    struct Item: Equatable {
        var action: DiffAction
        var enabled: Bool
        /// Why it is off: the tooltip of a disabled button.
        var reason: String?
        var subject: String
    }

    private var buttons: [NSButton] = []
    private var items: [Item] = []
    var onPress: (DiffAction) -> Void = { _ in }
    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    static func title(_ action: DiffAction) -> String {
        switch action {
        case .stage: "Stage"
        case .unstage: "Unstage"
        case .discard: "Discard"
        case .addNote: "Add Note"
        default: ""
        }
    }

    /// The width the buttons need; the row lays them out at its right edge.
    private(set) var contentWidth: CGFloat = 0

    func configure(_ next: [Item], font: NSFont, palette: DiffPalette) {
        items = next
        while buttons.count < next.count {
            let button = NSButton()
            button.isBordered = false
            button.refusesFirstResponder = true
            button.target = self
            button.action = #selector(pressed(_:))
            addSubview(button)
            buttons.append(button)
        }
        for (index, button) in buttons.enumerated() {
            guard index < next.count else { button.isHidden = true; continue }
            let item = next[index]
            button.isHidden = false
            button.tag = index
            button.isEnabled = item.enabled
            let title = Self.title(item.action)
            let color = item.action == .discard ? palette.removed : palette.hunk
            button.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: font, .foregroundColor: item.enabled ? color : palette.muted,
            ])
            button.toolTip = item.enabled ? nil : item.reason
            button.setAccessibilityLabel("\(title) \(item.subject)")
            button.setAccessibilityEnabled(item.enabled)
            button.sizeToFit()
        }
        contentWidth = next.indices.reduce(0) { $0 + buttons[$1].frame.width + 6 }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for (index, button) in buttons.enumerated() where index < items.count {
            button.frame = CGRect(x: x, y: (bounds.height - button.frame.height) / 2, width: button.frame.width, height: button.frame.height)
            x += button.frame.width + 6
        }
    }

    @objc private func pressed(_ sender: NSButton) {
        guard sender.tag < items.count else { return }
        onPress(items[sender.tag].action)
        // The keyboard stays with the table.
        if let table = enclosingTable() { window?.makeFirstResponder(table) }
    }

    private func enclosingTable() -> NSTableView? {
        var view: NSView? = superview
        while let current = view { if let table = current as? NSTableView { return table }; view = current.superview }
        return nil
    }
}
