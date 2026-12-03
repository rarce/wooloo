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
    let path, watchPath, writer, error: String?
    let content: Content?
}

@MainActor
final class CrewBoardModel: ObservableObject {
    @Published private(set) var manifestVersion = 0
    @Published private(set) var board: CrewBoard?
    @Published private(set) var lastRead: Date?
    @Published private(set) var message: String?
    @Published private(set) var crew: String?
    private var watcher: WorkspaceFileWatcher?
    private var watchedDirectories: Set<String> = []
    private var watchedFiles: Set<String> = []
    private var read: (() async throws -> CrewReply)?
    private var pending: Task<Void, Never>?
    private var again = false
    private var generation = 0

    private(set) var identity: [String]?

    func start(identity: [String]? = nil, read: @escaping () async throws -> CrewReply) {
        stop()
        self.identity = identity
        board = nil
        lastRead = nil
        message = nil
        crew = nil
        self.read = read
        refresh()
    }

    func stop() {
        generation += 1
        pending?.cancel()
        pending = nil
        again = false
        read = nil
        watcher?.stop()
        watcher = nil
        watchedDirectories = []
        watchedFiles = []
    }

    func refresh() {
        guard let read else { return }
        if pending != nil { again = true; return }
        let token = generation
        pending = Task { [self] in
            repeat {
                again = false
                do {
                    let result = try await read()
                    guard generation == token else { return }
                    guard let incoming = result.board else { throw WorkspaceFileError.message("Missing board response.") }
                    crew = result.crew
                    let manifest = URL(fileURLWithPath: result.root).appendingPathComponent(".herdr/crew.toml").path
                    let files = Set([manifest, incoming.watchPath ?? incoming.path ?? board?.path].compactMap { $0 })
                    if watchedFiles != files { again = true }
                    watchedFiles = files
                    // Watch the nearest existing parents, including when .herdr or a custom
                    // board directory has not been created. Narrow the stream as they appear.
                    let directories = Set(watchedFiles.map { file in
                        var directory = URL(fileURLWithPath: file).deletingLastPathComponent()
                        while directory.path != result.root && directory.path != "/"
                                && !FileManager.default.fileExists(atPath: directory.path) {
                            directory.deleteLastPathComponent()
                        }
                        return directory.path
                    })
                    if watchedDirectories != directories || watcher == nil {
                        let caseSensitive = (try? URL(fileURLWithPath: result.root).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) == true
                        watcher = WorkspaceFileWatcher(paths: Array(directories)) { [weak self] events in
                            guard let self else { return }
                            if events.contains(where: { event in
                                event.requiresRescan || manifest.compare(event.path, options: caseSensitive ? [] : [.caseInsensitive]) == .orderedSame
                                    || manifest.hasPrefix(event.path + "/")
                            }) { manifestVersion &+= 1 }
                            if events.contains(where: { event in
                                event.requiresRescan || self.watchedFiles.contains { path in
                                    let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
                                    return path.compare(event.path, options: options) == .orderedSame
                                        || path.range(of: event.path + "/", options: options.union(.anchored)) != nil
                                }
                            }) { refresh() }
                        }
                        watchedDirectories = directories
                        // Close the gap between the initial read and installing the directory stream.
                        again = watcher != nil
                    }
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
                    if watcher == nil { message = [message, "Automatic refresh unavailable."].compactMap { $0 }.joined(separator: " ") }
                } catch {
                    guard generation == token else { return }
                    message = error.localizedDescription
                }
            } while again
            pending = nil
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Crew Board").font(.title2.bold())
                    Text(space.label).foregroundStyle(.secondary)
                }
                Spacer()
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
                        if let path = board.path { Text(path).font(.caption).foregroundStyle(.secondary) }
                        switch board.state {
                        case .ready:
                            if let content = board.content {
                                Text("Updated by \(board.writer ?? "") · \(content.updatedAt)").font(.caption)
                                ForEach(content.sessions, id: \.role) { role in
                                    Divider()
                                    Text(role.role).font(.headline)
                                    Text("Declared state: \(role.state)").font(.caption)
                                    if let date = role.updatedAt { Text(date).font(.caption).foregroundStyle(.secondary) }
                                    Text(role.now)
                                    items("Next", role.next)
                                    if let note = role.note { Text(note).foregroundStyle(.secondary) }
                                }
                                Divider()
                                Text("Pending decisions").font(.headline)
                                let owner = content.owner
                                if owner.urgent.isEmpty && owner.beforeMain.isEmpty && owner.optional.isEmpty { Text("No pending decisions.") }
                                items("Urgent", owner.urgent)
                                items("Before main", owner.beforeMain)
                                items("Optional", owner.optional)
                                if !content.recent.isEmpty {
                                    Divider()
                                    Text("Recent activity").font(.headline)
                                    ForEach(Array(content.recent.enumerated()), id: \.offset) { _, entry in
                                        Text("\(entry.at) · \(entry.text)")
                                    }
                                }
                            }
                        case .missing: Text("The crew board has not been created yet.")
                        case .noManifest: Text("This Space has no crew manifest.")
                        case .wiki: Text("This crew uses a wiki board. Open its wiki to view tasks.")
                        case .invalid: EmptyView()
                        }
                    } else if model.message == nil { ProgressView() }
                    if model.crew != nil {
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
    @ObservedObject var model: CrewBoardModel
    let space: CrewSpace?
    let unavailable: String
    let manage: () -> Void
    let board: () -> Void
    @Environment(\.woolooTypography) private var typography
    @State private var disclosure: [[String]: Bool] = [:]

    var body: some View {
        let key = space?.identity ?? []
        let current = space != nil && model.identity == key
        let expanded = disclosure[key] ?? (current && model.board?.state == .ready)
        VStack(alignment: .leading, spacing: 4) {
            Button {
                disclosure[key] = !expanded
            } label: {
                Label("CREW STATUS", systemImage: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: typography.caption, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(expanded ? "Expanded" : "Collapsed")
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
                                    if !content.owner.urgent.isEmpty {
                                        Label("Urgent decisions: \(content.owner.urgent.count)", systemImage: "exclamationmark.circle")
                                    }
                                    ForEach(Array(content.sessions.prefix(3).enumerated()), id: \.offset) { _, role in
                                        VStack(alignment: .leading) {
                                            Text(role.role + " · " + role.state).bold()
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
                                Text("This crew uses a wiki board.")
                            case .invalid, nil:
                                if model.message == nil { ProgressView().controlSize(.small) }
                            }
                            if model.board?.state != .noManifest { Button("Open board…", action: board) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: min(145, max(28, maximumHeight))).fixedSize(horizontal: false, vertical: true)
            }
        }.font(.system(size: typography.secondary)).padding(.horizontal, 8).padding(.vertical, 5)
    }
}
