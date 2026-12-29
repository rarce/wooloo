import Foundation
import Glibc

/// The app's watches folders with FSEvents. This one only names them.
enum WorkspaceFileWatcher {
    static func canonicalPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return URL(fileURLWithPath: path).standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
