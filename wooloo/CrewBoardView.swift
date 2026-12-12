import SwiftUI

struct CrewBoard: Decodable, Sendable {
    enum State: String, Decodable { case ready, invalid, missing, noManifest, wiki }
    struct Session: Decodable {
        let role, state, now: String
        let next: [String]
        let note, updatedAt: String?
    }
    struct Owner: Decodable { let urgent, beforeMain, optional: [String] }
    struct Activity: Decodable { let at, text: String }
    struct Content: Decodable {
        let updatedAt: String
        let sessions: [Session]
        let owner: Owner
        let recent: [Activity]
    }
    let state: State
    let path, watchPath, activityPath, writer, error: String?
    let content: Content?
}

@MainActor
final class CrewBoardModel: ObservableObject {
    @Published private(set) var manifestVersion = 0
    @Published private(set) var board: CrewBoard?
    @Published private(set) var lastRead: Date?
    @Published private(set) var message: String?
    @Published private(set) var crew: String?

    private final class Root {
        var watcher: WorkspaceFileWatcher?
        var files: Set<String> = []
        var directories: Set<String> = []
        var board: CrewReply?
        var inspect: CrewReply?
        var revision = 0
    }
    private var roots: [String: Root] = [:]
    private var aliases: [String: String] = [:]
    private var read: (() async throws -> CrewReply)?
    private var pending: Task<Void, Never>?
    private var again = false
    private var generation = 0
    private var activeRoot: String?
    private(set) var identity: [String]?

    private func key(_ identity: [String]?) -> String? {
        guard let path = identity?.last else { return nil }
        let pathKey = WorkspaceFileWatcher.canonicalPath(path)
        return aliases[pathKey] ?? pathKey
    }

    func start(identity: [String]? = nil, read: @escaping () async throws -> CrewReply) {
        generation += 1
        pending?.cancel()
        pending = nil
        again = false
        self.identity = identity
        activeRoot = key(identity)
        self.read = read
        board = nil
        lastRead = nil
        message = nil
        crew = nil
        if let key = key(identity), let cached = roots[key]?.board {
            publish(cached)
        } else {
            refresh()
        }
    }

    func stop() {
        generation += 1
        pending?.cancel()
        pending = nil
        read = nil
        activeRoot = nil
        again = false
        for root in roots.values { root.watcher?.stop() }
        roots = [:]
        aliases = [:]
    }

    /// Resolve the existing ancestor too: Foundation can spell a missing /private path as
    /// /tmp or /var, whereas FSEvents always uses the filesystem's canonical spelling.
    private func canonicalFile(_ path: String) -> String {
        var ancestor = path
        var missing: [String] = []
        while ancestor != "/" && !FileManager.default.fileExists(atPath: ancestor) {
            missing.append((ancestor as NSString).lastPathComponent)
            ancestor = (ancestor as NSString).deletingLastPathComponent
        }
        return missing.reversed().reduce(WorkspaceFileWatcher.canonicalPath(ancestor)) {
            ($0 as NSString).appendingPathComponent($1)
        }
    }

    /// Board and roster share canonical roots and continuous coverage, including worktrees.
    /// Installing SinceNow coverage always requires a second read to close the initial gap.
    private func cover(_ reply: CrewReply, requested: [String]?) -> (Root, Bool) {
        let rootPath = WorkspaceFileWatcher.canonicalPath(reply.root)
        if let path = requested?.last { aliases[WorkspaceFileWatcher.canonicalPath(path)] = rootPath }
        let root = roots[rootPath] ?? Root()
        roots[rootPath] = root
        let manifest = canonicalFile((rootPath as NSString).appendingPathComponent(".herdr/crew.toml"))
        var files = Set([manifest])
        if let path = reply.board?.watchPath ?? reply.board?.path { files.insert(canonicalFile(path)) }
        if let log = reply.board?.activityPath { files.insert(canonicalFile(log)) }
        // An inspect response has no board; preserve the board's existing coverage.
        if reply.board == nil || (reply.board?.state == .invalid && reply.board?.watchPath == nil && reply.board?.path == nil) {
            files.formUnion(root.files)
        }
        let directories = Set(files.map { file in
            var directory = URL(fileURLWithPath: file).deletingLastPathComponent()
            while directory.path != rootPath && directory.path != "/"
                    && !FileManager.default.fileExists(atPath: directory.path) {
                directory.deleteLastPathComponent()
            }
            return directory.path
        })
        guard root.watcher == nil || root.files != files || root.directories != directories else { return (root, false) }
        let replacingCoverage = root.watcher != nil
        root.watcher?.stop()
        root.files = files
        root.directories = directories
        root.board = nil
        root.inspect = nil
        root.revision += 1
        let caseSensitive = (try? URL(fileURLWithPath: rootPath).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) == true
        root.watcher = WorkspaceFileWatcher(paths: Array(directories)) { [weak self, weak root] events in
            guard let self, let root else { return }
            let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
            guard events.contains(where: { event in
                event.requiresRescan || root.files.contains { path in
                    path.compare(event.path, options: options) == .orderedSame ||
                        path.range(of: event.path + "/", options: options.union(.anchored)) != nil
                }
            }) else { return }
            root.revision += 1
            root.board = nil
            root.inspect = nil
            if events.contains(where: { event in
                event.requiresRescan || manifest.compare(event.path, options: options) == .orderedSame ||
                    manifest.range(of: event.path + "/", options: options.union(.anchored)) != nil
            }) { self.manifestVersion += 1 }
            if self.activeRoot == rootPath { self.refresh() }
        }
        if replacingCoverage { manifestVersion += 1 }
        return (root, root.watcher != nil)
    }

