import AppKit
import Markdown
import MarkdownView
import SwiftUI
import struct SwiftUI.Text

struct WorkspaceGitHubRepository: Decodable, Equatable, Sendable {
    let nameWithOwner: String
    let url: String
    let hasIssuesEnabled: Bool
    struct Count: Decodable, Equatable, Sendable { let totalCount: Int }
    var issues: Count? = nil
    var pullRequests: Count? = nil

    func truncatedTotal(for kind: WorkspaceGitHubKind, showing shown: Int) -> Int? {
        guard shown == WorkspaceGitHubKind.listLimit, let total = count(kind), total > shown else { return nil }
        return total
    }

    func openListURL(_ kind: WorkspaceGitHubKind) -> URL? {
        guard let base = URL(string: url), base.scheme == "https", base.host != nil else { return nil }
        let path = kind == .issues ? "issues" : "pulls"
        let query = kind == .issues ? "is:issue is:open" : "is:pr is:open"
        return base.appendingPathComponent(path).appending(queryItems: [URLQueryItem(name: "q", value: query)])
    }

    func count(_ kind: WorkspaceGitHubKind) -> Int? {
        kind == .issues ? (hasIssuesEnabled ? issues?.totalCount : 0) : pullRequests?.totalCount
    }
}

struct WorkspaceGitHubItem: Decodable, Identifiable, Equatable, Sendable {
    struct Author: Decodable, Equatable, Sendable { let login: String }
    let number: Int
    let title: String
    let url: String
    let author: Author?
    var isDraft: Bool?
    var createdAt: Date?
    var id: Int { number }

    var browserURL: URL? {
        guard let url = URL(string: url), url.scheme == "https", url.host != nil else { return nil }
        return url
    }
}

struct WorkspaceGitHubDetail: Decodable, Sendable {
    let item: WorkspaceGitHubItem
    let body: String
    let state: String

    private enum CodingKeys: String, CodingKey { case body, state }

    init(from decoder: Decoder) throws {
        item = try WorkspaceGitHubItem(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        body = try container.decode(String.self, forKey: .body)
        state = try container.decode(String.self, forKey: .state)
    }
}

enum WorkspaceGitHubKind: String, CaseIterable, Sendable {
    case issues, prs
    static let listLimit = 50
    var noun: String { self == .issues ? "issues" : "pull requests" }
    var icon: String { self == .issues ? "circle.dotted" : "arrow.triangle.pull" }
    private var subcommand: String { self == .issues ? "issue" : "pr" }

    private var itemFields: String {
        "number,title,url,author,createdAt" + (self == .prs ? ",isDraft" : "")
    }

    var arguments: [String] {
        [subcommand, "list", "--state", "open", "--limit", String(Self.listLimit), "--json", itemFields]
    }

    func detailArguments(_ number: Int) -> [String] {
        [subcommand, "view", String(number), "--json", itemFields + ",body,state"]
    }
}

/// GitHub reads run on the Space's host using that host's existing gh credentials. All command
/// arguments are quoted individually for the shared local/SSH transport; no login is launched.
enum WorkspaceGitHub {
    static func command(_ arguments: [String]) -> String {
        """
        export GH_PROMPT_DISABLED=1 GH_PAGER=cat
        gh_path=$(command -v gh 2>/dev/null)
        if [ -z "$gh_path" ]; then
            for candidate in /opt/homebrew/bin/gh /usr/local/bin/gh "$HOME/.local/bin/gh"; do
                if [ -x "$candidate" ]; then gh_path=$candidate; break; fi
            done
        fi
        if [ -z "$gh_path" ]; then echo 'WOOL_GH_MISSING' >&2; exit 127; fi
        "$gh_path" \(arguments.map(WorkspaceFiles.quote).joined(separator: " "))
        """
    }

    static func repository(at location: WorkspaceFileLocation) throws -> WorkspaceGitHubRepository {
        let preflight = """
        git rev-parse --git-dir >/dev/null 2>&1 || { echo 'WOOL_GH_NO_REPOSITORY' >&2; exit 3; }
        [ -n "$(git remote)" ] || { echo 'WOOL_GH_NO_REMOTE' >&2; exit 3; }
        """
        let data = try WorkspaceFiles.shell(preflight + "\n" + command([
            "repo", "view", "--json", "nameWithOwner,url,hasIssuesEnabled,issues,pullRequests"
        ]), at: location, limit: 64_000)
        return try JSONDecoder().decode(WorkspaceGitHubRepository.self, from: data)
    }

