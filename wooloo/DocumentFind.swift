import AppKit
import Markdown
import MarkdownView
import SwiftUI

/// VoiceOver names for icon-only controls, taken from their tooltips.
enum SpokenName {
    /// The tooltip without its trailing shortcut hint: "Next Match (⌘G)" is spoken "Next Match".
    static func fromHelp(_ help: String) -> String {
        guard help.hasSuffix(")"), let open = help.range(of: " (", options: .backwards) else { return help }
        return String(help[..<open.lowerBound])
    }
}

extension View {
    /// A picker row chosen by click or Return: one VoiceOver button that says whether it is the
    /// highlighted row and runs `action` when pressed, since a tap gesture alone is not a button.
    func pickerRow(selected: Bool, action: @escaping () -> Void) -> some View {
        contentShape(Rectangle())
            .onTapGesture(perform: action)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { action() }
    }
}

/// A match in rendered Markdown: a range of one `Text` or `InlineCode` node.
struct MarkdownFindMatch {
    let key: String
    let range: Range<Int>
    /// Index of the top-level block that contains it, for scrolling.
    let block: Int
}

/// The preview block to scroll to for the current match.
struct MarkdownFindFocus: Equatable {
    let block: Int
    let match: Int
}

/// Find and replace within one open document, like an editor's ⌘F bar. The source is searched
/// as text; a Markdown preview is searched as the text it renders.
@MainActor
final class DocumentFindModel: ObservableObject {
    enum Target { case source, preview }

    nonisolated static let maximumMatches = 10_000

    @Published var isVisible = false
    @Published var showsReplace = false
    @Published var options = WorkspaceSearchOptions()
    @Published var replacement = ""
    @Published private(set) var sourceMatches: [NSTextCheckingResult] = []
    @Published private(set) var previewMatches: [MarkdownFindMatch] = []
    @Published private(set) var current: Int?
    @Published private(set) var error: String?
    /// Changes when the query field should take focus.
    @Published private(set) var focusRequest = 0
    /// Changes when the current match should be selected and scrolled into view.
    @Published private(set) var revealRequest = 0
    private(set) var target: Target = .source
    private(set) var expression: NSRegularExpression?

    var count: Int { target == .source ? sourceMatches.count : previewMatches.count }
    var isTruncated: Bool { count >= Self.maximumMatches }

    func open(replace: Bool, query: String?) {
        if let query, !query.isEmpty, !query.contains("\n") {
            options.query = options.regex ? NSRegularExpression.escapedPattern(for: query) : query
        }
        isVisible = true
        if replace { showsReplace = true }
        focusRequest += 1
    }

    func close() {
        isVisible = false
        sourceMatches = []
        previewMatches = []
        current = nil
    }

