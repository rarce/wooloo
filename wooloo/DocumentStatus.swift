import SwiftUI

/// What a document's `error` came from, which decides what its banner says and offers.
enum WorkspaceDocumentErrorSource: Equatable {
    /// Reading the file or diff.
    case load
    case save
    /// Overwrite was answered about a version of the file that is no longer the one on disk.
    case changedAgain
}

/// A file over the byte limit; its size is known only on this Mac, where it costs one attribute read.
struct WorkspaceOversizedFile: Equatable {
    var bytes: Int?
}

/// The one thing an error banner offers to do about its error.
enum DocumentErrorAction: Equatable {
    case saveAgain
    case tryAgain

    var title: String {
        switch self {
        case .saveAgain: return "Save Again"
        case .tryAgain: return "Try Again"
        }
    }
}

extension WorkspaceDocument {
    /// Never read, so there is nothing to show but why.
    var failedToOpen: Bool {
        !isLoading && !isUntitled && !isBinary && version == nil && error != nil
    }

    /// The folder the header shows before the file name; none at the Space's root.
    var breadcrumbFolder: String? {
        guard !isUntitled else { return nil }
        let folder = (path as NSString).deletingLastPathComponent
        return folder.isEmpty || folder == "." ? nil : folder
    }

    /// The largest file of this kind that is opened.
    var openByteLimit: Int {
        if isPDF { return WorkspacePDF.maximumFileBytes }
        if isImage { return WorkspaceImage.maximumFileBytes }
        return WorkspaceFiles.fileByteLimit(for: path)
    }

    private static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private var openLimit: String {
        "\(Self.size(openByteLimit)), the most wooloo \(isPDF || isImage ? "previews" : "opens for editing")."
    }

    /// What happened, for the view shown instead of a document that could not be opened.
    var loadFailureHeadline: String {
        let source = location.isLocal ? "" : " from \(location.machineLabel)"
        if kind != .file { return "The changes to \(title) could not be loaded\(source)." }
        guard oversizedFile != nil else { return "\(title) could not be opened\(source)." }
        let place = location.isLocal ? "" : " on \(location.machineLabel)"
        return "\(title)\(place) is larger than \(openLimit)"
    }

    var loadFailureDetail: String? {
        guard let oversizedFile else { return error }
        var sentences: [String] = []
        // A file barely over the limit rounds to the limit itself, which would read as a mistake.
        if let bytes = oversizedFile.bytes, Self.size(bytes) != Self.size(openByteLimit) {
            sentences.append("It is \(Self.size(bytes)).")
        }
        if !location.isLocal { sentences.append("It cannot be opened in a local application.") }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// The banner over a document's contents about its last failed load or save, if any.
    var errorBannerMessage: String? {
        guard let error, !isErrorDismissed, !isLoading, !isBinary, !failedToOpen else { return nil }
        switch errorSource {
        case .changedAgain:
            return error
        case .save:
            let reason = error == WorkspaceFileError.tooLargeMessage
                ? "it is larger than \(Self.size(WorkspaceFiles.fileByteLimit(for: path))), the most wooloo saves."
                : error
            return "\(title) was not saved: \(reason)"
        case .load:
            let reason = oversizedFile == nil ? error : "it is now larger than \(openLimit)"
            return "\(title) was not reloaded: \(reason)"
        }
    }

    var errorAction: DocumentErrorAction? {
        guard errorBannerMessage != nil else { return nil }
        switch errorSource {
        // Saving again asks about the newer file; the disk banner already offers Compare.
        case .changedAgain, .save: return canSave && !isSaving ? .saveAgain : nil
        // Reading again replaces unsaved edits; only the disk banner offers that, and it asks.
        case .load: return isDirty ? nil : .tryAgain
        }
    }

    /// Sets or clears the error, showing its banner even if an earlier one was closed.
    mutating func report(_ message: String?, from source: WorkspaceDocumentErrorSource) {
        error = message
        errorSource = source
        isErrorDismissed = false
    }
}

/// A warning across the top of a document: what happened, what can be done about it and, when it
/// can be put away, a close button. VoiceOver announces it when it appears or its message changes.
struct DocumentBanner<Actions: View>: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let message: String
    var onClose: (() -> Void)?
    /// An icon-only Help button on the message's own line, in each layout and not among `actions`: it adds no row. It takes
    /// its ~28 pt inside the layout it belongs to, so at most the "beside" layout gives way to "below" slightly wider; had
    /// it sat outside `ViewThatFits`, every layout would be measured 28 pt narrower and a banner could fall from one row
    /// of buttons to three (#482).
    var onHelp: (() -> Void)?
    /// The glyph before the message: the warning triangle, or what a strip of the editor's own kind uses.
    var symbol = "exclamationmark.triangle.fill"
    /// The close button's help and VoiceOver label, for a banner whose close means something more particular.
    var closeHelp = "Close this message"
    var closeLabel = "Close Message"
    /// Whether VoiceOver is told when it appears; off where something else announces what it says.
    var announces = true
    @ViewBuilder var actions: Actions

    @ViewBuilder private var helpButton: some View {
        if let onHelp {
            Button(action: onHelp) {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: typography.tiny))
                    .frame(width: typography.metric(20), height: typography.metric(20))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(EditorHelp.title)
            .accessibilityLabel("Help")
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(theme.warning)
                .accessibilityHidden(true)
            // Buttons beside the message, below it, or stacked, as the panel's width allows.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        text.frame(minWidth: typography.metric(220), idealWidth: typography.metric(220),
                                   maxWidth: .infinity, alignment: .leading)
                        helpButton
                    }
                    HStack(spacing: 8) { actions }.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        // An ideal width the row can offer, so the message wraps over the buttons in one row.
                        text.frame(minWidth: 0, idealWidth: typography.metric(220), maxWidth: .infinity, alignment: .leading)
                        helpButton
                    }
                    HStack(spacing: 8) { actions }.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        text.frame(maxWidth: .infinity, alignment: .leading)
                        helpButton
                    }
                    actions
                }
            }
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: typography.tiny))
                        .frame(width: typography.metric(20), height: typography.metric(20))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(closeHelp)
                .accessibilityLabel(closeLabel)
            }
        }
        .font(.system(size: typography.body))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(theme.warning.opacity(0.12))
        .onAppear { if announces { AccessibilityNotification.Announcement(message).post() } }
        .onChange(of: message) { _, message in if announces { AccessibilityNotification.Announcement(message).post() } }
    }

    private var text: some View {
        Text(message)
            .lineLimit(4)
            .fixedSize(horizontal: false, vertical: true)
            .help(message)
    }
}

/// The banner's main button (#480 N7): the theme's accent as a fill, whatever the window's state. The system's
/// `.borderedProminent` turns gray in a window that is not key, which is how the banner reads in the snapshots and
/// beside a terminal that has the keyboard.
struct DocumentProminentButtonStyle: ButtonStyle {
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    @Environment(\.isEnabled) private var isEnabled

    /// Black or white, whichever reads better on the accent.
    static func foreground(on accent: NSColor) -> NSColor {
        let black = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        return WoolooTheme.contrastRatio(accent, black) >= WoolooTheme.contrastRatio(accent, white) ? black : white
    }

    func makeBody(configuration: Configuration) -> some View {
        let accent = NSColor(theme.accent)
        configuration.label
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(Color(nsColor: Self.foreground(on: accent)))
            .background(theme.accent.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 6))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 6))
    }
}
