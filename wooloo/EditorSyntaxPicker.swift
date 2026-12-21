import SwiftUI

struct EditorSyntaxPicker: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.editorStatusShortForms) private var shortForms
    let detected: EditorSyntax
    let path: String
    /// False while the document has a line too long to highlight; the syntax still applies to the outline.
    var highlights = true
    @Binding var selection: String?
    @Binding var associationsJSON: String
    @State private var isPresented = false
    @State private var query = ""
    @State private var editsAssociations = false
    @State private var pattern = ""
    @State private var associationSyntax = "properties"

    static let longLineNote = "Syntax highlighting is off: a line is longer than \(EditorSyntaxLimit.maximumLineLength.formatted()) characters."

    private var selected: EditorSyntax? { EditorSyntax.named(selection) }
    private var associations: [SyntaxAssociation] { SyntaxAssociation.decode(associationsJSON) }
    private var choices: [EditorSyntax] {
        EditorSyntax.all.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// The picked syntax, or the detected one marked as such.
    private var buttonTitle: String {
        if let selected { return selected.name }
        return shortForms ? detected.name : "\(detected.name) (detected)"
    }

    /// What VoiceOver reads: the title as the long form has it, so the short form, which drops "(detected)" for room,
    /// still says that the syntax was detected.
    private var accessibleTitle: String {
        let title = selected?.name ?? "\(detected.name) (detected)"
        return highlights ? title : "\(title), no highlighting"
    }

    var body: some View {
        Button {
            query = ""
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(buttonTitle)
                if !highlights { Text("· No Highlighting") }
                Image(systemName: "chevron.down").font(.system(size: typography.tiny, weight: .semibold))
            }
        }
        .buttonStyle(EditorStatusButtonStyle())
        .help(highlights ? "Select the file's syntax or configure file associations" : Self.longLineNote)
        .accessibilityLabel(accessibleTitle)
        .accessibilityIdentifier("editor-syntax-picker")
        .popover(isPresented: $isPresented) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Syntax").font(.system(size: typography.emphasis, weight: .semibold))
                if !highlights {
                    Text(Self.longLineNote)
                        .font(.system(size: typography.caption))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TextField("Search languages", text: $query)
                    .textFieldStyle(.roundedBorder)
                Button {
                    selection = nil
                    isPresented = false
                } label: {
                    Label("\(detected.name) (detected)", systemImage: selected == nil ? "checkmark" : "wand.and.stars")
                }
                .buttonStyle(.plain)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(choices) { syntax in
                            Button {
                                selection = syntax.id
                                isPresented = false
                            } label: {
                                HStack {
                                    Text(syntax.name)
                                    Spacer()
                                    if selected == syntax { Image(systemName: "checkmark") }
                                }
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 220)
                if choices.isEmpty { Text("No matching languages").foregroundStyle(.secondary) }
                Divider()
                Button("File Associations…") {
                    let ext = (path as NSString).pathExtension
                    pattern = ext.isEmpty ? (path as NSString).lastPathComponent : "*.\(ext)"
                    associationSyntax = selected?.id ?? detected.id
                    isPresented = false
                    editsAssociations = true
                }
            }
            .padding(14)
            .frame(width: 290)
        }
        .sheet(isPresented: $editsAssociations) {
            VStack(alignment: .leading, spacing: 14) {
                Text("File Associations").font(.system(size: typography.emphasis, weight: .semibold))
                Text(verbatim: "Apply syntax automatically across Spaces. Use a filename or pattern: *.conf, nginx.conf, or config/**/*.conf.")
                    .foregroundStyle(.secondary)
                TextField("Filename or pattern", text: $pattern)
                Picker("Syntax", selection: $associationSyntax) {
                    ForEach(EditorSyntax.all) { Text($0.name).tag($0.id) }
                }
                HStack {
                    Spacer()
                    Button("Save Association") {
                        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
                        var values = associations.filter { $0.pattern != trimmed }
                        values.append(SyntaxAssociation(pattern: trimmed, syntaxID: associationSyntax))
                        associationsJSON = SyntaxAssociation.encode(values)
                        selection = nil
                        pattern = ""
                    }
                    .disabled(pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Divider()
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(associations) { rule in
                            HStack {
                                Text(rule.pattern).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(EditorSyntax.named(rule.syntaxID)?.name ?? rule.syntaxID).foregroundStyle(.secondary)
                                Button {
                                    associationsJSON = SyntaxAssociation.encode(associations.filter { $0.id != rule.id })
                                } label: { Image(systemName: "trash") }
                                .help("Remove association for \(rule.pattern)")
                                .accessibilityLabel("Remove Association for \(rule.pattern)")
                            }
                        }
                        if associations.isEmpty { Text("No custom associations").foregroundStyle(.secondary) }
                    }
                }
                .frame(height: 150)
                HStack {
                    Text("Specific patterns take priority. Manual syntax choices override associations.")
                        .font(.system(size: typography.caption)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Done") { editsAssociations = false }.keyboardShortcut(.defaultAction)
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding(20)
            .frame(width: 500)
        }
    }
}