    static func items(_ kind: WorkspaceGitHubKind, repository: WorkspaceGitHubRepository,
                      at location: WorkspaceFileLocation) throws -> [WorkspaceGitHubItem] {
        let data = try WorkspaceFiles.shell(command(kind.arguments + ["--repo", repository.url]),
                                           at: location, limit: 512_000)
        return try itemDecoder.decode([WorkspaceGitHubItem].self, from: data)
    }

    static func detail(_ kind: WorkspaceGitHubKind, number: Int, repository: WorkspaceGitHubRepository,
                       at location: WorkspaceFileLocation) throws -> WorkspaceGitHubDetail {
        let data = try WorkspaceFiles.shell(command(kind.detailArguments(number) + ["--repo", repository.url]),
                                           at: location, limit: 512_000)
        return try itemDecoder.decode(WorkspaceGitHubDetail.self, from: data)
    }

    private static var itemDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// A short reason when GitHub cannot apply to this Space at all, so retrying cannot help
    /// until the repository changes: shown in the section header instead of an empty panel.
    static func unavailableReason(for error: Error) -> String? {
        let text = error.localizedDescription.lowercased()
        if text.contains("wool_gh_no_repository") { return "Not a Git repository" }
        if text.contains("wool_gh_no_remote") { return "No GitHub remote" }
        if text.contains("not a github") || text.contains("none of the git remotes") { return "Not on GitHub" }
        return nil
    }

    static func message(for error: Error, machine: String) -> String {
        let text = error.localizedDescription.lowercased()
        if text.contains("wool_gh_missing") { return "Install GitHub CLI (gh) on \(machine), then retry." }
        if text.contains("wool_gh_no_repository") { return "This Space is not a Git repository." }
        if text.contains("wool_gh_no_remote") { return "This repository has no GitHub remote." }
        if text.contains("not a github") || text.contains("none of the git remotes") {
            return "This repository is not hosted on GitHub."
        }
        if text.contains("rate limit") { return "GitHub's request limit was reached. Retry after the limit resets." }
        if text.contains("auth login") || text.contains("authentication") || text.contains("401") || text.contains("bad credentials") {
            return "Sign in with gh auth login on \(machine), then retry."
        }
        if text.contains("403") || text.contains("404") || text.contains("could not resolve to a repository") {
            return "GitHub did not allow access to this repository. Check gh permissions on \(machine)."
        }
        return "Could not reach GitHub from \(machine). Check the connection and gh authentication, then retry."
    }
}

@MainActor
final class WorkspaceGitHubModel: ObservableObject {
    @Published private(set) var repository: WorkspaceGitHubRepository?
    @Published private(set) var items: [WorkspaceGitHubItem]?
    @Published private(set) var error: String?
    /// Set when GitHub does not apply to this Space (see `WorkspaceGitHub.unavailableReason`).
    @Published private(set) var unavailableReason: String?
    @Published private(set) var isLoading = false
    @Published private(set) var kind: WorkspaceGitHubKind?
    @Published private(set) var context: String?
    /// The last answer has rows to list. Kept while something else loads, so the panel changes height once, when it knows.
    @Published private(set) var hasRows = false
    /// An issue or pull request is open over the list.
    @Published var showsDetail = false
    var needsRoom: Bool { hasRows || showsDetail }
    private var generation = UUID()
    private var repositories: [String: WorkspaceGitHubRepository] = [:]
    private var cache: [String: [WorkspaceGitHubItem]] = [:]

    typealias RepositoryLoader = @Sendable (WorkspaceFileLocation) async throws -> WorkspaceGitHubRepository
    typealias ItemsLoader = @Sendable (WorkspaceFileLocation, WorkspaceGitHubKind, WorkspaceGitHubRepository) async throws -> [WorkspaceGitHubItem]
    private let loadRepository: RepositoryLoader
    private let loadItems: ItemsLoader

    init(loadRepository: @escaping RepositoryLoader = { location in
        try await WorkspaceFiles.blocking(at: location) { try WorkspaceGitHub.repository(at: location) }
    }, loadItems: @escaping ItemsLoader = { location, kind, repository in
        try await WorkspaceFiles.blocking(at: location) {
            try WorkspaceGitHub.items(kind, repository: repository, at: location)
        }
    }) {
        self.loadRepository = loadRepository
        self.loadItems = loadItems
    }

