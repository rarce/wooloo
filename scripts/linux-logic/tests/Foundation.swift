import Foundation
@testable import wooloo

extension NSString {
    /// The app's stand-in, declared here too because a test would otherwise see two.
    var deletingLastPathComponent: String { standInParentFolder(of: self as String) }
}
