import CodeEditSourceEditor
import SwiftUI

/// The layout priorities of the status bar's items, in one place so that their order can be tested: the document
/// status has none (0) and truncates first, then the counts and the viewed item, the changed-on-disk notice, the
/// Keep Mine message, and above all of them the compact trailing items, which are never cut.
enum EditorStatusPriority {
    static let status: Double = 0
    static let counts: Double = 1
    static let changedOnDisk: Double = 2
    static let keptEdits: Double = 3
    static let trailing: Double = 10
}

/// Whether the status bar's items take their short forms outright, for a pane too narrow for the long ones: the
/// bar sets it in the renderings that have given up room, so an item need not guess from the width it is offered
/// (a `ViewThatFits` compares ideal sizes and would keep the long form, to be cut).
private struct EditorStatusShortFormsKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var editorStatusShortForms: Bool {
        get { self[EditorStatusShortFormsKey.self] }
        set { self[EditorStatusShortFormsKey.self] = newValue }
    }
}

/// An item's long form with its short form after it: the long one when it fits, the short one outright where the bar
/// has set `editorStatusShortForms`. (A method of the bar cannot read the flag, which is set below it.)
struct EditorStatusLabel<Long: View, Short: View>: View {
    @Environment(\.editorStatusShortForms) private var shortForms
    let long: Long
    let short: Short

    init(@ViewBuilder long: () -> Long, @ViewBuilder short: () -> Short) {
        self.long = long()
        self.short = short()
    }

    var body: some View {
        if shortForms {
            short
        } else {
            ViewThatFits(in: .horizontal) { long; short }
        }
    }
}

/// The editor's status bar, in two lists of items.
///
/// - `leadingItems` are on the left, in every rendering the width-dependent layout chooses between, so nothing there can be dropped for lack of room:
///   the document's status, the save progress and the cursor's place among the changes, and where later features put their messages (a message that
///   warns the person of something must not disappear when the window narrows). An item there defines its own
///   compaction by truncating, never by hiding.
/// - `items(compact:)` are on the right, in two renderings (full, compact) that `ViewThatFits` chooses between
///   together with the leading items; the compact one has the top layout priority, so it is never cut.
///
/// An item is a `@ViewBuilder` method that returns what it shows, with its own conditions, in an extension in
/// the file of the feature that owns it; adding one is a new method and one line in its list. It is a method
/// rather than a closure over `AnyView` so that the stack has the same children, spacing and VoiceOver order
/// as an inline `if` would give.
struct EditorStatusBar: View {
    @Environment(\.woolooTypography) var typography
    @Environment(\.woolooTheme) var theme
    let context: EditorChromeContext
    /// The bar redraws when the Git changes are published (`context.lineChanges`), so an item that shows
    /// them, such as a hunk count, stays current without the whole editor view observing the coordinator.
    @ObservedObject private var lineChanges: EditorLineChangeCoordinator

    init(context: EditorChromeContext) {
        self.context = context
        _lineChanges = ObservedObject(wrappedValue: context.lineChanges)
    }