    static func contextKey(_ location: WorkspaceFileLocation) -> String {
        location.identity + "|" + (location.machine?.target ?? "local")
    }

    func load(_ location: WorkspaceFileLocation?, kind: WorkspaceGitHubKind, refresh: Bool = false, includeItems: Bool = true) async {
        let request = UUID()
        generation = request
        self.kind = kind
        let key = location.map(Self.contextKey)
        // Keep an unavailable reason while reloading the same Space so the section does not flash open.
        if context != key { repository = nil; items = nil; unavailableReason = nil }
        context = key
        error = nil
        guard let location, let key else { isLoading = false; settleRoom(); return }
        let previous = repositories[key]
        repository = previous
        items = previous.flatMap { cache[key + "|" + $0.url + "|" + kind.rawValue] }
        if items != nil { settleRoom() }
        if !refresh, previous != nil, (!includeItems || items != nil) { isLoading = false; return }
        isLoading = true
        defer { if generation == request { isLoading = false } }
        do {
            let repo: WorkspaceGitHubRepository
            if !refresh, let previous { repo = previous }
            else { repo = try await loadRepository(location) }
            guard !Task.isCancelled, generation == request else { return }
            // Bound the cache; host and Space identity isolate credentials and repository changes.
            if repositories.count >= 12, repositories[key] == nil { repositories.removeAll(); cache.removeAll() }
            repositories[key] = repo
            repository = repo
            unavailableReason = nil
            let cacheKey = key + "|" + repo.url + "|" + kind.rawValue
            items = cache[cacheKey]
            if refresh {
                // Keep the visible rows for error recovery, but re-read both
                // lists before reusing them with the newly fetched totals.
                cache = cache.filter { !$0.key.hasPrefix(key + "|") }
                if !includeItems { items = nil }
            }
            guard includeItems else { return }
            if kind == .issues, !repo.hasIssuesEnabled { items = []; settleRoom(); return }
            let entries = try await loadItems(location, kind, repo)
            guard !Task.isCancelled, generation == request else { return }
            items = entries
            cache[cacheKey] = entries
            settleRoom()
        } catch {
            guard !Task.isCancelled, generation == request else { return }
            self.error = WorkspaceGitHub.message(for: error, machine: location.machineLabel)
            unavailableReason = WorkspaceGitHub.unavailableReason(for: error)
            settleRoom()
        }
    }

    private func settleRoom() {
        let rows = items?.isEmpty == false
        if hasRows != rows { hasRows = rows }
    }
}

/// The height of the GITHUB section under Explorer: half the column, or as dragged, for a list; what it says needs for
/// everything else (nothing open, a sign-in, an error, folded), so the files keep the rest (#585).
enum GitHubPanelHeight: Equatable {
    /// Out of view: GitHub does not apply to the Space.
    case none
    case content
    case shared

    static let minimumList = 160.0
    static let minimumExplorer = 190.0

    init(applies: Bool, folded: Bool, needsRoom: Bool) {
        self = !applies ? .none : folded || !needsRoom ? .content : .shared
    }

    /// Nil is the content's own height. A column too short for both minimums is the list's down to its minimum.
    func height(in column: Double, chosen: Double?) -> Double? {
        switch self {
        case .none: 0
        case .content: nil
        case .shared:
            min(max(chosen ?? column / 2, Self.minimumList), max(column - Self.minimumExplorer, Self.minimumList))
        }
    }
}

struct WorkspaceGitHubView: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let location: WorkspaceFileLocation?
    @Binding var isCollapsed: Bool
    @StateObject var model = WorkspaceGitHubModel()
    /// Explorer's explicit refresh count.
    var refreshVersion = 0
    @State var selectedTab = "issues"
    @State private var reload = 0
    @State private var appliedReload = 0
    @State private var appliedRefresh = 0
    @State private var selectedItem: WorkspaceGitHubItem?

    private var kind: WorkspaceGitHubKind { WorkspaceGitHubKind(rawValue: selectedTab) ?? .issues }
    /// Explorer's refresh checks again a Space GitHub did not apply to, which may have a remote now.
    private var loadKey: String {
        "\(location.map(WorkspaceGitHubModel.contextKey) ?? "none")|\(selectedTab)|\(isCollapsed)|\(reload)"
            + (unavailableReason != nil ? "|\(refreshVersion)" : "")
    }

