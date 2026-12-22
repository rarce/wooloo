import Foundation

// How the editor's status bar answers the pointer (#481, N4): its buttons and menus look like fixed text, so the
// bar gives an enabled control a fill while the pointer is over it and the pointing-hand cursor. These are the
// rules; the style that draws them is `EditorStatusButtonStyle`. Foundation only, so they are tested without a Mac.

enum EditorStatusHover {
    /// The fill's opacity over the foreground colour: none unless the pointer is over an enabled control, a little
    /// more while it is pressed.
    static let hoverOpacity = 0.08
    static let pressedOpacity = 0.16
    /// How much of its look a disabled control keeps, as the plain button style leaves it.
    static let disabledOpacity = 0.4

    /// How far the fill reaches past the control's own frame, so that it does not change the layout.
    static let horizontalReach = 4.0
    static let verticalReach = 2.0
    static let cornerRadius = 4.0

    static func fillOpacity(hovering: Bool, pressed: Bool, enabled: Bool) -> Double {
        guard enabled, hovering else { return 0 }
        return pressed ? pressedOpacity : hoverOpacity
    }
}

/// Keeps pushes and pops of the pointing-hand cursor balanced: it is pushed when the pointer enters an enabled
/// control and popped when it leaves, when the control is disabled under it and when it goes away, and never twice.
struct EditorStatusPointer: Equatable {
    enum Action: Equatable { case push, pop }

    private(set) var isPushed = false

    /// What the cursor stack needs now that the pointer is (or is not) over the control and the control is (or is
    /// not) enabled; nil when nothing changes.
    mutating func update(hovering: Bool, enabled: Bool) -> Action? {
        let wanted = hovering && enabled
        guard wanted != isPushed else { return nil }
        isPushed = wanted
        return wanted ? .push : .pop
    }

    /// The control disappeared: whatever it pushed is popped.
    mutating func end() -> Action? { update(hovering: false, enabled: false) }
}
