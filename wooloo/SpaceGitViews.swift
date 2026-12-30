import SwiftUI

/// How old a Git state is, in words.
enum SpaceGitAge {
    /// "As of 14:32", with the day when it isn't today; nil while the state is current or was never read.
    static func text(_ freshness: SpaceGitFreshness, now: Date = Date()) -> String? {
        switch freshness {
        case .current, .failed(_, since: nil): nil
        case .late(let date), .failed(_, since: let date?):
            "As of " + date.formatted(date: Calendar.current.isDate(date, inSameDayAs: now) ? .omitted : .abbreviated, time: .shortened)
        }
    }
}

/// Dimmed text, not transparency, keeps an old state above the contrast floor.
struct SpaceGitDim: ViewModifier {
    let isOld: Bool

    func body(content: Content) -> some View {
        if isOld { content.dimForeground() } else { content }
    }
}

/// How far a branch is from its upstream.
struct SpaceGitDivergence: Equatable {
    let ahead: Int
    let behind: Int

    init(ahead: Int, behind: Int) {
        self.ahead = ahead
        self.behind = behind
    }

    init(_ status: WorkspaceBranchStatus) { self.init(ahead: status.ahead, behind: status.behind) }

    init(_ status: HerdrGitStatus) {
        self.init(ahead: Int(clamping: status.ahead), behind: Int(clamping: status.behind))
    }

    /// In words, for the tooltip and VoiceOver.
    var text: String? { SidebarSpaceCopy.gitDivergence(ahead: UInt64(max(0, ahead)), behind: UInt64(max(0, behind))) }
}

/// Follows the Git state of one row of the list of Spaces, without ever causing a read.
@MainActor
final class SpaceGitWatch: ObservableObject {
    @Published private(set) var live: SpaceGitDivergence?
    private let store: SpaceGitStore
    private var lease: SpaceGitLease?

    init(store: SpaceGitStore? = nil) { self.store = store ?? .shared }

    func follow(_ location: WorkspaceFileLocation?) {
        guard lease?.location.gitKey != location?.gitKey else { return }
        lease?.release()
        lease = location.map { store.lease($0, onlyWatches: true) { [weak self] in self?.update() } }
        update()
    }

    private func update() {
        let next = lease?.liveStatus.map(SpaceGitDivergence.init)
        if next != live { live = next }
    }
}

/// A row of the list with the ↑↓ of its Space: those Explorer shows while a window keeps them up to date, so that both
/// always agree, and Herdr's otherwise. A change redraws this row alone.
struct SpaceGitRow<Content: View>: View {
    let location: WorkspaceFileLocation?
    let herdr: HerdrGitStatus?
    @ViewBuilder let content: (SpaceGitDivergence?) -> Content
    @StateObject private var watch = SpaceGitWatch()

    var body: some View {
        content(watch.live ?? herdr.map(SpaceGitDivergence.init))
            .onChange(of: location?.gitKey, initial: true) { _, _ in watch.follow(location) }
            .onDisappear { watch.follow(nil) }
            .onAppear { watch.follow(location) }
    }
}
