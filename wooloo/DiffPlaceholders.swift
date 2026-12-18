import Foundation

/// What a file with no text diff shows in place of hunks (epic #385, D13; issue #395): the review's banner texts,
/// also for the diffs of a file tab, a commit, Compare with Disk and the Settings preview.
enum DiffFilePlaceholder {
    static let binary = "Binary file"
    static let lfsPointer = "Git LFS pointer"
    static let lfsVersionLine = "version https://git-lfs.github.com/spec/v1"
    static let subprojectPrefix = "Subproject commit "

    static func submodule(_ detail: String? = nil) -> String { detail.map { "Submodule changed (\($0))" } ?? "Submodule changed" }
    static func tooLarge(_ detail: String? = nil) -> String { detail.map { "Too large to show (\($0))" } ?? "Too large to show" }

    /// What the header of a file with only a placeholder says: its path, and for a commit's diff which commit
    /// ("a.txt · Commit 1234567"), so the placeholder is not an anonymous file name.
    static func headerPath(_ path: String, commit: String?) -> String {
        guard let commit, !commit.isEmpty else { return path }
        return "\(path) · Commit \(commit.prefix(7))"
    }

    /// "2 MB": the size in the placeholder of a diff over the read limit.
    static func sizeText(bytes: Int) -> String {
        let megabytes = Double(bytes) / 1_000_000
        return (megabytes == megabytes.rounded() ? String(Int(megabytes)) : String(format: "%.1f", megabytes)) + " MB"
    }

    /// The banner of a parsed file that is not a text diff: binary, an LFS pointer or a submodule. Nil for a
    /// file with text hunks.
    static func banner(for file: DiffFile) -> String? {
        if file.hunks.isEmpty, file.notes.contains(where: { $0.hasPrefix("Binary files") || $0 == "GIT binary patch" }) { return binary }
        let lines = file.hunks.flatMap(\.lines)
        if lines.contains(where: { $0.text == lfsVersionLine }) { return lfsPointer }
        let commits = lines.compactMap { line -> (DiffLine.Kind, String)? in
            line.text.hasPrefix(subprojectPrefix) ? (line.kind, String(line.text.dropFirst(subprojectPrefix.count).prefix(7))) : nil
        }
        guard !commits.isEmpty else { return nil }
        let old = commits.first { $0.0 == .removed }?.1, new = commits.first { $0.0 == .added }?.1
        switch (old, new) {
        case let (old?, new?): return submodule("\(old) → \(new)")
        case let (old?, nil): return submodule(old)
        case let (nil, new?): return submodule(new)
        case (nil, nil): return submodule()
        }
    }

    /// `diff` with the hunks of its placeholder files removed, and the banner of each of them.
    static func apply(to diff: ParsedDiff) -> (diff: ParsedDiff, banners: [DiffFileKey: String]) {
        var result = diff
        var banners: [DiffFileKey: String] = [:]
        for index in result.files.indices {
            guard let text = banner(for: result.files[index]) else { continue }
            banners[result.files[index].key] = text
            result.files[index].hunks = []
        }
        return (result, banners)
    }
}