    func inspect(identity: [String], read: () async throws -> CrewReply) async throws -> CrewReply {
        try await Task.sleep(for: .milliseconds(75))
        try Task.checkCancellation()
        if let key = key(identity), let root = roots[key], root.watcher != nil, let cached = root.inspect { return cached }
        while true {
            let coverage = roots.filter { $0.value.watcher != nil }.mapValues { $0.revision }
            let result = try await read()
            try Task.checkCancellation()
            let (root, changed) = cover(result, requested: identity)
            let previous = coverage[WorkspaceFileWatcher.canonicalPath(result.root)]
            if changed || (root.watcher != nil && previous != root.revision) { continue }
            if root.watcher != nil { root.inspect = result }
            return result
        }
    }

    func refresh() {
        guard let read else { return }
        if pending != nil { again = true; return }
        let token = generation
        let requested = identity
        pending = Task { [self] in
            defer { if generation == token { pending = nil } }
            do {
                try await Task.sleep(for: .milliseconds(75))
                repeat {
                    again = false
                    let coverage = roots.filter { $0.value.watcher != nil }.mapValues { $0.revision }
                    let result = try await read()
                    try Task.checkCancellation()
                    guard generation == token else { return }
                    guard result.board != nil else { throw WorkspaceFileError.message("Missing board response.") }
                    let (root, changed) = cover(result, requested: requested)
                    let rootKey = WorkspaceFileWatcher.canonicalPath(result.root)
                    let previous = coverage[rootKey]
                    activeRoot = rootKey
                    again = again || changed || (root.watcher != nil && previous != root.revision)
                    // Only cache reads made entirely under unchanged, live coverage.
                    if !again, root.watcher != nil { root.board = result }
                    publish(result, watcherUnavailable: root.watcher == nil)
                } while again
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                message = error.localizedDescription
            }
        }
    }

    private func publish(_ result: CrewReply, watcherUnavailable: Bool = false) {
        guard let incoming = result.board else { return }
        crew = result.crew
        message = nil
        if incoming.state == .invalid {
            message = incoming.error ?? "Invalid board."
            if board?.state != .ready || (incoming.path != nil && incoming.path != board?.path) {
                board = nil
                lastRead = nil
            }
        } else {
            board = incoming
            lastRead = incoming.state == .ready ? Date() : nil
        }
        if watcherUnavailable {
            message = [message, "Automatic refresh unavailable."].compactMap { $0 }.joined(separator: " ")
        }
    }
}

