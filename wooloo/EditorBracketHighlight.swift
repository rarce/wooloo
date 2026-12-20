import Foundation
#if canImport(CodeEditSourceEditor)
import AppKit
import CodeEditSourceEditor
#endif

/// When the bracket at the cursor and its pair are outlined (#454): not with many selections, where an outline per cursor
/// is noise; and in the theme's accent, not the vendor's fixed colour. Foundation only, but for `value`.
enum EditorBracketHighlight {
    static let selectionLimit = 8
    /// The accent's opacity: an outline that is seen without competing with the text.
    static let accentOpacity: CGFloat = 0.55

    static func isEnabled(selectionCount: Int) -> Bool { selectionCount <= selectionLimit }

    #if canImport(CodeEditSourceEditor)
    static func value(selectionCount: Int, accent: NSColor) -> BracketPairHighlight? {
        isEnabled(selectionCount: selectionCount) ? .bordered(color: accent.withAlphaComponent(accentOpacity)) : nil
    }
    #endif
}
