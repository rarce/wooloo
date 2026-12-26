import AppKit

/// The buttons of a header row (epic #385, issue #392): Stage, Unstage and Discard, for the ones the view offers.
/// They never take keyboard focus: a click acts and the keyboard stays with the table.
final class DiffActionBar: NSView, NSMenuDelegate {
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
    var contentWidth: CGFloat { isCompact ? compactWidth : fullWidth }
    private(set) var fullWidth: CGFloat = 0
    private(set) var compactWidth: CGFloat = 0
    /// Where a header has no room for the buttons, one "…" button with a menu of them (#583).
    var isCompact = false { didSet { if isCompact != oldValue { showButtons(); needsLayout = true } } }
    private let more = NSButton()
    private var palette: DiffPalette?

    private func showButtons() {
        for (index, button) in buttons.enumerated() { button.isHidden = isCompact || index >= items.count }
        more.isHidden = !isCompact || items.isEmpty
    }

    private func attributes(_ item: Item, font: NSFont, palette: DiffPalette) -> [NSAttributedString.Key: Any] {
        let color = item.action == .discard ? palette.removedText : palette.hunkText
        return [.font: font, .foregroundColor: item.enabled ? color : palette.muted]
    }

    /// The menu of the "…" button: the same actions, names, reasons and colours as the buttons.
    func actionsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        guard let palette else { return menu }
        // What this header offers now: the view may be another file's by the time the menu closes.
        let press = onPress
        for item in items {
            let entry = NSMenuItem(title: Self.title(item.action), action: #selector(chosen(_:)), keyEquivalent: "")
            entry.target = self
            entry.attributedTitle = NSAttributedString(string: entry.title,
                attributes: attributes(item, font: NSFont.menuFont(ofSize: 0), palette: palette))
            entry.isEnabled = item.enabled
            entry.toolTip = item.enabled ? nil : item.reason
            entry.setAccessibilityLabel("\(entry.title) \(item.subject)")
            let run: () -> Void = { press(item.action) }
            entry.representedObject = run
            menu.addItem(entry)
        }
        return menu
    }

    /// The item under the pointer has the system's own text color, as these do not read on the menu's highlight.
    func menu(_ menu: NSMenu, willHighlight highlighted: NSMenuItem?) {
        guard let palette else { return }
        for (item, entry) in zip(items, menu.items) {
            entry.attributedTitle = entry === highlighted ? nil : NSAttributedString(string: entry.title,
                attributes: attributes(item, font: NSFont.menuFont(ofSize: 0), palette: palette))
        }
    }

    @objc private func chosen(_ sender: NSMenuItem) {
        (sender.representedObject as? () -> Void)?()
        focusTable()
    }

    @objc private func showMenu() {
        actionsMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: more.bounds.height), in: more)
    }

    /// The keyboard stays with the table.
    private func focusTable() {
        if let table = enclosingTable() { window?.makeFirstResponder(table) }
    }

    func configure(_ next: [Item], font: NSFont, palette: DiffPalette) {
        items = next
        self.palette = palette
        if more.superview == nil {
            more.isBordered = false
            more.refusesFirstResponder = true
            more.target = self
            more.action = #selector(showMenu)
            addSubview(more)
        }
        more.attributedTitle = NSAttributedString(string: "…", attributes: [.font: font, .foregroundColor: palette.hunkText])
        more.setAccessibilityLabel("Actions for \(next.first?.subject ?? "")")
        more.sizeToFit()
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
            button.attributedTitle = NSAttributedString(string: title, attributes: attributes(item, font: font, palette: palette))
            button.toolTip = item.enabled ? nil : item.reason
            button.setAccessibilityLabel("\(title) \(item.subject)")
            button.setAccessibilityEnabled(item.enabled)
            button.sizeToFit()
        }
        fullWidth = next.indices.reduce(0) { $0 + buttons[$1].frame.width + 6 }
        compactWidth = next.isEmpty ? 0 : more.frame.width + 6
        showButtons()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        more.frame = CGRect(x: 0, y: (bounds.height - more.frame.height) / 2, width: more.frame.width, height: more.frame.height)
        var x: CGFloat = 0
        for (index, button) in buttons.enumerated() where index < items.count {
            button.frame = CGRect(x: x, y: (bounds.height - button.frame.height) / 2, width: button.frame.width, height: button.frame.height)
            x += button.frame.width + 6
        }
    }

    @objc private func pressed(_ sender: NSButton) {
        guard sender.tag < items.count else { return }
        onPress(items[sender.tag].action)
        focusTable()
    }

    private func enclosingTable() -> NSTableView? {
        var view: NSView? = superview
        while let current = view { if let table = current as? NSTableView { return table }; view = current.superview }
        return nil
    }
}