struct CrewBoardView: View {
    let space: CrewSpace
    @StateObject var model = CrewBoardModel()
    var shared = false
    /// Focuses a terminal by address, as the sidebar does; false when it is gone.
    var focus: (String) -> Bool = { _ in false }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    @State private var terminals: [CoreTerminal] = []
    @State private var terminalError: String?
    @State private var detailed = true
    @State private var terminalGone = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Crew Board").font(.system(size: typography.title, weight: .semibold))
                    Text(space.label).font(.system(size: typography.body)).foregroundStyle(.secondary)
                }
                Spacer()
                if model.board?.state == .ready {
                    Picker("Board detail", selection: $detailed) {
                        Text("Compact").tag(false)
                        Text("Detailed").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Button("Refresh", systemImage: "arrow.clockwise") { model.refresh() }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let message = model.message {
                        Text(message).foregroundStyle(theme.warningText)
                        if let date = model.lastRead {
                            Text("Last valid read: \(date.formatted(date: .abbreviated, time: .standard))")
                                .font(.system(size: typography.secondary)).dimForeground()
                        }
                    }
                    if terminalGone {
                        Text("That terminal is no longer available.").foregroundStyle(.secondary)
                    }
                    if let board = model.board {
                        switch board.state {
                        case .ready:
                            if let content = board.content {
                                heading("Pending decisions")
                                let owner = content.owner
                                if owner.urgent.isEmpty && owner.beforeMain.isEmpty && owner.optional.isEmpty {
                                    Text("No pending decisions.").dimForeground()
                                }
                                // An answer goes to the board writer, where its terminal is live.
                                let answer = CrewRoster.writerAddress(writer: board.writer, terminals: terminals)
                                items("Urgent", owner.urgent, color: theme.errorText, answer: answer, writer: board.writer)
                                if detailed {
                                    items("Before main", owner.beforeMain, answer: answer, writer: board.writer)
                                    items("Optional", owner.optional, answer: answer, writer: board.writer)
                                } else if !owner.beforeMain.isEmpty || !owner.optional.isEmpty {
                                    Text("Before main: \(owner.beforeMain.count) · Optional: \(owner.optional.count)")
                                        .font(.system(size: typography.caption))
                                }
                                ForEach(content.sessions, id: \.role) { role in
                                    Divider()
                                    HStack {
                                        roleHeading(role, address: CrewRoster.address(of: role.role, terminals: terminals))
                                        Spacer()
                                        Text(role.state.lowercased()).font(.system(size: typography.secondary))
                                            .accessibilityLabel("Declared state: " + role.state)
                                    }
                                    Text("Now · " + role.now)
                                    if detailed {
                                        items("Next", role.next)
                                        if let note = role.note { Text("Note · " + note).italic() }
                                        if let date = role.updatedAt {
                                            CrewBoardTime(raw: date) { Text($0.text) }
                                                .font(.system(size: typography.caption)).dimForeground()
                                        }
                                    }
                                }
                                if detailed && !content.recent.isEmpty {
                                    Divider()
                                    heading("Recent activity")
                                    ForEach(Array(content.recent.enumerated()), id: \.offset) { _, entry in
                                        CrewBoardTime(raw: entry.at) { Text("\($0.text) · \(entry.text)") }
                                    }
                                }
                                CrewBoardTime(raw: content.updatedAt) {
                                    Text(CrewBoardWords.updatedLine(writer: board.writer, at: $0))
                                }
                                .font(.system(size: typography.caption))
                                if detailed, let path = board.path {
                                    Text(path).font(.system(size: typography.caption)).dimForeground()
                                }
                            }
                        case .missing, .noManifest, .wiki:
                            if let text = CrewBoardWords.emptyBoard(board.state, writer: board.writer) {
                                Text(text).dimForeground()
                            }
                        case .invalid: EmptyView()
                        }
                    } else if model.message == nil { ProgressView("Reading board…") }
                    if detailed && model.crew != nil {
                        Divider()
                        heading("Live terminals")
                        if let terminalError { Text(terminalError).foregroundStyle(.secondary) }
                        else if terminals.isEmpty { Text("No live crew terminals.").dimForeground() }
                        ForEach(terminals, id: \.address) { terminal in
                            Text(CrewBoardWords.terminalLine(tab: terminal.labels["crew.tab"], state: terminal.state))
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
        }.padding().frame(minWidth: 570, idealWidth: 650, minHeight: 430, idealHeight: 540)
        .font(.system(size: typography.body))
        .onAppear {
            guard !shared else { return }
            model.start {
                let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/herdr-crew")
                return try await space.backend.crew(.board, root: space.root, space: space.id, helper: helper)
            }
        }
        .onDisappear { if !shared { model.stop() } }
        .task(id: model.crew) {
            guard let crew = model.crew else { return }
            while !Task.isCancelled {
                do {
                    let records = try await space.liveTerminals(crew: crew)
                    try Task.checkCancellation()
                    terminals = records
                    terminalError = nil
                    terminalGone = false
                } catch {
                    guard !Task.isCancelled else { return }
                    terminals = []
                    terminalError = error.localizedDescription
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: typography.heading, weight: .semibold))
    }

    /// A role's mark and name; where it has a live terminal, the heading opens it.
    @ViewBuilder private func roleHeading(_ role: CrewBoard.Session, address: String?) -> some View {
        let label = HStack(spacing: 7) {
            // The Agents inbox's mark and casing for the state the board declares.
            AgentStatusDot(state: CrewRoster.declaredState(role.state)).accessibilityHidden(true)
            Label(role.role, systemImage: CrewRoleSymbol.name(for: role.role))
                .font(.system(size: typography.heading, weight: .semibold))
        }
        if let address {
            Button { open(address) } label: { label.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("Open the terminal for \(role.role)")
                .accessibilityHint("Opens its terminal")
        } else {
            label
        }
    }

    private func open(_ address: String) {
        if focus(address) { dismiss() } else { terminalGone = true }
    }

    /// Decisions or tasks under a title. With an `answer` terminal, each decision opens it.
    @ViewBuilder private func items(_ title: String, _ values: [String], color: Color? = nil,
                                    answer: String? = nil, writer: String? = nil) -> some View {
        if !values.isEmpty {
            Text(title).font(.system(size: typography.emphasis, weight: .semibold)).foregroundStyle(color ?? Color.primary)
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                if let answer {
                    Button { open(answer) } label: { Text("• " + value).multilineTextAlignment(.leading).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .help("Open \(writer ?? "the board writer")’s terminal to answer")
                } else {
                    Text("• " + value)
                }
            }
        }
    }
}

/// A time the board wrote, as "2 hours ago" with the full local time in its tooltip. It moves on
/// each minute by itself, and only this label redraws.
struct CrewBoardTime<Content: View>: View {
    let raw: String
    let content: (CrewBoardWords.Time) -> Content

    init(raw: String, @ViewBuilder content: @escaping (CrewBoardWords.Time) -> Content) {
        self.raw = raw
        self.content = content
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let time = CrewBoardWords.time(raw, now: context.date)
            content(time).help(time.help ?? "")
        }
    }
}
