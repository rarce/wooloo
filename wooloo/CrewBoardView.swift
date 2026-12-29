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
    @Published private(set) var isRefreshing = false
    @Published private(set) var invalidPath: String?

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
        isRefreshing = false
        invalidPath = nil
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
        isRefreshing = false
        invalidPath = nil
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
        isRefreshing = true
        pending = Task { [self] in
            defer {
                if generation == token {
                    pending = nil
                    isRefreshing = false
                }
            }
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
            invalidPath = incoming.path ?? board?.path
            if board?.state != .ready || (incoming.path != nil && incoming.path != board?.path) {
                board = nil
                lastRead = nil
            }
        } else {
            invalidPath = nil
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
    /// Opens Manage Crew (`false`) or Startup Plan (`true`) from empty board states.
    var manageCrew: ((Bool) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    @State private var terminals: [CoreTerminal] = []
    @State private var terminalError: String?
    @State private var writerProblem: String?
    @State private var detailed = true
    @State private var terminalGone = false

    private let minimumSize = CGSize(width: 570, height: 430)
    private let idealSize = CGSize(width: 680, height: 560)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Crew Board").font(.system(size: typography.title, weight: .semibold))
                    Text(space.label).font(.system(size: typography.body)).foregroundStyle(theme.subtext).lineLimit(1)
                }
                Spacer()
                if model.isRefreshing { ProgressView().controlSize(.small) }
                if model.board?.state == .ready {
                    Picker("Board detail", selection: $detailed) {
                        Text("Compact").tag(false)
                        Text("Detailed").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Button("Refresh", systemImage: "arrow.clockwise") { model.refresh() }
                    .disabled(model.isRefreshing)
                    .keyboardShortcut("r", modifiers: .command)
                    .help("Refresh board (⌘R)")
            }
            .padding()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let message = model.message {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(message, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(theme.warningText)
                                .textSelection(.enabled)
                            if let date = model.lastRead {
                                Text("Last valid read: \(date.formatted(date: .abbreviated, time: .standard))")
                                    .font(.system(size: typography.secondary)).dimForeground()
                                    .textSelection(.enabled)
                            }
                            if model.board == nil {
                                if let path = model.invalidPath {
                                    Text(path)
                                        .font(.system(size: typography.caption, design: .monospaced))
                                        .dimForeground()
                                        .textSelection(.enabled)
                                }
                                Button("Retry") { model.refresh() }
                                    .disabled(model.isRefreshing)
                            }
                        }
                    }
                    if let writerProblem {
                        Label(writerProblem, systemImage: "exclamationmark.triangle").foregroundStyle(theme.warningText)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if terminalGone {
                        Label("That terminal is no longer available.", systemImage: "info.circle")
                            .foregroundStyle(theme.subtext)
                    }
                    if let board = model.board {
                        switch board.state {
                        case .ready:
                            if let content = board.content {
                                VStack(alignment: .leading, spacing: 6) {
                                    heading("Pending decisions")
                                    let owner = content.owner
                                    if owner.urgent.isEmpty && owner.beforeMain.isEmpty && owner.optional.isEmpty {
                                        Text("No pending decisions.").dimForeground()
                                    }
                                    // An answer goes to the board writer, where its terminal is live.
                                    let answer = CrewRoster.writerAddress(writer: board.writer, terminals: terminals)
                                    if !owner.urgent.isEmpty {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Label("Urgent", systemImage: "exclamationmark.circle.fill")
                                                .font(.system(size: typography.emphasis, weight: .semibold))
                                                .foregroundStyle(theme.errorText)
                                            items(nil, owner.urgent, answer: answer, writer: board.writer)
                                        }
                                        .padding(10)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(theme.errorText.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.errorText.opacity(0.28)))
                                    }
                                    if detailed {
                                        items("Before main", owner.beforeMain, answer: answer, writer: board.writer)
                                        items("Optional", owner.optional, answer: answer, writer: board.writer)
                                    } else if !owner.beforeMain.isEmpty || !owner.optional.isEmpty {
                                        Text("Before main: \(owner.beforeMain.count) · Optional: \(owner.optional.count)")
                                            .font(.system(size: typography.caption))
                                            .foregroundStyle(theme.subtext)
                                    }
                                }
                                ForEach(content.sessions, id: \.role) { role in
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack {
                                            roleHeading(role, address: CrewRoster.address(of: role.role, terminals: terminals))
                                            Spacer()
                                            let tint = theme.agentStateColor(CrewRoster.declaredState(role.state))
                                            Text(role.state.lowercased())
                                                .font(.system(size: typography.secondary, weight: .medium))
                                                .foregroundStyle(tint)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(tint.opacity(0.14), in: Capsule())
                                                .accessibilityLabel("Declared state: " + role.state)
                                        }
                                        Text("Now · " + role.now).textSelection(.enabled)
                                        if detailed {
                                            items("Next", role.next)
                                            if let note = role.note {
                                                Text("Note · " + note).italic().textSelection(.enabled)
                                            }
                                            if let date = role.updatedAt {
                                                CrewBoardTime(raw: date) { Text($0.text) }
                                                    .font(.system(size: typography.caption)).dimForeground()
                                            }
                                        }
                                    }
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(theme.text.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.text.opacity(0.08)))
                                }
                                if detailed && !content.recent.isEmpty {
                                    Divider()
                                    VStack(alignment: .leading, spacing: 6) {
                                        heading("Recent activity")
                                        ForEach(Array(content.recent.enumerated()), id: \.offset) { _, entry in
                                            CrewBoardTime(raw: entry.at) { Text("\($0.text) · \(entry.text)") }
                                                .textSelection(.enabled)
                                        }
                                    }
                                }
                                if detailed, let path = board.path {
                                    Text(path)
                                        .font(.system(size: typography.caption, design: .monospaced))
                                        .dimForeground()
                                        .textSelection(.enabled)
                                }
                            }
                        case .missing, .noManifest, .wiki:
                            if let text = CrewBoardWords.emptyBoard(board.state, writer: board.writer) {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(text).foregroundStyle(theme.subtext).textSelection(.enabled)
                                    if let manageCrew {
                                        if board.state == .noManifest {
                                            Button("Set Up Crew…") {
                                                dismiss()
                                                manageCrew(false)
                                            }
                                        } else {
                                            Button("Start Crew…") {
                                                dismiss()
                                                manageCrew(true)
                                            }
                                        }
                                    }
                                }
                            }
                        case .invalid: EmptyView()
                        }
                    } else if model.message == nil { ProgressView("Reading board…") }
                    if detailed && model.crew != nil {
                        Divider()
                        VStack(alignment: .leading, spacing: 6) {
                            heading("Live terminals")
                            if let terminalError {
                                Text(terminalError).foregroundStyle(theme.subtext).textSelection(.enabled)
                            } else if terminals.isEmpty {
                                Text("No live crew terminals.").dimForeground()
                            }
                            ForEach(terminals, id: \.address) { terminal in
                                if let machine = CrewPlanner.machine(of: terminal.address) {
                                    Label(CrewBoardWords.terminalLine(tab: terminal.labels["crew.tab"], state: terminal.state, machine: machine),
                                          systemImage: "network")
                                } else {
                                    CrewBoardActionRow(
                                        help: "Open this terminal",
                                        trailingSymbol: "terminal",
                                        action: { open(terminal.address) }
                                    ) {
                                        Label(CrewBoardWords.terminalLine(tab: terminal.labels["crew.tab"], state: terminal.state),
                                              systemImage: "terminal")
                                    }
                                }
                            }
                        }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                if model.board?.state == .ready, let board = model.board, let content = board.content {
                    CrewBoardTime(raw: content.updatedAt) {
                        Text(CrewBoardWords.updatedLine(writer: board.writer, at: $0))
                    }
                    .font(.system(size: typography.caption))
                    .foregroundStyle(theme.subtext)
                } else {
                    Text(space.root)
                        .font(.system(size: typography.caption))
                        .dimForeground()
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(space.root)
                        .textSelection(.enabled)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            .padding(.trailing, 10)
            .overlay(alignment: .bottomTrailing) {
                SheetResizeGrip(tint: theme.subtext, minimumSize: minimumSize)
                    .frame(width: 24, height: 22)
            }
        }
        .font(.system(size: typography.body))
        .foregroundStyle(theme.text)
        .tint(theme.accent)
        .frame(minWidth: minimumSize.width, idealWidth: idealSize.width, maxWidth: .infinity,
               minHeight: minimumSize.height, idealHeight: idealSize.height, maxHeight: .infinity)
        .background(theme.contentBackground)
        .background(ResizableSheet(minimumSize: minimumSize, initialSize: idealSize))
        .preferredColorScheme(theme.colorScheme)
        .onAppear {
            guard !shared else { return }
            model.start {
                try await space.backend.crew(.board, root: space.root, space: space.id)
            }
        }
        .onDisappear { if !shared { model.stop() } }
        .task(id: model.board?.writer) { await space.watchWriter(model.board?.writer) { writerProblem = $0 } }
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
            CrewBoardActionRow(
                help: "Open the terminal for \(role.role)",
                accessibilityHint: "Opens its terminal",
                trailingSymbol: "terminal",
                fillWidth: false,
                action: { open(address) }
            ) { label }
        } else {
            label
        }
    }

    private func open(_ address: String) {
        if focus(address) { dismiss() } else { terminalGone = true }
    }

    /// Decisions or tasks under a title. With an `answer` terminal, each decision opens it.
    @ViewBuilder private func items(_ title: String?, _ values: [String], color: Color? = nil,
                                    answer: String? = nil, writer: String? = nil) -> some View {
        if !values.isEmpty {
            if let title {
                Text(title).font(.system(size: typography.emphasis, weight: .semibold)).foregroundStyle(color ?? theme.text)
            }
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                if let answer {
                    CrewBoardActionRow(
                        help: "Open \(writer ?? "the board writer")’s terminal to answer",
                        trailingSymbol: "arrow.up.forward",
                        action: { open(answer) }
                    ) {
                        Text("• " + value).multilineTextAlignment(.leading)
                    }
                } else {
                    Text("• " + value).textSelection(.enabled)
                }
            }
        }
    }
}

