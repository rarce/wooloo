//
//  TextView+Menu.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 8/21/23.
//

import AppKit

extension TextView {
    override public func menu(for event: NSEvent) -> NSMenu? {
        // wooloo patch: a control-click opens the menu too (`mouseDown` leaves it to AppKit).
        guard event.type == .rightMouseDown || (event.type == .leftMouseDown && event.isControlClick) else { return nil }

        // wooloo patch: a click outside the selection puts the caret where it landed, as in NSTextView, so the
        // items act on the text under the pointer and not on one that may be far away.
        if isSelectable,
           let offset = layoutManager.textOffsetAtPoint(convert(event.locationInWindow, from: nil)),
           !selectionManager.textSelections.contains(where: {
               $0.range.isEmpty ? $0.range.location == offset : NSLocationInRange(offset, $0.range) || NSMaxRange($0.range) == offset
           }) {
            unmarkText()
            selectionManager.setSelectedRange(NSRange(location: offset, length: 0))
        }

        let menu = NSMenu()

        // wooloo patch: Copy and Paste ran `undo(_:)`, which undid the last edit.
        menu.items = [
            NSMenuItem(title: "Cut", action: #selector(cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "Copy", action: #selector(copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(paste(_:)), keyEquivalent: "v")
        ]

        // wooloo patch: the host's items, after a divider (`additionalMenuItems`).
        if let extra = additionalMenuItems?(event), !extra.isEmpty {
            menu.addItem(.separator())
            extra.forEach(menu.addItem)
        }

        return menu
    }
}

extension NSEvent {
    /// A left click with Control and no other modifier: the system's way to ask for a context menu.
    var isControlClick: Bool {
        modifierFlags.intersection([.control, .shift, .option, .command]) == .control
    }
}
