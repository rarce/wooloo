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

struct WorkspaceGitHubLabel: Decodable, Equatable, Sendable {
    let name: String
    /// Six hexadecimal digits, as GitHub gives them.
    var color: String?

    var colorValue: UInt32? { color.flatMap { $0.count == 6 ? UInt32($0, radix: 16) : nil } }
}

struct WorkspaceGitHubItem: Decodable, Identifiable, Equatable, Sendable {
    struct Author: Decodable, Equatable, Sendable { let login: String }
    struct Reference: Decodable, Equatable, Sendable { let number: Int }
    let number: Int
    let title: String
    let url: String
    let author: Author?
    var isDraft: Bool?
    var createdAt: Date?
    var labels: [WorkspaceGitHubLabel]?
    var closedByPullRequestsReferences: [Reference]?
    var headRefName: String?
    /// The branch is in a fork, so one here with the same name is another branch.
    var isCrossRepository: Bool?
    var id: Int { number }

    /// The newest pull request that closes this issue.
    var linkedPullRequest: Int? { closedByPullRequestsReferences?.map(\.number).max() }

    func isFrom(branch: String?) -> Bool {
        guard let branch, let headRefName else { return false }
        return headRefName == branch && isCrossRepository != true
    }

    var browserURL: URL? {
        guard let url = URL(string: url), url.scheme == "https", url.host != nil else { return nil }
        return url
    }
}

struct WorkspaceGitHubDetail: Decodable, Sendable {
    let item: WorkspaceGitHubItem
    let body: String
    let state: String
    /// Only of a pull request.
    let change: WorkspaceGitHubChange?
    let checks: [WorkspaceGitHubCheck]

    /// "Open", "Draft", "Merged" or "Closed".
    var stateName: String { state == "OPEN" && item.isDraft == true ? "Draft" : state.capitalized }

    private enum CodingKeys: String, CodingKey { case body, state, statusCheckRollup }

    init(from decoder: Decoder) throws {
        item = try WorkspaceGitHubItem(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        body = try container.decode(String.self, forKey: .body)
        state = try container.decode(String.self, forKey: .state)
        change = try? WorkspaceGitHubChange(from: decoder)
        let rollup = try container.decodeIfPresent([WorkspaceGitHubCheck.Reading].self, forKey: .statusCheckRollup)
        checks = WorkspaceGitHubCheck.checks(in: rollup ?? [])
    }
}

/// What a pull request would merge, and where.
struct WorkspaceGitHubChange: Decodable, Equatable, Sendable {
    let headRefName: String
    let baseRefName: String
    let additions: Int
    let deletions: Int
    let changedFiles: Int
}

enum WorkspaceGitHubKind: String, CaseIterable, Sendable {
    case issues, prs
    static let listLimit = 50
    var noun: String { self == .issues ? "issues" : "pull requests" }
    var icon: String { self == .issues ? "circle.dotted" : "arrow.triangle.pull" }
    private var subcommand: String { self == .issues ? "issue" : "pr" }

    private var itemFields: String {
        "number,title,url,author,createdAt," + (self == .prs ? "isDraft,headRefName,isCrossRepository" : "labels")
    }

    /// What an older gh does not know, or a token may not be allowed to read. Without it there is still something to show.
    private var extraListFields: String { self == .prs ? "" : ",closedByPullRequestsReferences" }
    private var extraDetailFields: String { self == .prs ? ",statusCheckRollup" : ",closedByPullRequestsReferences" }

    func arguments(extra: Bool = true) -> [String] {
        list(itemFields + (extra ? extraListFields : ""))
    }

    func detailArguments(_ number: Int, extra: Bool = true) -> [String] {
        let fields = itemFields + ",body,state" + (self == .prs ? ",baseRefName,additions,deletions,changedFiles" : "")
        return [subcommand, "view", String(number), "--json", fields + (extra ? extraDetailFields : "")]
    }

