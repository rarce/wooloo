import AppKit
import CodeEditSourceEditor
import SwiftUI

/// The "…" menu of the editor's header. Like the status bar, it is a list of items, each a `@ViewBuilder`
/// method in an extension in the file of the feature that owns it; adding one is a new method and one line in
/// `body`. The order of the lines is the order of the menu.
struct EditorDocumentMenu: View {
    let context: EditorChromeContext

    var body: some View {
        Menu {
            locationItem
            pathItems
            reviewItems
            commitItem
            blameItem
            commentItem
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Document Actions")
        .help(document.isUntitled ? "\(document.title) · not saved yet"
              : "\(document.location.machineLabel) · \(document.location.workspaceLabel) · \(document.location.absolutePath(document.path))")
    }

    var document: WorkspaceDocument { context.document.wrappedValue }
}

// MARK: Items

extension EditorDocumentMenu {
    @ViewBuilder
    var locationItem: some View {
        Text("\(document.location.machineLabel) · \(document.location.workspaceLabel)")
    }

    /// The path, Copy Path and, for a file on this Mac, Reveal in Finder and Open in the default application.
    @ViewBuilder
    var pathItems: some View {
        if !document.isUntitled {
            Text(document.location.absolutePath(document.path))
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(document.location.absolutePath(document.path), forType: .string)
            }
            if document.location.isLocal {
                Button("Reveal in Finder") { AppActions.reveal(document.location.absolutePath(document.path)) }
                if let defaultApp = WorkspaceDocumentView.validatedLocalFilePath(for: document).flatMap(context.defaultAppName) {
                    Button("Open in \(defaultApp)") { context.openInDefaultApp() }
                }
            }
        }
    }

    @ViewBuilder
    var commitItem: some View {
        if let commit = document.commit { Text("Commit \(commit)") }
    }

    /// Toggle Line Comment, only where the syntax has no comments: disabled, with the reason (the command is in Edit).
    @ViewBuilder
    var commentItem: some View {
        if let language = context.noCommentsIn {
            Button("Toggle Line Comment") {}
                .disabled(true)
                .help("No comments in \(language)")
        }
    }

    @ViewBuilder
    var blameItem: some View {
        if context.showsSource { Toggle("Inline Git Blame", isOn: context.showsInlineGitBlame) }
    }
}
