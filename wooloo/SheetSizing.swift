import Foundation

/// The arithmetic of a sheet's size, apart from the window that has it so that it can be tested.
enum SheetSizing {
    /// The content size a sheet opens at: `wanted`, which only ever grows what the sheet already has
    /// (`current`: SwiftUI's own, or a larger one), and no further than `available` (what the screen has
    /// left for it, or nil without a screen). `available` never takes it below `current`.
    static func openingSize(current: CGSize, wanted: CGSize, available: CGSize?) -> CGSize {
        func grown(_ have: CGFloat, _ want: CGFloat, _ room: CGFloat?) -> CGFloat {
            max(have, min(want, room ?? want))
        }
        return CGSize(width: grown(current.width, wanted.width, available?.width),
                      height: grown(current.height, wanted.height, available?.height))
    }

    /// What a sheet's window is to be set to at one look at it.
    struct Plan: Equatable {
        /// The content size to set (the current one when nothing is to change).
        var size: CGSize
        /// The sheet opens at this look: `initialSize` is spent.
        var opens: Bool
        /// The window is not ready to open yet: look again shortly.
        var retry: Bool
    }

    /// The minimum always holds: a sheet whose minimum grows (with the text size) grows with it, whatever
    /// the person did to its size. Opening at `wanted` is only for a sheet that has not opened, whose size is
    /// not yet the person's (`personResized`), and only when the window is `ready` (attached to its parent,
    /// visible, on a screen), which is also when `available` is asked.
    static func plan(current: CGSize, minimum: CGSize, wanted: CGSize?, opened: Bool, personResized: Bool,
                     ready: Bool, available: () -> CGSize?) -> Plan {
        let least = CGSize(width: max(current.width, minimum.width), height: max(current.height, minimum.height))
        guard let wanted, !opened, !personResized else { return Plan(size: least, opens: false, retry: false) }
        guard ready else { return Plan(size: least, opens: false, retry: true) }
        return Plan(size: openingSize(current: least, wanted: wanted, available: available()), opens: true, retry: false)
    }
}