    /// Recomputes matches. With `anchor`, the current match becomes the first one at or after it;
    /// otherwise the current index is kept, so after a replacement it points at the next match.
    func update(text: String, target: Target, anchor: Int?, previewTextNodes: [String]? = nil) {
        self.target = target
        guard isVisible, !options.query.isEmpty else {
            expression = nil
            error = nil
            sourceMatches = []
            previewMatches = []
            current = nil
            return
        }
        do {
            let expression = try WorkspaceSearch.expression(for: options)
            self.expression = expression
            error = nil
            switch target {
            case .source:
                var matches: [NSTextCheckingResult] = []
                expression.enumerateMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) { match, _, stop in
                    guard let match, match.range.length > 0 else { return }
                    matches.append(match)
                    if matches.count >= Self.maximumMatches { stop.pointee = true }
                }
                sourceMatches = matches
                previewMatches = []
            case .preview:
                if let previewTextNodes {
                    var matches: [MarkdownFindMatch] = []
                    for (block, string) in previewTextNodes.enumerated() {
                        expression.enumerateMatches(in: string, range: NSRange(location: 0, length: (string as NSString).length)) { match, _, stop in
                            guard let match, match.range.length > 0 else { return }
                            matches.append(MarkdownFindMatch(key: "notebook-\(block)", range: match.range.location..<NSMaxRange(match.range), block: block))
                            if matches.count >= Self.maximumMatches { stop.pointee = true }
                        }
                        if matches.count >= Self.maximumMatches { break }
                    }
                    previewMatches = matches
                } else { previewMatches = Self.markdownMatches(in: text, expression: expression) }
                sourceMatches = []
            }
        } catch {
            self.expression = nil
            self.error = error.localizedDescription
            sourceMatches = []
            previewMatches = []
        }
        if count == 0 {
            current = nil
        } else if let anchor, target == .source {
            current = sourceMatches.firstIndex { $0.range.location >= anchor } ?? 0
        } else if anchor != nil {
            current = 0
        } else {
            current = min(current ?? 0, count - 1)
        }
    }

    /// The editor's selection, which ⌘G and ⇧⌘G step from in the source; set by the document view.
    var selection: (() -> NSRange?)?

    func move(_ delta: Int) {
        guard count > 0 else { return }
        if target == .source, let selection = selection?(),
           let index = Self.step(delta, from: selection, in: sourceMatches.map(\.range)) {
            current = index
        } else {
            current = ((current ?? (delta > 0 ? -1 : 0)) + delta + count) % count
        }
        revealRequest += 1
    }

    /// The match one step forward or back from `selection`, as an editor's Find Next does: the one
    /// after or before a selected match, otherwise the first that starts at or after the selection's
    /// end, or the last that ends at or before its start, wrapping around the document.
    nonisolated static func step(_ delta: Int, from selection: NSRange, in matches: [NSRange]) -> Int? {
        guard !matches.isEmpty, delta != 0, selection.location != NSNotFound else { return nil }
        let count = matches.count
        if let selected = matches.firstIndex(of: selection) {
            return ((selected + delta) % count + count) % count
        }
        if delta > 0 {
            return matches.firstIndex { $0.location >= NSMaxRange(selection) } ?? 0
        }
        return matches.lastIndex { NSMaxRange($0) <= selection.location } ?? count - 1
    }

    /// Makes the match the editor selected the current one, so the count follows the selection
    /// when ⌘U or ⇧⌘U returns to a match ⌘G stepped to; a selection that is no match keeps it.
    func follow(selection: NSRange) {
        guard target == .source, isVisible,
              let index = sourceMatches.firstIndex(where: { $0.range == selection }), index != current else { return }
        current = index
    }

    func reveal() { revealRequest += 1 }

    /// The replacement text for a source match, expanding `$1` and escapes in regex mode.
    func replacementText(for match: NSTextCheckingResult, in text: String) -> String {
        guard let expression else { return replacement }
        return expression.replacementString(for: match, in: text, offset: 0,
                                            template: WorkspaceSearch.template(replacement, regex: options.regex))
    }

    // MARK: Markdown

    /// Matches in the text MarkdownView renders, in document order. Images, code blocks and HTML
    /// aren't rendered as searchable text and are skipped.
    private static func markdownMatches(in markdown: String, expression: NSRegularExpression) -> [MarkdownFindMatch] {
        var walker = MarkdownFindWalker(expression: expression)
        walker.visit(Document(parsing: markdown))
        return walker.matches
    }
}

private struct MarkdownFindWalker: MarkupWalker {
    let expression: NSRegularExpression
    var matches: [MarkdownFindMatch] = []

    mutating func defaultVisit(_ markup: any Markup) {
        for child in markup.children {
            guard matches.count < DocumentFindModel.maximumMatches else { break }
            visit(child)
        }
    }

    mutating func visitText(_ text: Markdown.Text) { add(text.plainText, of: text) }
    mutating func visitInlineCode(_ inlineCode: InlineCode) { add(inlineCode.code, of: inlineCode) }
    mutating func visitImage(_ image: Markdown.Image) {}

