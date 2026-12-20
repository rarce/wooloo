import CodeEditSourceEditor
import SwiftUI

/// What the editor's status bar and document menu read and call, handed over by `WorkspaceDocumentView`
/// so those views can live in files of their own without making its state internal. A feature that adds an
/// item and needs another value adds a field here.
struct EditorChromeContext {
    var document: Binding<WorkspaceDocument>
    var cursorPositions: [CursorPosition]
    /// The source editor is on screen (not a preview).
    var showsSource: Bool
    /// The document is editable and has text to work on.
    var showsTextControls: Bool
    var documentStatus: String
    var detectedSyntax: EditorSyntax
    var highlightsSyntax: Bool
    /// The models the items read, not copies of their values, so an item that needs more of one adds nothing here.
    var structure: EditorStructureModel
    var lineChanges: EditorLineChangeCoordinator
    var wrapsLines: Binding<Bool>
    var indentUsesTabs: Binding<Bool>
    var storedIndentWidth: Binding<Int>
    /// `storedIndentWidth` kept to the widths the editor supports.
    var indentWidth: Int
    var showsInlineGitBlame: Binding<Bool>
    var syntaxAssociationsJSON: Binding<String>
    var openGoToLine: () -> Void
    var navigateToSymbol: (SourceSymbol) -> Void
    var openInDefaultApp: () -> Void
    var defaultAppName: (String) -> String?
}