    static let statusArguments = WorkspaceGitHubKind.prs.list(WorkspacePullRequestReading.fields)

    private func list(_ fields: String) -> [String] {
        [subcommand, "list", "--state", "open", "--limit", String(Self.listLimit), "--json", fields]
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
        let data = try withoutExtraFieldsIfRefused { extra in
            try WorkspaceFiles.shell(command(kind.arguments(extra: extra) + ["--repo", repository.url]), at: location, limit: 512_000)
        }
        return try itemDecoder.decode([WorkspaceGitHubItem].self, from: data)
    }

    /// The checks and the merge state of the open pull requests. GitHub takes seconds to answer it for a full list, so
    /// it is read after the list itself.
    static func statuses(repository: WorkspaceGitHubRepository,
                         at location: WorkspaceFileLocation) throws -> [Int: WorkspacePullRequestStatus] {
        let data = try WorkspaceFiles.shell(command(WorkspaceGitHubKind.statusArguments + ["--repo", repository.url]),
                                           at: location, limit: 8_000_000, timeout: 60)
        let readings = try JSONDecoder().decode([WorkspacePullRequestReading].self, from: data)
        return Dictionary(readings.map { ($0.number, $0.status) }, uniquingKeysWith: { first, _ in first })
    }

    static func withoutExtraFieldsIfRefused<Value>(_ read: (_ extra: Bool) throws -> Value) throws -> Value {
        do { return try read(true) } catch {
            let text = error.localizedDescription.lowercased()
            guard text.contains("unknown json field") || text.contains("resource not accessible") else { throw error }
            return try read(false)
        }
    }