    private mutating func add(_ string: String, of markup: any Markup) {
        guard matches.count < DocumentFindModel.maximumMatches else { return }
        var block: any Markup = markup
        while let parent = block.parent, parent.parent != nil { block = parent }
        let key = MarkdownSearchHighlight.key(for: markup)
        let blockIndex = block.indexInParent
        // Stop within a node too: one paragraph can contain millions of matches.
        // Collect locally because the enumeration closure escapes the mutating self borrow.
        var found: [MarkdownFindMatch] = []
        let remaining = DocumentFindModel.maximumMatches - matches.count
        expression.enumerateMatches(in: string, range: NSRange(location: 0, length: (string as NSString).length)) { match, _, stop in
            guard let match, match.range.length > 0 else { return }
            found.append(MarkdownFindMatch(key: key, range: match.range.location..<NSMaxRange(match.range),
                                          block: blockIndex))
            if found.count >= remaining { stop.pointee = true }
        }
        matches += found
    }
}

/// The space between a find bar's controls.
private let findSpacing: CGFloat = 6

/// The common result counter and navigation for document and terminal searches.
@MainActor
protocol FindNavigation {
    var matchStatus: String { get }
    var canMoveMatch: Bool { get }
    func move(_ delta: Int)
}

extension DocumentFindModel: FindNavigation {
    var canMoveMatch: Bool { count > 0 }
    var matchStatus: String {
        if error != nil { return "Invalid" }
        if options.query.isEmpty { return "" }
        guard count > 0 else { return "No results" }
        let total = isTruncated ? "\(count)+" : "\(count)"
        return current.map { "\($0 + 1) of \(total)" } ?? total
    }
}