/// Interactive row in Crew Board with hover highlight and trailing affordance icon.
private struct CrewBoardActionRow<Label: View>: View {
    let help: String
    var accessibilityHint: String? = nil
    let trailingSymbol: String
    var fillWidth = true
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var hovering = false
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                label()
                if fillWidth { Spacer(minLength: 4) }
                Image(systemName: trailingSymbol)
                    .font(.system(size: typography.caption))
                    .foregroundStyle(hovering ? theme.accent : theme.subtext)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(hovering ? theme.rowHover : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .modifier(OptionalAccessibilityHint(hint: accessibilityHint))
    }
}

private struct OptionalAccessibilityHint: ViewModifier {
    let hint: String?
    func body(content: Content) -> some View {
        if let hint { content.accessibilityHint(hint) } else { content }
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

/// Compact crew board embedded in the AGENTS sidebar tab, sized for 160–206 pt width.
struct CrewBoardPanel: View {
    let space: CrewSpace?
    let unavailable: String
    @ObservedObject var boardModel: CrewBoardModel
    var terminals: [CoreTerminal] = []
    let focus: (String) -> Bool
    let openFullBoard: () -> Void
    let manageCrew: (Bool) -> Void
    var activePaneID: String? = nil

    @State private var terminalGone = false
    @State private var writerProblem: String?
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        let current = space != nil && boardModel.identity == space?.identity
        VStack(alignment: .leading, spacing: 6) {
            if let space {
                header(space)
                if current {
                    if let message = boardModel.message {
                        errorBanner(message)
                    }
                    if let writerProblem {
                        Label(writerProblem, systemImage: "exclamationmark.triangle")
                            .font(.system(size: typography.caption)).foregroundStyle(theme.warningText)
                            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
                    }
                    if terminalGone {
                        Label("That terminal is no longer available.", systemImage: "info.circle")
                            .font(.system(size: typography.caption))
                            .foregroundStyle(theme.subtext)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 8)
                    }
                    if let board = boardModel.board {
                        switch board.state {
                        case .ready:
                            if let content = board.content {
                                readyContent(board: board, content: content)
                            }
                        case .missing, .noManifest, .wiki:
                            if let text = CrewBoardWords.emptyBoard(board.state, writer: board.writer) {
                                VStack(alignment: .leading, spacing: 4) {
                                    note(text)
                                    Button(board.state == .noManifest ? "Set Up Crew…" : "Start Crew…") {
                                        manageCrew(board.state != .noManifest)
                                    }
                                    .buttonStyle(.link)
                                    .font(.system(size: typography.secondary))
                                    .padding(.horizontal, 8)
                                }
                            }
                        case .invalid:
                            EmptyView()
                        }
                    } else if boardModel.message == nil {
                        loadingRow
                    }
                } else {
                    loadingRow
                }
            } else {
                note(unavailable)
            }
        }
        .font(.system(size: typography.body))
        .task(id: current ? boardModel.board?.writer : nil) {
            await space?.watchWriter(current ? boardModel.board?.writer : nil) { writerProblem = $0 }
        }
    }