    var body: some View {
        // The row is chosen as a whole, by ideal size, from the least to the most given up:
        // 1. everything, 2. the compact trailing items, 3. also the short forms of the leading items,
        // 4. also the leading items scrolling (the trailing ones stay put, so nothing is unreachable).
        // The compact trailing items have the top layout priority, so they are never cut.
        ViewThatFits(in: .horizontal) {
            row(trailing: items(compact: false))
            row(trailing: items(compact: true).layoutPriority(EditorStatusPriority.trailing))
            row(trailing: items(compact: true).layoutPriority(EditorStatusPriority.trailing)).environment(\.editorStatusShortForms, true)
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { leadingItems }.fixedSize(horizontal: true, vertical: false)
                }
                // A cut edge fades out instead of ending in half a glyph.
                .mask(HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 14)
                })
                items(compact: true)
            }
            .environment(\.editorStatusShortForms, true)
        }
        .font(.system(size: typography.secondary))
        .foregroundStyle(.secondary)
        .buttonStyle(EditorStatusButtonStyle())
        .padding(.horizontal, 11)
        .frame(height: 25)
    }

    private func row<Trailing: View>(trailing: Trailing) -> some View {
        HStack(spacing: 8) {
            leadingItems
            Spacer(minLength: 4)
            trailing
        }
    }

    /// The leading items, in the order they appear.
    @ViewBuilder
    private var leadingItems: some View {
        statusTextItem
        saveProgressItem
        // A warning goes before the counts: it truncates, never hides. The one that says a save will overwrite
        // someone's work comes first.
        keptEditsItem
        changedOnDiskItem
        notesItem
        changesItem
        viewedItem
        markdownHintItem
    }

    /// The trailing items, in the order they appear. The two orders differ on purpose: the syntax picker follows
    /// the file facts when there is room and goes last when compact, where the facts are not shown.
    private func items(compact: Bool) -> some View {
        HStack(spacing: 12) {
            if compact {
                cursorItem(compact: true)
                optionsItems(compact: true)
                syntaxItem
            } else {
                cursorItem(compact: false)
                fileFactsItem(compact: false)
                syntaxItem
                optionsItems(compact: false)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    var document: WorkspaceDocument { context.document.wrappedValue }
}

// MARK: Items

extension EditorStatusBar {
    /// What the document is: "Saved", "Unsaved changes", "Loading…", "Binary · Read only"…; it truncates.
    @ViewBuilder
    var statusTextItem: some View {
        Text(context.documentStatus).lineLimit(1).help(context.documentStatus)
    }

    @ViewBuilder
    var saveProgressItem: some View {
        if document.isSaving { ProgressView().controlSize(.mini) }
    }

    /// "Ln 3, Col 5", Go to Line on click, and the selection and cursor counts when there is room.
    @ViewBuilder
    func cursorItem(compact: Bool) -> some View {
        if context.showsSource {
            let position = document.metadata.position(at: context.cursorPositions.first?.range.location ?? 0)
            let selected = EditorDocumentMetadata.selectedCharacters(in: document.text, ranges: context.cursorPositions.map(\.range))
            Button(action: context.openGoToLine) {
                Text(compact ? "\(position.line):\(position.column)" : "Ln \(position.line), Col \(position.column)")
            }
            .help("Go to Line (⌘L)")
            .accessibilityIdentifier("editor-cursor-position")
            if !compact, selected > 0 { Text("\(selected) selected") }
            if !compact, context.cursorPositions.count > 1 { Text("\(context.cursorPositions.count) cursors") }
        }
    }

    /// Facts about the file, not controls: one label, a step smaller than the controls.
    @ViewBuilder
    func fileFactsItem(compact: Bool) -> some View {
        if !compact, context.showsTextControls {
            Text("UTF-8 · \(document.metadata.lineEndings)")
                .font(.system(size: typography.caption))
                .help("Files are read and saved as UTF-8. Detected line endings; content is preserved")
        }
    }

    /// The syntax picker, for a document that can be written.
    @ViewBuilder
    var syntaxItem: some View {
        if !document.isReadOnly, !document.failedToOpen {
            EditorSyntaxPicker(detected: context.detectedSyntax, path: document.path, highlights: context.highlightsSyntax,
                               selection: Binding(get: { context.document.wrappedValue.syntaxOverride }, set: {
                                   context.document.wrappedValue.syntaxOverride = $0
                                   context.document.wrappedValue.isPreview = false
                               }), associationsJSON: context.syntaxAssociationsJSON)
        }
    }

    /// Encoding, line endings, wrapping and indentation: one menu when compact, the controls themselves otherwise.
    @ViewBuilder
    func optionsItems(compact: Bool) -> some View {
        if compact, context.showsTextControls {
            Menu {
                Text("UTF-8 · \(document.metadata.lineEndings)")
                if context.showsSource {
                    Text("\(EditorDocumentMetadata.selectedCharacters(in: document.text, ranges: context.cursorPositions.map(\.range))) selected · \(context.cursorPositions.count) cursors")
                    Toggle("Wrap Lines", isOn: context.wrapsLines)
                    indentationControls
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize().editorStatusHover()
            .help("Encoding, line endings and editing options")
            .accessibilityLabel("Editor Options")
        } else if context.showsSource {
            indentationMenu
            Button { context.wrapsLines.wrappedValue.toggle() } label: {
                // A word with the glyph, which alone reads as Return (#454).
                HStack(spacing: 3) {
                    Image(systemName: "arrow.turn.down.left")
                    Text("Wrap")
                }
                .foregroundStyle(context.wrapsLines.wrappedValue ? theme.accent : .secondary)
            }
            .help(context.wrapsLines.wrappedValue ? "Wrap Lines: On" : "Wrap Lines: Off")
            .accessibilityLabel("Wrap Lines")
            .accessibilityValue(context.wrapsLines.wrappedValue ? "On" : "Off")
        }
    }

    private var indentationMenu: some View {
        // Plain like the syntax picker beside it: a setting, not a state, so no accent.
        Menu { indentationControls } label: {
            HStack(spacing: 4) {
                Text("\(context.indentUsesTabs.wrappedValue ? "Tabs" : "Spaces"): \(context.indentWidth)")
                Image(systemName: "chevron.down").font(.system(size: typography.tiny, weight: .semibold))
            }
        }
        .menuStyle(.button).buttonStyle(EditorStatusButtonStyle()).menuIndicator(.hidden).fixedSize()
        .help("Indentation for this file; existing text is preserved")
    }

    private var indentationControls: some View {
        Group {
            Toggle("Indent Using Tabs", isOn: context.indentUsesTabs)
            Picker("Indent Width", selection: context.storedIndentWidth) {
                ForEach(1...8, id: \.self) { Text(String($0)).tag($0) }
            }
            Divider()
            Button("Use as Default for Other Files", action: context.makeIndentDefault)
        }
    }
}
