import Foundation

// Notes on the file in the review (editor epic #441, issue #447): the text of the files they are on is read off the
// main thread, once per content hash, and the notes are resolved against it (`ReviewNoteWorkTree`).

extension ReviewSession {
    /// The content hash a noted file has now, as far as the review knows: the entry's when the scope lists the file,
    /// else the one the last read hashed for it. Nil when neither is known.
    private func knownHash(of path: String) -> String? {
        if let hash = state.entry(path)?.contentHash, !hash.isEmpty { return hash }
        return workTreeExtraHashes[path]
    }

    /// Reads the files of `notes`' notes on the file that the cache lacks or has at another hash, then resolves the
    /// notes again. `afterRead`: the hashes are those of a read just applied, so they are trusted for every file; when
    /// the inbox changed between reads, a file the cache has never seen is hashed again, since a note was just written
    /// on what the file says now.
    func refreshWorkTreeFiles(for notes: [ReviewNote]? = nil, afterRead: Bool) {
        let paths = ReviewNoteWorkTree.paths(of: notes ?? self.notes.notes)
        workTreeFiles.keep(only: Set(paths))
        let asks: [(path: String, hash: String?)] = paths.compactMap { path in
            let hash = !afterRead && workTreeFiles.file(for: path) == nil ? nil : knownHash(of: path)
            return workTreeFiles.needsRead(path, hash: hash) ? (path, hash) : nil
        }
        guard !asks.isEmpty else { return }
        workTreeEpoch += 1
        let epoch = workTreeEpoch
        let (location, repository) = (location, repository)
        Task {
            let found = (try? await WorkspaceFiles.blocking(at: location, priority: .utility) {
                WorkspaceFiles.reviewWorkTreeFiles(asks, repository: repository, at: location)
            }) ?? [:]
            // A newer call asked for what this one did not have yet, and its result is the fresher.
            guard epoch == workTreeEpoch else { return }
            for (path, read) in found { workTreeFiles.store(read.file, hash: read.hash, for: path) }
            refreshNoteResolutions()
        }
    }
}