    private func count(_ kind: WorkspaceGitHubKind) -> Int? {
        guard model.context == location.map(WorkspaceGitHubModel.contextKey) else { return nil }
        return model.repository?.count(kind)
    }

    private var tabs: [PanelTab] {
        PanelTab.github.map { tab in
            PanelTab(id: tab.id, title: tab.title, icon: tab.icon,
                     count: WorkspaceGitHubKind(rawValue: tab.id).flatMap { count($0) })
        }
    }

    /// Why GitHub does not apply to the shown Space, if it does not; the section then stays a
    /// single header line with the reason, and Refresh checks again.
    private var unavailableReason: String? {
        model.context == location.map(WorkspaceGitHubModel.contextKey) ? model.unavailableReason : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                if let unavailableReason {
                    // Nothing to expand: a plain label, not a disabled (dimmed) toggle.
                    Text("GITHUB").tracking(0.7)
                        .font(.system(size: typography.secondary, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(unavailableReason)
                        .font(.system(size: typography.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(model.error ?? unavailableReason)
                } else {
                    Button { isCollapsed.toggle() } label: {
                        HStack(spacing: 7) {
                            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                .font(.system(size: typography.tiny, weight: .semibold))
                            Text("GITHUB").tracking(0.7)
                        }
                        .font(.system(size: typography.secondary, weight: .semibold))
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(isCollapsed ? "Show GitHub" : "Hide GitHub")
                }
                Spacer(minLength: 0)
                ForEach(WorkspaceGitHubKind.allCases, id: \.rawValue) { kind in
                    if isCollapsed, let count = count(kind) {
                        Label(count.formatted(), systemImage: kind.icon)
                            .font(.system(size: typography.caption))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .help("\(count) open \(kind.noun)")
                            .accessibilityLabel("\(count) open \(kind.noun)")
                    }
                }
                Button { reload += 1 } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: typography.secondary))
                        .opacity(model.isLoading ? 0 : 1)
                        .overlay { if model.isLoading { ProgressView().controlSize(.mini) } }
                }
                .buttonStyle(.plain)
                .disabled(model.isLoading || location == nil)
                .help("Refresh GitHub")
                .accessibilityLabel("Refresh GitHub")
            }
            .padding(.horizontal, 11)
            .frame(height: typography.metric(35))
            if !isCollapsed && unavailableReason == nil {
                Divider()
                let showsDetail = selectedItem != nil
                // Keep the list laid out so Back returns to its current scroll position.
                list
                    .opacity(showsDetail ? 0 : 1)
                    .allowsHitTesting(!showsDetail)
                    .accessibilityHidden(showsDetail)
                    .disabled(showsDetail)
                    .overlay {
                        if let selectedItem, let location, let repository = model.repository,
                           model.context == WorkspaceGitHubModel.contextKey(location), model.kind == kind {
                            WorkspaceGitHubDetailView(item: selectedItem, kind: kind, repository: repository,
                                                      location: location, reload: reload) { self.selectedItem = nil }
                                .id(selectedItem.url)
                        }
                    }
            }
        }
        .background(theme.sidebarBackground)
        .onChange(of: location.map(WorkspaceGitHubModel.contextKey)) { _, _ in selectedItem = nil }
        .onChange(of: model.repository?.url) { _, _ in selectedItem = nil }
        .onChange(of: selectedItem != nil) { _, shown in model.showsDetail = shown }
        .task(id: loadKey) {
            let forceRefresh = reload != appliedReload || (unavailableReason != nil && refreshVersion != appliedRefresh)
            appliedReload = reload
            appliedRefresh = refreshVersion
            await model.load(location, kind: kind, refresh: forceRefresh, includeItems: !isCollapsed)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelTabStrip(tabs: tabs, selection: $selectedTab, prefersTitles: true)
            Divider()
            if model.context == location.map(WorkspaceGitHubModel.contextKey), let repository = model.repository {
                Text(repository.nameWithOwner)
                    .font(.system(size: typography.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .help(repository.url)
            }
            content
        }
    }

    @ViewBuilder private var content: some View {
        if location == nil {
            hint("Select a Space to browse GitHub.")
        } else if model.context != location.map(WorkspaceGitHubModel.contextKey) || model.kind != kind || (model.isLoading && model.items == nil) {
            ProgressView().controlSize(.small).padding(11)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if let error = model.error {
                    VStack(alignment: .leading, spacing: 5) {
                        if model.items != nil { Text("Showing previous results").fontWeight(.medium) }
                        Text(error)
                        Button("Retry") { reload += 1 }.controlSize(.small).disabled(model.isLoading)
                    }
                    .font(.system(size: typography.caption))
                    .foregroundStyle(.secondary)
                    .padding(11)
                }
                if kind == .issues && model.repository?.hasIssuesEnabled == false {
                    hint("Issues are disabled for this repository.")
                } else if let items = model.items {
                    if items.isEmpty { hint("No open \(kind.noun).") }
                    else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(items) { item in row(item) }
                                if let repository = model.repository,
                                   let total = repository.truncatedTotal(for: kind, showing: items.count) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("\(items.count) of \(total) open \(kind.noun)")
                                            .foregroundStyle(.secondary)
                                        if let url = repository.openListURL(kind) {
                                            Link("View all on GitHub", destination: url)
                                        }
                                    }
                                    .font(.system(size: typography.caption))
                                    .padding(11)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: typography.body)).foregroundStyle(.secondary)
            .padding(11).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func row(_ item: WorkspaceGitHubItem) -> some View {
        Button {
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true, let url = item.browserURL {
                NSWorkspace.shared.open(url)
            } else {
                selectedItem = item
            }
        } label: {
            WorkspaceRevisionSummary(title: item.title) {
                WorkspaceGitHubItemMetadata(item: item)
            }
        }
        .buttonStyle(.plain)
        .help("View #\(item.number) · ⌘-click to open in browser")
        .contextMenu {
            Button("Open in Browser", systemImage: "arrow.up.right.square") {
                if let url = item.browserURL { NSWorkspace.shared.open(url) }
            }
            Button("Copy URL", systemImage: "doc.on.doc") { AppActions.copy(item.url) }
        }
    }
}

private struct WorkspaceGitHubItemMetadata: View {
    @Environment(\.locale) private var locale
    let item: WorkspaceGitHubItem

    var body: some View {
        WorkspaceRevisionMetadata(reference: "#\(item.number)", author: item.author?.login,
                                  relativeDate: item.createdAt?.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(locale)),
                                  absoluteDate: item.createdAt.map { "Opened " + $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)) },
                                  isDraft: item.isDraft == true)
    }
}