    static func detail(_ kind: WorkspaceGitHubKind, number: Int, repository: WorkspaceGitHubRepository,
                       at location: WorkspaceFileLocation) throws -> WorkspaceGitHubDetail {
        let data = try withoutExtraFieldsIfRefused { extra in
            try WorkspaceFiles.shell(command(kind.detailArguments(number, extra: extra) + ["--repo", repository.url]),
                                     at: location, limit: 1_000_000)
        }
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

    /// The machine as a sentence names it.
    static func machineName(_ location: WorkspaceFileLocation) -> String { location.isLocal ? "this Mac" : location.machineLabel }

    static func needsSignIn(_ error: Error) -> Bool {
        let text = error.localizedDescription.lowercased()
        guard !text.contains("wool_gh_"), !text.contains("rate limit") else { return false }
        return text.contains("auth login") || text.contains("authentication") || text.contains("401") || text.contains("bad credentials")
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
        if needsSignIn(error) {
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
    /// gh has no account on the Space's machine. Kept while Try Again loads, so what it says does not blink.
    @Published private(set) var needsSignIn = false
    @Published private(set) var isLoading = false
    @Published private(set) var kind: WorkspaceGitHubKind?
    @Published private(set) var context: String?
    /// The last answer is a list, even one with nothing open, so that going from issues to pull requests keeps the height.
    /// Kept while something else loads, so the panel changes height once, when it knows.
    @Published private(set) var hasList = false
    /// An issue or pull request is open over the list.
    @Published var showsDetail = false
    var needsRoom: Bool { hasList || showsDetail }
    private var generation = UUID()
    private var repositories: [String: WorkspaceGitHubRepository] = [:]
    private var cache: [String: [WorkspaceGitHubItem]] = [:]
    /// Of the pull requests of `statusKey`, a repository in a context.
    @Published private var statuses: [Int: WorkspacePullRequestStatus] = [:]
    /// The last read of the statuses failed.
    @Published private(set) var statusesFailed = false
    private var statusKey: String?
    private var statusCache: [String: [Int: WorkspacePullRequestStatus]] = [:]
    private var statusRequest = UUID()

    typealias RepositoryLoader = @Sendable (WorkspaceFileLocation) async throws -> WorkspaceGitHubRepository
    typealias ItemsLoader = @Sendable (WorkspaceFileLocation, WorkspaceGitHubKind, WorkspaceGitHubRepository) async throws -> [WorkspaceGitHubItem]
    typealias StatusLoader = @Sendable (WorkspaceFileLocation, WorkspaceGitHubRepository) async throws -> [Int: WorkspacePullRequestStatus]
    private let loadRepository: RepositoryLoader
    private let loadItems: ItemsLoader
    private let readStatuses: StatusLoader

    convenience init() {
        self.init(loadRepository: { location in
            try await WorkspaceFiles.blocking(at: location) { try WorkspaceGitHub.repository(at: location) }
        }, loadItems: { location, kind, repository in
            try await WorkspaceFiles.blocking(at: location) { try WorkspaceGitHub.items(kind, repository: repository, at: location) }
        }, loadStatuses: { location, repository in
            try await WorkspaceFiles.blocking(at: location) { try WorkspaceGitHub.statuses(repository: repository, at: location) }
        })
    }

    init(loadRepository: @escaping RepositoryLoader, loadItems: @escaping ItemsLoader,
         loadStatuses: @escaping StatusLoader = { _, _ in [:] }) {
        self.loadRepository = loadRepository
        self.loadItems = loadItems
        readStatuses = loadStatuses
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
        if context != key { repository = nil; items = nil; unavailableReason = nil; needsSignIn = false }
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
            if repositories.count >= 12, repositories[key] == nil { repositories.removeAll(); cache.removeAll(); statusCache.removeAll() }
            repositories[key] = repo
            repository = repo
            unavailableReason = nil
            needsSignIn = false
            let cacheKey = key + "|" + repo.url + "|" + kind.rawValue
            items = cache[cacheKey]
            if refresh {
                // Keep the visible rows for error recovery, but re-read both
                // lists before reusing them with the newly fetched totals.
                cache = cache.filter { !$0.key.hasPrefix(key + "|") }
                statusCache = statusCache.filter { !$0.key.hasPrefix(key + "|") }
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
            self.error = WorkspaceGitHub.message(for: error, machine: WorkspaceGitHub.machineName(location))
            needsSignIn = WorkspaceGitHub.needsSignIn(error)
            unavailableReason = WorkspaceGitHub.unavailableReason(for: error)
            settleRoom()
        }
    }

    /// Reads the checks and the merge state of the pull requests of the repository that `load` found. A failure keeps what
    /// was read before and never touches the list.
    func loadStatuses(_ location: WorkspaceFileLocation?, refresh: Bool = false) async {
        guard let location, let repository, let key = currentStatusKey, context == Self.contextKey(location) else { return }
        let request = UUID()
        statusRequest = request
        if statusKey != key {
            statusKey = key
            statuses = [:]
            statusesFailed = false
        }
        if let known = statusCache[key] {
            if statuses != known { statuses = known }
            if !refresh { return }
        }
        guard repository.count(.prs) != 0 else {
            if !statuses.isEmpty { statuses = [:] }
            return
        }
        do {
            let read = try await readStatuses(location, repository)
            guard !Task.isCancelled, statusRequest == request, currentStatusKey == key else { return }
            statusCache[key] = read
            if statuses != read { statuses = read }
            if statusesFailed { statusesFailed = false }
        } catch {
            guard !Task.isCancelled, statusRequest == request, currentStatusKey == key else { return }
            statusesFailed = true
        }
    }

    private var currentStatusKey: String? {
        guard let context, let repository else { return nil }
        return context + "|" + repository.url
    }

    /// Of the pull requests on screen: never another repository's, whose numbers may be the same.
    private var shownStatuses: [Int: WorkspacePullRequestStatus] { statusKey == currentStatusKey ? statuses : [:] }

    func status(of item: WorkspaceGitHubItem) -> WorkspacePullRequestStatus? { shownStatuses[item.number] }

    var failedPullRequests: Int { shownStatuses.values.filter(\.hasFailedChecks).count }
    var hasRunningChecks: Bool { shownStatuses.values.contains { $0.state == .running } }
    /// GitHub works out whether a pull request can be merged when it is asked, and has the answer moments later.
    var hasUnsettledStatuses: Bool { shownStatuses.values.contains(where: \.isUnsettled) }

    private func settleRoom() {
        let list = items != nil
        if hasList != list { hasList = list }
    }
}

/// The height of the GITHUB section under Explorer: half the column, or as dragged, for a list, also an empty one;
/// what it says needs for everything else (a sign-in, an error, folded), so the files keep the rest (#585).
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
    /// The branch checked out in the Space, whose pull request goes first.
    var branch: String?
    /// The last tab chosen in any window; each window then keeps its own.
    @State var selectedTab = UserDefaults.standard.string(forKey: Self.tabKey) ?? "issues"
    private static let tabKey = "GitHubTab"
    /// How often the checks are read again while any runs.
    private static let checksInterval = Duration.seconds(60)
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
                        .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .help(isCollapsed ? "Show GitHub" : "Hide GitHub")
                    if !isCollapsed, let repository = shownRepository {
                        Text(verbatim: repository.nameWithOwner)
                            .font(.system(size: typography.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .help(repository.url)
                    }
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
                if isCollapsed, model.failedPullRequests > 0 {
                    let failed = model.failedPullRequests == 1 ? "1 pull request has failed checks"
                        : "\(model.failedPullRequests) pull requests have failed checks"
                    Image(systemName: "xmark")
                        .font(.system(size: typography.tiny, weight: .semibold))
                        .foregroundStyle(theme.errorText)
                        .help(failed)
                        .accessibilityLabel(failed)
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
        .onChange(of: selectedTab) { _, tab in UserDefaults.standard.set(tab, forKey: Self.tabKey) }
        .task(id: loadKey) {
            let forceRefresh = reload != appliedReload || (unavailableReason != nil && refreshVersion != appliedRefresh)
            appliedReload = reload
            appliedRefresh = refreshVersion
            await model.load(location, kind: kind, refresh: forceRefresh, includeItems: !isCollapsed)
            guard !Task.isCancelled, model.error == nil, isCollapsed || kind == .prs else { return }
            await model.loadStatuses(location, refresh: forceRefresh)
            await followChecks()
        }
    }

    /// Reads the statuses again while any of them is about to change. It ends with the task of the view: another Space,
    /// another tab or closing the panel stops it.
    private func followChecks() async {
        if model.hasUnsettledStatuses {
            guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
            await model.loadStatuses(location, refresh: true)
        }
        while model.hasRunningChecks {
            guard (try? await Task.sleep(for: Self.checksInterval)) != nil else { return }
            // A hidden or fully covered app asks GitHub for nothing.
            if NSApp.occlusionState.contains(.visible) { await model.loadStatuses(location, refresh: true) }
        }
    }

    private var shownRepository: WorkspaceGitHubRepository? {
        model.context == location.map(WorkspaceGitHubModel.contextKey) ? model.repository : nil
    }

    @ViewBuilder private var list: some View {
        if let location, model.needsSignIn, model.items == nil, model.context == WorkspaceGitHubModel.contextKey(location) {
            signIn(on: WorkspaceGitHub.machineName(location))
        } else {
            VStack(alignment: .leading, spacing: 0) {
                PanelTabStrip(tabs: tabs, selection: $selectedTab, keepsTitles: true)
                Divider()
                content
            }
        }
    }

    /// Nothing here signs in: gh does it, in a terminal of that machine.
    private func signIn(on machine: String) -> some View {
        let command = "gh auth login"
        return VStack(alignment: .leading, spacing: 8) {
            Text("Sign in to GitHub on \(machine) to see its issues and pull requests.")
                .font(.system(size: typography.secondary))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text(verbatim: command).font(typography.swiftUICodeFont).lineLimit(1).textSelection(.enabled)
                Spacer(minLength: 0)
                Button { AppActions.copy(command) } label: {
                    Image(systemName: "doc.on.doc").font(.system(size: typography.caption))
                        .frame(minWidth: 22, minHeight: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Copy Command")
                .accessibilityLabel("Copy Command")
            }
            .padding(.leading, 8).padding(.trailing, 2).padding(.vertical, 2)
            .background(theme.fieldBackground, in: RoundedRectangle(cornerRadius: 5))
            Button("Try Again") { reload += 1 }.controlSize(.small).disabled(model.isLoading)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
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
                                let own = kind == .prs ? items.filter { $0.isFrom(branch: branch) } : []
                                if own.isEmpty {
                                    ForEach(items) { row($0) }
                                } else {
                                    group("This branch")
                                    ForEach(own) { row($0) }
                                    if own.count < items.count {
                                        group("Other open")
                                        ForEach(items.filter { !$0.isFrom(branch: branch) }) { row($0) }
                                    }
                                }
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

    private func group(_ title: String) -> some View {
        Text(title)
            .font(.system(size: typography.caption, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 11).padding(.top, 9).padding(.bottom, 1)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ item: WorkspaceGitHubItem) -> some View {
        Button {
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true, let url = item.browserURL {
                NSWorkspace.shared.open(url)
            } else {
                selectedItem = item
            }
        } label: {
            WorkspaceGitHubRow(item: item, kind: kind, status: model.status(of: item), statusIsUnavailable: model.statusesFailed)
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

    private var detail: WorkspaceGitHubDetail? { try? result?.get() }
    private var displayedItem: WorkspaceGitHubItem { detail?.item ?? item }

    /// The branch and the size of a pull request.
    private func summary(of change: WorkspaceGitHubChange) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                symbol("arrow.triangle.branch")
                Text(verbatim: change.headRefName).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Text(verbatim: "→ " + change.baseRefName).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
            }
            .help("\(change.headRefName) into \(change.baseRefName)")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(change.headRefName) into \(change.baseRefName)")
            HStack(spacing: 7) {
                symbol("plusminus")
                Text(change.changedFiles == 1 ? "1 file" : "\(change.changedFiles.formatted()) files")
                WorkspaceLineCountLabel(additions: change.additions, deletions: change.deletions)
            }
        }
        .font(.system(size: typography.secondary))
        .monospacedDigit()
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: typography.caption)).foregroundStyle(.secondary)
            .frame(width: typography.caption + 1).accessibilityHidden(true)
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
            .font(.system(size: typography.secondary))
            .padding(.horizontal, 11)
            .frame(height: typography.metric(32))
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(displayedItem.title)
                            .font(.system(size: typography.emphasis, weight: .semibold))
                            .textSelection(.enabled)
                        WorkspaceGitHubItemMetadata(item: displayedItem, state: detail?.stateName)
                        if kind == .issues, displayedItem.linkedPullRequest != nil || displayedItem.labels?.isEmpty == false {
                            WorkspaceGitHubPills(pullRequest: displayedItem.linkedPullRequest, labels: displayedItem.labels ?? [])
                        }
                        if let change = detail?.change { summary(of: change) }
                    }
                    Divider().padding(.horizontal, -11)
                    if let checks = detail?.checks, !checks.isEmpty {
                        WorkspaceGitHubChecks(checks: checks)
                        Divider().padding(.horizontal, -11)
                    }
                    switch result {
                    case .success(let detail):
                        if detail.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("No description.").foregroundStyle(.secondary)
                        } else {
                            WorkspaceGitHubBody(markdown: detail.body, itemURL: detail.item.browserURL)
                        }
                    case .failure(let error):
                        Text(WorkspaceGitHub.message(for: error, machine: WorkspaceGitHub.machineName(location)))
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
        .markdownFontGroup(MarkdownDocumentFonts(size: typography.body, headings: MarkdownDocumentFonts.panelHeadings))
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