    private func header(_ space: CrewSpace) -> some View {
        HStack(spacing: 4) {
            Text(space.label)
                .font(.system(size: typography.secondary, weight: .semibold))
                .foregroundStyle(theme.subtext)
                .lineLimit(1)
            Spacer(minLength: 2)
            if boardModel.isRefreshing {
                ProgressView().controlSize(.small)
            }
            Button { boardModel.refresh() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: typography.secondary, weight: .semibold))
                    .foregroundStyle(theme.subtext)
                    .frame(width: typography.metric(19), height: typography.metric(20))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(boardModel.isRefreshing)
            .help("Refresh board")
            .accessibilityLabel("Refresh board")

            Button(action: openFullBoard) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: typography.caption, weight: .semibold))
                    .foregroundStyle(theme.subtext)
                    .frame(width: typography.metric(19), height: typography.metric(20))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open full Crew Board")
            .accessibilityLabel("Open full Crew Board")
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
    }

    private var loadingRow: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text("Reading board…")
                .font(.system(size: typography.secondary))
                .dimForeground()
        }
        .padding(.horizontal, 8)
    }

    private func errorBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.system(size: typography.secondary))
                .foregroundStyle(theme.warningText)
                .fixedSize(horizontal: false, vertical: true)
            if let date = boardModel.lastRead {
                Text(CrewBoardNotice.lastReadLine(date))
                    .font(.system(size: typography.caption))
                    .dimForeground()
            }
            if boardModel.board == nil {
                if let path = boardModel.invalidPath {
                    Text(path)
                        .font(.system(size: typography.caption, design: .monospaced))
                        .dimForeground()
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(path)
                }
                Button("Retry") { boardModel.refresh() }
                    .buttonStyle(.link)
                    .font(.system(size: typography.secondary))
            }
        }
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private func readyContent(board: CrewBoard, content: CrewBoard.Content) -> some View {
        let answer = CrewRoster.writerAddress(writer: board.writer, terminals: terminals)
        let owner = content.owner

        if !owner.urgent.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    AgentStatusDot(state: .blocked).accessibilityHidden(true)
                    Text(owner.urgent.count == 1 ? "Needs you · 1 decision" : "Needs you · \(owner.urgent.count) decisions")
                        .font(.system(size: typography.secondary, weight: .semibold))
                }
                .padding(.horizontal, 8)
                .accessibilityAddTraits(.isHeader)
                ForEach(Array(owner.urgent.enumerated()), id: \.offset) { _, decision in
                    decisionButton(decision, answer: answer, writer: board.writer, urgent: true)
                }
            }
        } else if owner.beforeMain.isEmpty && owner.optional.isEmpty {
            Text("No pending decisions.")
                .font(.system(size: typography.caption))
                .dimForeground()
                .padding(.horizontal, 8)
        }

        if !owner.beforeMain.isEmpty {
            DisclosureGroup("Before main (\(owner.beforeMain.count))") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(owner.beforeMain.enumerated()), id: \.offset) { _, decision in
                        decisionButton(decision, answer: answer, writer: board.writer, urgent: false)
                    }
                }
                .padding(.top, 3)
            }
            .font(.system(size: typography.secondary))
            .padding(.horizontal, 8)
        }

        if !owner.optional.isEmpty {
            DisclosureGroup("Optional (\(owner.optional.count))") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(owner.optional.enumerated()), id: \.offset) { _, decision in
                        decisionButton(decision, answer: answer, writer: board.writer, urgent: false)
                    }
                }
                .padding(.top, 3)
            }
            .font(.system(size: typography.secondary))
            .padding(.horizontal, 8)
        }

        if !owner.urgent.isEmpty || !owner.beforeMain.isEmpty || !owner.optional.isEmpty {
            Divider()
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
        }

        ForEach(content.sessions, id: \.role) { role in
            roleSection(role, address: CrewRoster.address(of: role.role, terminals: terminals))
        }

        if !content.recent.isEmpty {
            DisclosureGroup("Recent activity (\(content.recent.count))") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(content.recent.enumerated()), id: \.offset) { _, entry in
                        CrewBoardTime(raw: entry.at) { time in
                            Text("\(time.text) · \(entry.text)")
                                .font(.system(size: typography.caption))
                                .dimForeground()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 2)
            }
            .font(.system(size: typography.secondary))
            .padding(.horizontal, 8)
        }

        VStack(alignment: .leading, spacing: 4) {
            CrewBoardTime(raw: content.updatedAt) {
                Text(CrewBoardWords.updatedLine(writer: board.writer, at: $0))
            }
            .font(.system(size: typography.caption))
            .dimForeground()
            Button("Open Full Board…", action: openFullBoard)
                .buttonStyle(.link)
                .font(.system(size: typography.secondary))
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
    }

    private func decisionButton(_ decision: String, answer: String?, writer: String?, urgent: Bool = true) -> some View {
        CrewDecisionCardButton(
            text: decision,
            urgent: urgent,
            horizontalInset: urgent ? 8 : 0,
            help: answer == nil ? "Open full Crew Board" : "Open \(writer ?? "the board writer")’s terminal to answer"
        ) {
            if let answer { open(answer) } else { openFullBoard() }
        }
    }

    @ViewBuilder
    private func roleSection(_ role: CrewBoard.Session, address: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let header = HStack(alignment: .firstTextBaseline, spacing: 7) {
                AgentStatusDot(state: CrewRoster.declaredState(role.state)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(role.role).lineLimit(1).layoutPriority(1)
                        Text(role.state.lowercased())
                            .font(.system(size: typography.caption))
                            .foregroundStyle(theme.subtext)
                            .lineLimit(1)
                    }
                    Text(role.now)
                        .font(.system(size: typography.caption))
                        .dimForeground()
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            if let address {
                Button { open(address) } label: { header.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .font(.system(size: typography.body))
                    .sidebarRow(selected: activePaneID == address)
                    .help("Open the terminal for \(role.role)")
            } else {
                header
                    .font(.system(size: typography.body))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
            }
            if !role.next.isEmpty || role.note != nil || role.updatedAt != nil {
                DisclosureGroup("Details") {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(role.next.enumerated()), id: \.offset) { _, step in
                            Text("• " + step)
                                .font(.system(size: typography.caption))
                                .foregroundStyle(theme.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let note = role.note {
                            Text("Note · " + note)
                                .font(.system(size: typography.caption))
                                .italic()
                                .foregroundStyle(theme.subtext)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let date = role.updatedAt {
                            CrewBoardTime(raw: date) { Text($0.text) }
                                .font(.system(size: typography.caption))
                                .dimForeground()
                        }
                    }
                    .padding(.top, 2)
                }
                .font(.system(size: typography.caption))
                .foregroundStyle(theme.subtext)
                .padding(.horizontal, 8)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: typography.secondary))
            .dimForeground()
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
    }

    private func open(_ address: String) {
        if !focus(address) {
            terminalGone = true
        }
    }
}

/// Interactive sidebar decision card shared between `CrewBoardPanel` and `CrewRosterPanel`.
struct CrewDecisionCardButton: View {
    let text: String
    let urgent: Bool
    var horizontalInset: CGFloat = 8
    let help: String
    let action: () -> Void

    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 6) {
                Text(text)
                    .font(.system(size: typography.body))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: typography.tiny, weight: .semibold))
                    .dimForeground()
                    .padding(.top, 3)
                    .accessibilityHidden(true)
            }
            .padding(.leading, 11)
            .padding(.trailing, 6)
            .padding(.vertical, 5)
            .background(urgent ? theme.errorText.opacity(0.08) : theme.text.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: 5))
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(urgent ? theme.errorText : theme.subtext.opacity(0.45))
                    .frame(width: 2)
                    .padding(.vertical, 4)
                    .padding(.leading, 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, horizontalInset)
        .help(help)
    }
}