struct WorkspaceGitHubDetailView: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let item: WorkspaceGitHubItem
    let kind: WorkspaceGitHubKind
    let repository: WorkspaceGitHubRepository
    let location: WorkspaceFileLocation
    let reload: Int
    let onBack: () -> Void

    @State private var result: Result<WorkspaceGitHubDetail, Error>?
    @State private var retry = 0

    private var displayedItem: WorkspaceGitHubItem {
        if case .success(let detail) = result { return detail.item }
        return item
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(action: onBack) {
                    Label(kind == .issues ? "Issues" : "Pull Requests", systemImage: "chevron.left")
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.accent)
                Spacer()
                if let url = displayedItem.browserURL {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .buttonStyle(.plain)
                    .help("Open in Browser")
                    .accessibilityLabel("Open in Browser")
                }
            }
            .font(.system(size: typography.body, weight: .medium))
            .padding(11)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(displayedItem.title)
                        .font(.system(size: typography.emphasis, weight: .semibold))
                        .textSelection(.enabled)
                    WorkspaceGitHubItemMetadata(item: displayedItem)
                    Divider()
                    switch result {
                    case .success(let detail):
                        Text(detail.state.capitalized)
                            .font(.system(size: typography.caption, weight: .semibold))
                            .foregroundStyle(.secondary)
                        if detail.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("No description.").foregroundStyle(.secondary)
                        } else {
                            WorkspaceGitHubBody(markdown: detail.body, itemURL: detail.item.browserURL)
                        }
                    case .failure(let error):
                        Text(WorkspaceGitHub.message(for: error, machine: location.machineLabel))
                            .foregroundStyle(.secondary)
                        Button("Retry") { retry += 1 }
                            .controlSize(.small)
                    case nil:
                        ProgressView("Loading details…").controlSize(.small)
                    }
                }
                .font(.system(size: typography.body))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(11)
            }
        }
        .task(id: [reload, retry]) {
            result = nil
            do {
                let detail = try await WorkspaceFiles.blocking(at: location) {
                    try WorkspaceGitHub.detail(kind, number: item.number, repository: repository, at: location)
                }
                if !Task.isCancelled { result = .success(detail) }
            } catch {
                if !Task.isCancelled { result = .failure(error) }
            }
        }
    }
}

