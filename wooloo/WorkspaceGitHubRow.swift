import SwiftUI

/// An issue or a pull request in the list: its title, its number, author and age, and a line with what is particular to it.
struct WorkspaceGitHubRow: View {
    let item: WorkspaceGitHubItem
    let kind: WorkspaceGitHubKind
    /// Nil until it is read; its line is there from the start, so the rows below never move.
    var status: WorkspacePullRequestStatus?
    /// It could not be read.
    var statusIsUnavailable = false
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.title).font(.system(size: typography.body)).lineLimit(2)
            WorkspaceGitHubItemMetadata(item: item)
            if kind == .prs {
                WorkspacePullRequestStatusLine(status: status, isDraft: item.isDraft == true, isUnavailable: statusIsUnavailable)
            } else if item.linkedPullRequest != nil || item.labels?.isEmpty == false {
                WorkspaceGitHubPills(pullRequest: item.linkedPullRequest, labels: item.labels ?? []).padding(.top, 2)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isHovering ? theme.rowHover : .clear)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
}

/// "#604 · rarce", and how long ago it was opened. An open one also says its state there.
struct WorkspaceGitHubItemMetadata: View {
    let item: WorkspaceGitHubItem
    var state: String?
    @Environment(\.locale) private var locale
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        HStack(spacing: 5) {
            Text(verbatim: "#\(item.number)").fontWeight(.semibold).foregroundStyle(theme.accentText).fixedSize()
            if let author = item.author?.login, !author.isEmpty {
                Text("·").accessibilityHidden(true)
                Text(author).lineLimit(1).help("Opened by \(author)").accessibilityLabel("by \(author)")
            }
            if let state {
                Text("·").accessibilityHidden(true)
                Text(state).fixedSize()
            }
            Spacer(minLength: 4)
            if let date = item.createdAt {
                let opened = "Opened " + date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))
                Text(HistoryText.age(of: date, at: Date())).fixedSize().help(opened).accessibilityLabel(opened)
            }
        }
        .font(.system(size: typography.caption))
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }
}

struct WorkspacePullRequestStatusLine: View {
    var status: WorkspacePullRequestStatus?
    var isDraft = false
    var isUnavailable = false
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        HStack(spacing: 5) {
            if let mark = status?.mark ?? (isDraft ? .draft : nil) { WorkspaceGitHubMark(mark: mark) }
            Text(status?.text ?? (isDraft ? "Draft" : isUnavailable ? "Status unavailable" : " "))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .font(.system(size: typography.caption))
        .frame(minHeight: typography.metric(12))
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch status?.mark {
        case .failed: theme.errorText
        case .warning: theme.warningText
        case .ready: theme.successText
        default: .secondary
        }
    }
}

/// A state as a shape: a cross, a tick, a dot while checks run, and rings for what waits.
struct WorkspaceGitHubMark: View {
    let mark: WorkspacePullRequestStatus.Mark
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        Group {
            switch mark {
            case .failed: Image(systemName: "xmark").foregroundStyle(theme.errorText)
            case .warning: Image(systemName: "exclamationmark.triangle").foregroundStyle(theme.warningText)
            case .ready: Image(systemName: "checkmark").foregroundStyle(theme.successText)
            case .running: Circle().fill(theme.vcsText(.modified)).frame(width: 7, height: 7)
            case .waiting: Circle().strokeBorder(.secondary, lineWidth: 1.3).frame(width: 8, height: 8)
            case .draft:
                Circle().strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1.2, dash: [2, 1.6])).frame(width: 9, height: 9)
            }
        }
        .font(.system(size: typography.tiny, weight: .semibold))
        .frame(width: typography.caption + 1)
        .accessibilityHidden(true)
    }
}

/// The pull request that closes an issue, and the issue's labels, on one line: the labels that do not fit are counted.
struct WorkspaceGitHubPills: View {
    var pullRequest: Int?
    let labels: [WorkspaceGitHubLabel]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array(stride(from: labels.count, through: 2, by: -1)), id: \.self) { line(showing: $0) }
            line(showing: min(labels.count, 1), truncates: true)
        }
        .help(labels.map(\.name).joined(separator: ", "))
    }

    private func line(showing count: Int, truncates: Bool = false) -> some View {
        HStack(spacing: 4) {
            if let pullRequest {
                WorkspaceGitHubPill(text: "#\(pullRequest)", icon: WorkspaceGitHubKind.prs.icon)
                    .fixedSize()
                    .help("Pull request #\(pullRequest) closes this issue")
                    .accessibilityLabel("Closed by pull request \(pullRequest)")
            }
            ForEach(labels.prefix(count), id: \.name) { label in
                WorkspaceGitHubPill(text: label.name, dot: label.colorValue)
                    .fixedSize(horizontal: !truncates, vertical: true)
                    .accessibilityLabel("Label \(label.name)")
            }
            if labels.count > count {
                WorkspaceGitHubPill(text: "+\(labels.count - count)").fixedSize()
                    .accessibilityLabel("\(labels.count - count) more labels")
            }
        }
    }
}

/// A neutral capsule. A label's color on GitHub is only a dot: it can be any color, so text or a fill in it would not read
/// in every theme, and a red "bug" would look like a failed check.
struct WorkspaceGitHubPill: View {
    let text: String
    var icon: String?
    var dot: UInt32?
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: typography.tiny)) }
            if let dot {
                Circle().fill(WoolooTheme.color(dot))
                    .overlay { Circle().strokeBorder(Color.primary.opacity(0.35), lineWidth: 0.5) }
                    .frame(width: 7, height: 7)
            }
            Text(verbatim: text).lineLimit(1)
        }
        .font(.system(size: typography.caption))
        .monospacedDigit()
        .padding(.horizontal, 7)
        .frame(height: typography.metric(14))
        // Over the text color, not a surface of the theme: some themes have theirs almost as dark as the panel.
        .background(Color.primary.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .ignore)
    }
}

/// The checks of a pull request by name, the failed ones first; a click opens a check's log on GitHub.
struct WorkspaceGitHubChecks: View {
    let checks: [WorkspaceGitHubCheck]
    @State private var showsAll = false
    @Environment(\.woolooTypography) private var typography

    /// How many are listed before "Show All".
    static let shown = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Checks").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(checks.filter { $0.result == .passed }.count) of \(checks.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .accessibilityLabel("\(checks.filter { $0.result == .passed }.count) of \(checks.count) passed")
            }
            ForEach(showsAll ? checks : Array(checks.prefix(Self.shown))) { check in
                if let url = check.url {
                    Button { NSWorkspace.shared.open(url) } label: { row(check) }
                        .buttonStyle(.plain)
                        .help(check.name + " · Open on GitHub")
                } else {
                    row(check).help(check.name)
                }
            }
            if !showsAll, checks.count > Self.shown {
                Button("Show All \(checks.count)") { showsAll = true }.buttonStyle(.link)
            }
        }
        .font(.system(size: typography.secondary))
    }

    private func row(_ check: WorkspaceGitHubCheck) -> some View {
        HStack(spacing: 7) {
            WorkspaceGitHubMark(mark: check.result == .failed ? .failed : check.result == .running ? .running : .ready)
            Text(verbatim: check.name).lineLimit(1)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(check.name + ", " + (check.result == .failed ? "failed" : check.result == .running ? "running" : "passed"))
    }
}