struct FindNavigationRow<Model: FindNavigation, Fields: View, Actions: View>: View {
    let model: Model
    /// Why the query cannot be searched, shown under the row.
    var error: String?
    /// How far into the row the query field starts, to line the error up with it.
    var errorInset: CGFloat = 0
    var shortcuts = false
    var nextIsOlder = false
    @ViewBuilder let fields: () -> Fields
    @ViewBuilder let actions: () -> Actions
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row
            if let error {
                Text(error)
                    .font(.system(size: typography.secondary))
                    .foregroundStyle(theme.errorText)
                    .lineLimit(1)
                    .help(error)
                    .padding(.leading, errorInset)
            }
        }
        // Once for each new reason, not for each keystroke that leaves it the same.
        .onChange(of: error, initial: true) { _, error in
            if let error { AccessibilityNotification.Announcement(error).post() }
        }
    }

    private var row: some View {
        HStack(spacing: findSpacing) {
            fields()
            Text(model.matchStatus)
                .font(.system(size: typography.secondary))
                .foregroundStyle(error != nil ? theme.errorText : Color.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .frame(minWidth: 70)
                .help(error ?? "")
            navigationButton(nextIsOlder ? 1 : -1, symbol: "chevron.up",
                             help: nextIsOlder ? "Older Match (Return, ⌘G)" : "Previous Match (⇧⌘G)")
            navigationButton(nextIsOlder ? -1 : 1, symbol: "chevron.down",
                             help: nextIsOlder ? "Newer Match (Shift-Return, ⇧⌘G)" : "Next Match (⌘G)")
            actions()
        }
    }

    private func navigationButton(_ delta: Int, symbol: String, help: String) -> some View {
        Button { model.move(delta) } label: {
            Image(systemName: symbol)
                .font(.system(size: typography.body))
                .frame(width: 24, height: typography.metric(22))
                .foregroundStyle(Color.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcuts ? KeyboardShortcut("g", modifiers: delta > 0 ? .command : [.command, .shift]) : nil)
        .disabled(!model.canMoveMatch)
        .help(help)
        .accessibilityLabel(SpokenName.fromHelp(help))
    }
}

/// The bar under a document's header: query, options, match navigation and, for the source, replace.
struct DocumentFindBar: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    @ObservedObject var model: DocumentFindModel
    let allowsReplace: Bool
    let onReplace: () -> Void
    let onReplaceAll: () -> Void
    /// Puts a cursor on every match in the editor.
    var onSelectAll: (() -> Void)?
    var onClose: (() -> Void)?

    @FocusState private var focusedField: Field?

    private static let iconWidth: CGFloat = 24

    private enum Field { case query, replace }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The query field starts after the replace chevron, when there is one.
            FindNavigationRow(model: model, error: model.error,
                              errorInset: allowsReplace ? Self.iconWidth + findSpacing : 0) {
                if allowsReplace {
                    iconButton(model.showsReplace ? "chevron.down" : "chevron.right",
                               help: "Show or hide replace (⌥⌘F)") {
                        model.showsReplace.toggle()
                        if model.showsReplace { focusedField = .replace }
                    }
                    .accessibilityValue(model.showsReplace ? "Expanded" : "Collapsed")
                }
                field("Find", text: $model.options.query, focus: .query)
                    .onSubmit { model.move(1) }
                toggle("Aa", help: "Match Case", isOn: $model.options.caseSensitive)
                toggle("ab", help: "Match Whole Word", isOn: $model.options.wholeWord, underline: true)
                toggle(".*", help: "Use Regular Expression", isOn: $model.options.regex)
            } actions: {
                if let onSelectAll, allowsReplace {
                    iconButton("text.badge.checkmark", help: "Select All Matches (⌥↩)", action: onSelectAll)
                        .keyboardShortcut(.return, modifiers: .option)
                        .disabled(model.count == 0)
                }
                Button("Done", action: close)
                    .controlSize(.small)
                    .help("Close the find bar (Esc)")
            }
            if allowsReplace && model.showsReplace {
                HStack(spacing: findSpacing) {
                    Color.clear.frame(width: Self.iconWidth, height: 1)
                    field(model.options.regex ? "Replace ($1 inserts a capture group)" : "Replace",
                          text: $model.replacement, focus: .replace)
                        .onSubmit(onReplace)
                    Button("Replace", action: onReplace)
                        .disabled(model.current == nil)
                        .help("Replace the current match and select the next one (↩ in the replace field)")
                    Button("All", action: onReplaceAll)
                        .disabled(model.count == 0)
                        .help("Replace every match; Undo reverts them together")
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .onChange(of: model.focusRequest, initial: true) { _, _ in
            // The shortcut can insert the field or switch panels. Let SwiftUI install it
            // before moving focus away from the previous first responder.
            focusedField = nil
            DispatchQueue.main.async { focusedField = .query }
        }
        .onExitCommand(perform: close)
    }

    private func close() {
        if let onClose { onClose() } else { model.close() }
    }

    private func field(_ prompt: String, text: Binding<String>, focus: Field) -> some View {
        TextField(prompt, text: text)
            .focused($focusedField, equals: focus)
            .textFieldStyle(.plain)
            .font(.system(size: typography.code, design: .monospaced))
            .padding(.horizontal, 8)
            .frame(height: typography.metric(24))
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5)
                .stroke(focus == .query && model.error != nil ? theme.error.opacity(0.7)
                        : (focusedField == focus ? theme.accent.opacity(0.5) : Color.clear)))
    }

    private func toggle(_ label: String, help: String, isOn: Binding<Bool>, underline: Bool = false) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            Text(label)
                .font(.system(size: typography.body, weight: .semibold, design: .monospaced))
                .underline(underline)
                .frame(width: 26, height: typography.metric(22))
                .background(isOn.wrappedValue ? theme.accent.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(isOn.wrappedValue ? theme.accent : Color.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(SpokenName.fromHelp(help))
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: typography.body))
                .frame(width: Self.iconWidth, height: typography.metric(22))
                .foregroundStyle(Color.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(SpokenName.fromHelp(help))
    }
}
