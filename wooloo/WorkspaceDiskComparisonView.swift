import SwiftUI

/// Immutable contents captured for one read-only comparison. They never become a save base.
struct DiffSnapshotSides: Equatable {
    let old: String
    let new: String
}

struct WorkspaceDiskComparison: Identifiable {
    /// What the two sides are: the file on disk against the buffer, or what the file was against what it is.
    enum Mode: Equatable { case diskAgainstBuffer, sinceLastSeen }

    let id = UUID()
    let documentID: String
    let location: WorkspaceFileLocation
    let path: String
    let buffer: String
    let syntaxOverride: String?
    var mode = Mode.diskAgainstBuffer
    var disk: String?
    var diskVersion: String?
    var patch = ""
    var error: String?
    var isLoading = true

    var source: DiffSource {
        DiffSource(location: location, path: path, originalPath: nil, commit: nil, scope: .all,
                   snapshots: disk.map { DiffSnapshotSides(old: $0, new: buffer) })
    }
}

/// Owns presentation outside the editor hierarchy, including while an SSH read is pending.
struct WorkspaceDiskComparisonPresenter: View {
    @ObservedObject var store: WorkspaceDocumentStore

    var body: some View {
        Color.clear.sheet(item: $store.diskComparison) { _ in
            WorkspaceDiskComparisonView(store: store)
                .allowsQuitWhileShown()
        }
    }
}

struct WorkspaceDiskComparisonView: View {
    /// The sheet's heading names the file, so the table draws no header row of its own (issue #395).
    static let showsFileHeaders = false
    @ObservedObject var store: WorkspaceDocumentStore
    var onDetectedSyntax: (EditorSyntax) -> Void = { _ in }
    @AppStorage(DiffDisplayMode.storageKey) private var mode = DiffDisplayMode.unified
    @Environment(\.woolooTheme) private var theme
    @State private var effectiveMode: DiffDisplayMode?

    var body: some View {
        if let comparison = store.diskComparison { content(comparison) }
    }

    private func content(_ comparison: WorkspaceDiskComparison) -> some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(comparison.mode == .sinceLastSeen ? "Changes since you last looked" : "Compare with Disk").font(.headline)
                    Text(comparison.path).font(.caption).textSelection(.enabled)
                    Text(comparison.mode == .sinceLastSeen ? "Before → Now · Read-only snapshots" : "Disk → Your Buffer · Read-only snapshots")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Display", selection: $mode) {
                    ForEach(DiffDisplayMode.allCases) { Text($0.rawValue).tag($0) }
                }.frame(width: 170)
                DiffNarrowHint(preferred: mode, effective: effectiveMode)
                // A snapshot of what the file was and is, not a read of the disk: nothing to refresh.
                if comparison.mode == .diskAgainstBuffer {
                    Button("Refresh") { store.compareWithDisk(comparison.documentID) }.disabled(comparison.isLoading)
                }
                Button("Done") { store.diskComparison = nil }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            if comparison.isLoading {
                ProgressView("Reading disk…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = comparison.error {
                Text(error).foregroundStyle(theme.warningText).padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if comparison.patch.isEmpty {
                Text(comparison.mode == .sinceLastSeen ? "No differences since you last looked."
                     : "No differences between disk and your buffer.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // The heading above names the file: the table draws no header row of its own.
                WorkspaceDiffView(text: comparison.patch, source: comparison.source, mode: mode, showsFileHeaders: Self.showsFileHeaders,
                                  onEffectiveMode: { effectiveMode = $0 },
                                  syntaxOverride: comparison.syntaxOverride, onDetectedSyntax: onDetectedSyntax)
            }
        }
        .frame(minWidth: 700, idealWidth: 1000, minHeight: 420, idealHeight: 650)
        .background(theme.contentBackground)
    }
}