private struct WorkspaceGitHubBody: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let markdown: String
    let itemURL: URL?

    var body: some View {
        MarkdownReader(markdown) { parsed in
            var discussion = parsed
            var rewriter = GitHubDiscussionMarkdown(itemURL: itemURL)
            discussion.document = rewriter.rewrite(parsed.document)
            return MarkdownView(discussion)
        }
        .markdownLazyBlocks()
        .markdownFontGroup(MarkdownDocumentFonts(size: typography.body))
        .markdownElementRenderer(.image(GitHubDiscussionImage(), urlScheme: "https"))
        .markdownElementRenderer(.image(GitHubDiscussionImage(), urlScheme: "http"))
        .foregroundStyle(theme.text)
        .tint(theme.accent, for: .link)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            guard let target = URL(string: url.relativeString, relativeTo: itemURL)?.absoluteURL,
                  ["http", "https"].contains(target.scheme?.lowercased()), target.host != nil else { return .discarded }
            return .systemAction(target)
        })
    }
}

private struct GitHubDiscussionImage: MarkdownImageRenderer {
    func makeBody(configuration: Configuration) -> some View {
        GitHubDiscussionAttachment(url: configuration.url, alternativeText: configuration.alternativeText)
    }
}

/// Opening a discussion never contacts attachment hosts. A reader can load each image explicitly.
private struct GitHubDiscussionAttachment: View {
    let url: URL
    let alternativeText: String?
    @State private var requestedURL: URL?

    var body: some View {
        if requestedURL == url {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit().accessibilityLabel(alternativeText ?? "Image")
                case .empty:
                    ProgressView("Loading image…").controlSize(.small)
                default:
                    Text("Couldn’t load image.").foregroundStyle(.secondary)
                }
            }
        } else if let host = url.host {
            VStack(alignment: .leading, spacing: 3) {
                if let alternativeText {
                    Text(verbatim: alternativeText).foregroundStyle(.secondary)
                }
                Button {
                    requestedURL = url
                } label: {
                    Label("Load image from \(host)", systemImage: "photo")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.link)
                .help("Load image from \(host)")
            }
        }
    }
}

/// Discussion bodies preserve single line breaks. Keep remote HTML out of the document
/// preview's WebKit renderer, and omit the comments used as authoring hints in issue templates.
struct GitHubDiscussionMarkdown: MarkupRewriter {
    let itemURL: URL?

    mutating func rewrite(_ document: Markdown.Document) -> Markdown.Document {
        Markdown.Document(document.children.compactMap { visit($0) as? BlockMarkup })
    }

    func visitSoftBreak(_ softBreak: SoftBreak) -> Markup? { LineBreak() }

    func visitImage(_ image: Markdown.Image) -> Markup? {
        var image = image
        image.source = image.source.flatMap { source in
            guard let url = URL(string: source, relativeTo: itemURL)?.absoluteURL,
                  var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil else { return nil }
            components.scheme = scheme
            return components.url?.absoluteString
        }
        return image
    }

    func visitInlineHTML(_ html: InlineHTML) -> Markup? {
        if html.rawHTML.hasPrefix("<!--") { return nil }
        if ["<br>", "<br/>", "<br />"].contains(html.rawHTML.lowercased()) { return LineBreak() }
        return Markdown.Text(html.rawHTML)
    }

    mutating func visitHTMLBlock(_ html: HTMLBlock) -> Markup? {
        var suffix = html.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
        guard suffix.hasPrefix("<!--") else { return Paragraph(Markdown.Text(html.rawHTML)) }
        repeat {
            guard let end = suffix.range(of: "-->") else { return nil }
            suffix = suffix[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        } while suffix.hasPrefix("<!--")
        // CommonMark keeps the rest of the closing line in the HTML block.
        return Markdown.Document(parsing: suffix).child(at: 0).flatMap { visit($0) }
    }
}
