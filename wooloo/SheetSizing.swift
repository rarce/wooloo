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
}
