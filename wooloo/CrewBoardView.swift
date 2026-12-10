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
    @Environment(\.dismiss) private var dismiss
    @State private var terminals: [CoreTerminal] = []
    @State private var terminalError: String?
    @State private var detailed = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Crew Board").font(.title2.bold())
                    Text(space.label).foregroundStyle(.secondary)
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
                        Text(message).foregroundStyle(.orange)
                        if let date = model.lastRead { Text("Last valid read: \(date.formatted(date: .abbreviated, time: .standard))") }
                    }
                    if let board = model.board {
                        switch board.state {
                        case .ready:
                            if let content = board.content {
                                Text("Pending decisions").font(.headline)
                                let owner = content.owner
                                if owner.urgent.isEmpty && owner.beforeMain.isEmpty && owner.optional.isEmpty { Text("No pending decisions.") }
                                items("Urgent", owner.urgent)
                                if detailed {
                                    items("Before main", owner.beforeMain)
                                    items("Optional", owner.optional)
                                } else if !owner.beforeMain.isEmpty || !owner.optional.isEmpty {
                                    Text("Before main: \(owner.beforeMain.count) · Optional: \(owner.optional.count)").font(.caption)
                                }
                                ForEach(content.sessions, id: \.role) { role in
                                    Divider()
                                    HStack {
                                        Label(role.role, systemImage: CrewRoleSymbol.name(for: role.role)).font(.headline)
                                        Spacer()
                                        Text(role.state.capitalized).font(.subheadline)
                                            .accessibilityLabel("Declared state: " + role.state)
                                    }
                                    Text("Now · " + role.now)
                                    if detailed {
                                        items("Next", role.next)
                                        if let note = role.note { Text("Note · " + note).italic() }
                                        if let date = role.updatedAt { Text(date).font(.caption).foregroundStyle(.secondary) }
                                    }
                                }
                                if detailed && !content.recent.isEmpty {
                                    Divider()
                                    Text("Recent activity").font(.headline)
                                    ForEach(Array(content.recent.enumerated()), id: \.offset) { _, entry in
                                        Text("\(entry.at) · \(entry.text)")
                                    }
                                }
                                Text("Updated by \(board.writer ?? "") · \(content.updatedAt)").font(.caption)
                                if detailed, let path = board.path { Text(path).font(.caption).foregroundStyle(.secondary) }
                            }
                        case .missing: Text("The crew board has not been created yet.")
                        case .noManifest: Text("This Space has no crew manifest.")
                        case .wiki: Text("Waiting for the crew wiki board.")
                        case .invalid: EmptyView()
                        }
                    } else if model.message == nil { ProgressView() }
                    if detailed && model.crew != nil {
                        Divider()
                        Text("Core terminals").font(.headline)
                        if let terminalError { Text(terminalError).foregroundStyle(.secondary) }
                        else if terminals.isEmpty { Text("No live crew terminals.") }
                        ForEach(terminals, id: \.address) { terminal in
                            Text("\(terminal.labels["crew.tab"] ?? terminal.address) · \(terminal.address) · \(terminal.state)")
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
        }.padding().frame(minWidth: 570, idealWidth: 650, minHeight: 430, idealHeight: 540)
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
                } catch {
                    guard !Task.isCancelled else { return }
                    terminals = []
                    terminalError = error.localizedDescription
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    @ViewBuilder private func items(_ title: String, _ values: [String]) -> some View {
        if !values.isEmpty {
            Text(title).font(.subheadline.bold())
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in Text("• " + value) }
        }
    }
}

extension EnvironmentValues {
    @Entry var crewStatusHeight: CGFloat = 145
}

struct CrewStatusPanel: View {
    @Environment(\.crewStatusHeight) private var maximumHeight
    @Environment(\.woolooTheme) private var theme
    @ObservedObject var model: CrewBoardModel
    let space: CrewSpace?
    let unavailable: String
    let manage: () -> Void
    let board: () -> Void
    @Environment(\.woolooTypography) private var typography
    @Binding var disclosure: [[String]: Bool]

    var body: some View {
        let key = space?.identity ?? []
        let current = space != nil && model.identity == key
        let expanded = disclosure[key] ?? (current && model.board?.state == .ready)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Button {
                    disclosure[key] = !expanded
                } label: {
                    // Same section label as GITHUB and EXPLORER beside it.
                    HStack(spacing: 7) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: typography.tiny, weight: .semibold))
                        Text("CREW STATUS").tracking(0.7)
                        if !expanded, current, let blocked = model.board?.content?.sessions.filter({ $0.state == "blocked" }).count, blocked > 0 {
                            Label(blocked.formatted(), systemImage: "pause.circle")
                                .accessibilityLabel("\(blocked) blocked roles")
                        }
                        if !expanded, current, let urgent = model.board?.content?.owner.urgent.count, urgent > 0 {
                            Label(urgent.formatted(), systemImage: "exclamationmark.circle")
                                .foregroundStyle(theme.warning)
                                .accessibilityLabel("\(urgent) urgent decisions")
                        }
                    }
                    .font(.system(size: typography.secondary, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(expanded ? "Expanded" : "Collapsed")
                if expanded, current, let state = model.board?.state, state != .noManifest {
                    Button("Open crew board", systemImage: "arrow.up.left.and.arrow.down.right", action: board)
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Open crew board")
                }
            }
            if expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if space == nil { Text(unavailable) }
                        else if !current { ProgressView().controlSize(.small) }
                        else {
                            if let message = model.message {
                                Text(message)
                                if let read = model.lastRead { Text("Last valid read: " + read.formatted()) }
                                Button("Retry") { model.refresh() }
                            }
                            switch model.board?.state {
                            case .ready:
                                if let content = model.board?.content {
                                    if let decision = content.owner.urgent.first {
                                        Button(action: board) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Label(content.owner.urgent.count == 1 ? "1 urgent decision" : "\(content.owner.urgent.count) urgent decisions",
                                                      systemImage: "exclamationmark.circle")
                                                    .fontWeight(.semibold).foregroundStyle(theme.warning)
                                                Text(decision).lineLimit(2)
                                            }
                                        }.buttonStyle(.plain).help("Review pending decisions in the crew board")
                                        Divider()
                                    }
                                    let prioritized = content.sessions.filter { $0.state == "blocked" }
                                        + content.sessions.filter { $0.state != "blocked" }
                                    ForEach(prioritized.prefix(3), id: \.role) { role in
                                        VStack(alignment: .leading) {
                                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                                Label(role.role, systemImage: CrewRoleSymbol.name(for: role.role)).fontWeight(.semibold)
                                                Spacer(minLength: 0)
                                                Text(role.state).font(.system(size: typography.caption)).foregroundStyle(.secondary)
                                            }
                                            Text(role.now).lineLimit(2)
                                        }.accessibilityElement(children: .combine)
                                    }
                                    if content.sessions.isEmpty { Text("No tasks reported.") }
                                }
                            case .noManifest:
                                Button("Set up crew…", action: manage)
                            case .missing:
                                Text("Waiting for the crew board.")
                            case .wiki:
                                Text("Waiting for the crew wiki board.")
                            case .invalid, nil:
                                if model.message == nil { ProgressView().controlSize(.small) }
                            }
                            if let count = model.board?.content?.sessions.count, count > 3 {
                                Button("View all \(count) roles", action: board).buttonStyle(.link)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: min(145, max(28, maximumHeight))).fixedSize(horizontal: false, vertical: true)
            }
        }.font(.system(size: typography.secondary)).padding(.horizontal, 8).padding(.vertical, 5)
    }
}
