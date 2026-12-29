import Foundation

/// One check of a pull request: a GitHub Actions job, or a status that another service reports.
struct WorkspaceGitHubCheck: Equatable, Identifiable, Sendable {
    /// In the order of the list: what needs someone comes first.
    enum Result: Int, Sendable { case failed, running, passed }

    let id: String
    let name: String
    let result: Result
    var url: URL? = nil

    /// The checks of a `statusCheckRollup`, failed ones first. A job that ran again is there once per run: the last one counts.
    static func checks(in rollup: [Reading]) -> [WorkspaceGitHubCheck] {
        var latest: [String: Reading] = [:]
        var order: [String] = []
        for reading in rollup {
            if let seen = latest[reading.id] {
                if reading.start >= seen.start { latest[reading.id] = reading }
            } else {
                latest[reading.id] = reading
                order.append(reading.id)
            }
        }
        let checks = order.compactMap { latest[$0]?.check }
        return [Result.failed, .running, .passed].flatMap { result in checks.filter { $0.result == result } }
    }

    /// As `gh` gives it: a check run has a status and a conclusion, a commit status only a state.
    struct Reading: Decodable, Sendable {
        var name: String?
        var context: String?
        var workflowName: String?
        var status: String?
        var conclusion: String?
        var state: String?
        var startedAt: String?
        var detailsUrl: String?
        var targetUrl: String?

        fileprivate var id: String { (workflowName ?? "") + "|" + (name ?? context ?? "") }

        /// ISO dates sort as text. One that has not started has the year 1 and is the newest.
        fileprivate var start: String {
            guard let startedAt, !startedAt.hasPrefix("0001") else { return "9999" }
            return startedAt
        }

        fileprivate var check: WorkspaceGitHubCheck {
            let link = (detailsUrl ?? targetUrl).flatMap(URL.init(string:))
            return WorkspaceGitHubCheck(id: id, name: name ?? context ?? "Check", result: result,
                                        url: link?.scheme == "https" && link?.host != nil ? link : nil)
        }

        private var result: Result {
            if let status, status != "COMPLETED" { return .running }
            switch conclusion.flatMap({ $0.isEmpty ? nil : $0 }) ?? state ?? "" {
            case "SUCCESS", "NEUTRAL", "SKIPPED": return .passed
            case "PENDING", "EXPECTED", "": return .running
            default: return .failed
            }
        }
    }
}

/// What keeps a pull request from being merged, or that nothing does: the one thing its row says.
struct WorkspacePullRequestStatus: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case conflicts, failed(Int), changesRequested, running, draft, needsReview, behind, blocked, ready, passed, open
    }

    /// How a state is drawn. Each one has its own shape, so none is told by its color alone.
    enum Mark: Equatable { case failed, warning, running, draft, waiting, ready }

    let state: State
    let isDraft: Bool
    /// GitHub had not worked out yet whether it can be merged.
    var isUnsettled = false

    init(checks: [WorkspaceGitHubCheck], mergeState: String?, review: String?, isDraft: Bool) {
        self.isDraft = isDraft
        isUnsettled = mergeState == "UNKNOWN"
        let failed = checks.filter { $0.result == .failed }.count
        state = if mergeState == "DIRTY" { .conflicts }
            else if failed > 0 { .failed(failed) }
            else if review == "CHANGES_REQUESTED" { .changesRequested }
            else if checks.contains(where: { $0.result == .running }) { .running }
            else if isDraft { .draft }
            else if review == "REVIEW_REQUIRED" { .needsReview }
            else {
                switch mergeState {
                case "CLEAN", "HAS_HOOKS": .ready
                case "BEHIND": .behind
                case "BLOCKED": .blocked
                default: checks.isEmpty ? .open : .passed
                }
            }
    }

    var text: String {
        let words = switch state {
        case .conflicts: "Has conflicts"
        case .failed(let count): count == 1 ? "1 check failed" : "\(count) checks failed"
        case .changesRequested: "Changes requested"
        case .running: "Checks running"
        case .draft: "Draft"
        case .needsReview: "Needs review"
        case .behind: "Behind its base branch"
        case .blocked: "Merge blocked"
        case .ready: "Ready to merge"
        case .passed: "Checks passed"
        case .open: "Open"
        }
        return isDraft && state != .draft ? "Draft · " + words : words
    }

    var mark: Mark {
        switch state {
        case .failed: .failed
        case .conflicts, .changesRequested: .warning
        case .running: .running
        case .draft: .draft
        case .needsReview, .behind, .blocked, .open: .waiting
        case .ready, .passed: .ready
        }
    }

    var hasFailedChecks: Bool { if case .failed = state { true } else { false } }
}

/// One entry of `gh pr list` with the fields that take long to answer, read after the list is on screen.
struct WorkspacePullRequestReading: Decodable, Sendable {
    let number: Int
    var isDraft: Bool?
    var mergeStateStatus: String?
    var reviewDecision: String?
    var statusCheckRollup: [WorkspaceGitHubCheck.Reading]?

    static let fields = "number,isDraft,mergeStateStatus,reviewDecision,statusCheckRollup"

    var status: WorkspacePullRequestStatus {
        WorkspacePullRequestStatus(checks: WorkspaceGitHubCheck.checks(in: statusCheckRollup ?? []),
                                   mergeState: mergeStateStatus, review: reviewDecision, isDraft: isDraft == true)
    }
}
