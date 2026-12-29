import SwiftUI

struct CrewRosterPanel: View {
    let space: CrewSpace?
    let unavailable: String
    let editing: Bool
    var showsBoardTab = false
    @ObservedObject var boardModel: CrewBoardModel
    @ObservedObject var start: CrewStartModel
    /// Restarts of roles to apply a Claude update (#504); `restartRoles` asks for one.
    @ObservedObject var restart: CrewRestartModel
    var restartRoles: ([String]) -> Void = { _ in }
    /// Opens the Revoke sheet for a Space.
    var revoke: (CrewSpace) -> Void = { _ in }
    /// The crew that was here before the connection was lost: its machines' access can still be ended.
    var lostSpace: CrewSpace?
    /// The Revoke sheet is open: when it closes, what gives access may have changed.
    var revoking = false
    let manage: (Bool, String?) -> Void
    let focus: (String) -> Bool
    /// Opens the crew board (switches to inline Board tab when active, or opens the sheet).
    var board: () -> Void = {}
    /// Tells the header what its "⋯" menu offers; nil when there is no crew to act on.
    var menuChanged: (CrewRosterMenu?) -> Void = { _ in }
    /// The agents by terminal address, which follow Herdr's events; a pane id is the address on Core.
    var agents: [String: WoolooAgent] = [:]
    var times = AgentTimes()
    var activePaneID: String? = nil
    @State private var missingTerminal: String?
    @State private var manifest: CrewReply?
    @State private var terminals: [CoreTerminal] = []
    /// Where the roles run; empty for a crew of this Mac.
    @State private var star = CrewRosterStar()
    @State private var problem: String?
    @State private var retry = 0
    /// The crew may give a machine access to this Mac.
    @State private var givesAccess = false
    /// The installed Claude, read again at most every five minutes.
    @State private var installedClaude: CrewClaudeAvailability.Version?
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        let current = space != nil && boardModel.identity == space?.identity
        return VStack(alignment: .leading, spacing: 3) {
            if let space {
                if let run = start.run, run.identity == space.identity {
                    startProgress(run)
                } else if let outcome = start.outcome, outcome.identity == space.identity {
                    startOutcome(outcome)
                }
                if let run = restart.run, run.identity == space.identity {
                    restartProgress(run)
                } else if let outcome = restart.outcome, outcome.identity == space.identity {
                    restartOutcome(outcome)
                }
                if let manifest {
                    if manifest.exists == false {
                        note("Create a crew to define roles for this Space.")
                        Button(CrewRosterAction.setUp.title) { manage(false, nil) }
                            .buttonStyle(.link)
                            .font(.system(size: typography.secondary))
                            .padding(.horizontal, 8)
                    } else {
                        let content = current ? boardModel.board?.content : nil
                        let decisions = CrewRoster.decisions(content)
                        if current, let notice = CrewBoardNotice.make(
                            message: boardModel.message, state: boardModel.board?.state,
                            lastRead: boardModel.lastRead, hasContent: content != nil) {
                            boardNotice(notice)
                        }
                        if !decisions.isEmpty {
                            // The Board tab lists them when it is there.
                            if !showsBoardTab { urgentDecisions(decisions, manifest: manifest) }
                        }
                        let rows = CrewRoster.rows(roles: manifest.roles.map(\.name), writer: manifest.writer,
                                                   terminals: terminals, states: agents.mapValues(\.state), board: content,
                                                   installed: installedClaude, star: star)
                        if let problem = star.problem { note(problem) }
                        if let problem = star.writerProblem {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .font(.system(size: typography.caption)).foregroundStyle(theme.warningText)
                                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
                        }
                        ForEach(rows) { row in
                            roleRow(row)
                            if let copy = row.copy { copyNotice(copy, of: row.name) }
                        }
                        let idle = CrewRestart.idleRoles(rows, role: \.name, offer: { $0.restart })
                        if !idle.isEmpty, restart.run == nil, start.run == nil {
                            Button("Restart Idle Roles (\(idle.count))") { restartRoles(idle) }
                                .buttonStyle(.link)
                                .font(.system(size: typography.secondary))
                                .padding(.horizontal, 8)
                                .help("Restart the roles that run an older Claude and are idle, to apply the update. "
                                      + "Each resumes its conversation.")
                        }
                        let showStart = terminals.isEmpty && manifest.supported && start.run == nil
                        let showBoard = !showsBoardTab && current && boardModel.board?.state == .ready
                        if showStart || showBoard {
                            HStack(spacing: 6) {
                                if showStart {
                                    Button(CrewRosterAction.preview.title) { manage(true, nil) }
                                }
                                if showStart && showBoard {
                                    Text("·").foregroundStyle(theme.subtext).accessibilityHidden(true)
                                }
                                if showBoard {
                                    Button("Open Board…", action: board)
                                }
                            }
                            .buttonStyle(.link)
                            .font(.system(size: typography.secondary))
                            .padding(.horizontal, 8)
                            .padding(.top, 4)
                        }
                    }
                } else if problem == nil {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Loading crew…")
                            .font(.system(size: typography.secondary))
                            .dimForeground()
                    }
                    .padding(.horizontal, 8)
                }
                if let problem {
                    note(problem)
                    HStack(spacing: 6) {
                        Button("Retry") { retry += 1 }
                        Text("·").foregroundStyle(theme.subtext).accessibilityHidden(true)
                        Button(CrewRosterAction.manage.title) { manage(false, nil) }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: typography.secondary))
                    .padding(.horizontal, 8)
                }
            } else {
                note(unavailable)
            }
            // Where there is no "⋯" menu to hold it: the crew's file is gone or can't be read, or the connection is lost. Someone who types in the
            // hub can do all three.
            if let target = space ?? lostSpace, givesAccess, manifest == nil || manifest?.exists == false {
                Button(CrewRosterAction.revoke.title) { revoke(target) }
                    .buttonStyle(.link)
                    .font(.system(size: typography.secondary))
                    .padding(.horizontal, 8)
                    .help("End what machines can reach in \(target.label).")
            }
        }
        .onChange(of: menu, initial: true) { _, menu in menuChanged(menu) }
        .task(id: [retry, boardModel.manifestVersion, editing ? 1 : 0, revoking ? 1 : 0]) {
            // Once, also for a crew that can't be read. The loop below asks again each time it has listed the crew's terminals.
            await lookForAccess()
        }
        .alert("Terminal unavailable", isPresented: Binding(get: { missingTerminal != nil }, set: { if !$0 { missingTerminal = nil } })) {
            Button("OK") { missingTerminal = nil }
        } message: {
            Text("The terminal for " + (missingTerminal ?? "this role") + " is no longer available. The roster has been refreshed.")
        }
        .task(id: [retry, boardModel.manifestVersion, editing ? 1 : 0]) {
            // Also while the editor is open: a save changes the roles, and the roster follows it.
            guard let space else { return }
            do {
                let incoming = try await boardModel.inspect(identity: space.identity) { try await space.read(.inspect) }
                // Before the rows: a role on a machine is never said to be not running, also while core's list fails.
                let places = incoming.exists == true ? await space.rosterPlaces(incoming) : CrewRosterStar()
                try Task.checkCancellation()
                if star != places { star = places }
                manifest = incoming
                terminals = []
                problem = nil
                guard incoming.exists == true else { return }
                while !Task.isCancelled {
                    do {
                        let (live, now) = try await space.roster(incoming)
                        try Task.checkCancellation()
                        // Cached for five minutes: only a role that is running can be behind.
                        if live.contains(where: { $0.labels[CrewRestart.versionLabel] != nil && !$0.address.contains("/") }) {
                            installedClaude = await CrewClaudeAvailability.installedVersion()
                        }
                        terminals = live
                        if star != now { star = now }
                        problem = nil
                    } catch {
                        guard !Task.isCancelled else { return }
                        terminals = []
                        star = star.unread
                        problem = error.localizedDescription
                    }
                    await lookForAccess()
                    try await Task.sleep(for: .seconds(5))
                }
            } catch {
                guard !Task.isCancelled else { return }
                manifest = nil
                terminals = []
                problem = error.localizedDescription
            }
        }
    }

    /// Files of this Mac and terminals the app already knows (`crewGivesAccess`).
    private func lookForAccess() async {
        guard let target = space ?? lostSpace else { return }
        let gives = await target.givesAccess(crew: manifest?.crew)
        if !Task.isCancelled, givesAccess != gives { givesAccess = gives }
    }

    /// The start under way: what it is starting, how many roles are up, and a way to stop it.
    private func startProgress(_ run: CrewStartModel.Run) -> some View {
        let title = run.cancelling ? "Stopping…" : "Starting \(run.roles.isEmpty && run.board == nil ? "the crew" : (run.roles + (run.board == nil ? [] : ["the board"])).joined(separator: ", "))…"
        let count = run.started > 0 && !run.cancelling ? "\(run.started) started" : nil
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(2)
                    if let count { Text(count).font(.system(size: typography.caption)).dimForeground() }
                }
                .font(.system(size: typography.secondary))
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel([title, count].compactMap { $0 }.joined(separator: ", "))
            Spacer(minLength: 0)
            Button("Cancel") { start.cancel() }
                .buttonStyle(.link)
                .font(.system(size: typography.secondary))
                .disabled(run.cancelling)
        }
        .padding(.horizontal, 8)
    }

    /// The restart under way: which roles, and a way to stop it after the one being restarted.
    private func restartProgress(_ run: CrewRestartModel.Run) -> some View {
        let title = run.cancelling ? "Stopping…" : "Restarting \(run.roles.joined(separator: ", "))…"
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ProgressView().controlSize(.small)
                Text(title).lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button("Cancel") { restart.cancel() }
                .buttonStyle(.link)
                .font(.system(size: typography.secondary))
                .disabled(run.cancelling)
                .help("Stops after the role being restarted; the others are left as they are.")
        }
        .font(.system(size: typography.secondary))
        .padding(.horizontal, 8)
    }

    /// What the last restart said of each role.
    private func restartOutcome(_ outcome: CrewRestartModel.Outcome) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: outcome.failed ? "exclamationmark.triangle" : "checkmark.circle").accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(outcome.lines.enumerated()), id: \.offset) { _, line in
                        Text(line).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Button { restart.dismissOutcome() } label: {
                    Image(systemName: "xmark")
                        .frame(width: typography.metric(20), height: typography.metric(20))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
            .font(.system(size: typography.secondary))
            .foregroundStyle(outcome.failed ? theme.errorText : theme.subtext)
        }
        .padding(.horizontal, 8)
        .accessibilityElement(children: .contain)
    }

    /// What the last start came to: plain for a success or a stop, in the error colour for a failure.
    private func startOutcome(_ outcome: CrewStartModel.Outcome) -> some View {
        let failed = outcome.kind == .failed
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: failed ? "exclamationmark.triangle" : outcome.kind == .started ? "checkmark.circle" : "info.circle")
                    .accessibilityHidden(true)
                Text(outcome.message).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { start.dismissOutcome() } label: {
                    Image(systemName: "xmark")
                        .frame(width: typography.metric(20), height: typography.metric(20))
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
            }
            .font(.system(size: typography.secondary))
            .foregroundStyle(failed ? theme.errorText : theme.subtext)
            if outcome.kind != .started {
                Button(CrewRosterAction.preview.title) { manage(true, nil) }
                    .buttonStyle(.link)
                    .font(.system(size: typography.secondary))
            }
        }
        .padding(.horizontal, 8)
        .accessibilityElement(children: .contain)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: typography.secondary))
            .dimForeground()
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
    }

    /// With no crew yet, the link in the panel is the one thing to do.
    private var menu: CrewRosterMenu? {
        guard let space, let manifest, manifest.exists != false else { return nil }
        return CrewRosterMenu(identity: space.identity, actions: CrewRosterAction.actions(
            exists: manifest.exists, supported: manifest.supported, givesAccess: givesAccess))
    }

    /// Why the board's lines may be missing or old, with the way to try again.
    private func boardNotice(_ notice: CrewBoardNotice) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                Text(notice.title).fixedSize(horizontal: false, vertical: true)
            }
            if let detail = notice.detail {
                Text(detail).font(.system(size: typography.caption)).lineLimit(2)
            }
            if let last = notice.lastRead {
                Text(CrewBoardNotice.lastReadLine(last)).font(.system(size: typography.caption))
            }
            // On their own line: beside the title a narrow sidebar broke every word.
            if notice.offersRetry || notice.offersBoard {
                HStack(spacing: 6) {
                    if notice.offersRetry { Button("Retry") { boardModel.refresh() } }
                    if notice.offersRetry && notice.offersBoard { Text("·").accessibilityHidden(true) }
                    if notice.offersBoard { Button("Open Board…", action: board) }
                }
                .buttonStyle(.link)
            }
        }
        .font(.system(size: typography.secondary))
        .dimForeground()
        .padding(.horizontal, 8)
        .accessibilityElement(children: .contain)
    }

    /// What the crew waits on its owner for, above the roles as "Needs you" is above the agents.
    /// A decision opens the board writer's terminal, where the answer goes.
    private func urgentDecisions(_ decisions: [String], manifest: CrewReply) -> some View {
        let writer = CrewRoster.writerAddress(writer: manifest.writer, terminals: terminals)
        return VStack(alignment: .leading, spacing: 3) {
            AgentGroupTitle("Decisions", isFirst: true)
            ForEach(Array(decisions.prefix(3).enumerated()), id: \.offset) { _, decision in
                CrewDecisionRow(text: decision, answersIn: writer == nil ? nil : manifest.writer) {
                    if let writer { open(writer, for: manifest.writer ?? "the board writer") } else { board() }
                }
            }
            if decisions.count > 3 {
                Button("All \(decisions.count) Decisions…", action: board)
                    .buttonStyle(.link)
                    .font(.system(size: typography.secondary))
                    .padding(.horizontal, 8)
            }
        }
        .padding(.bottom, 4)
    }

    /// Focuses a terminal; when it is gone, says which role's it was.
    private func open(_ address: String, for role: String) {
        if !focus(address) {
            missingTerminal = role
            retry += 1
        }
    }

    /// A second terminal of a role on another machine, with the way to end it. It stops nothing.
    private func copyNotice(_ copy: CrewRosterStar.Copy, of role: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(copy.line, systemImage: "exclamationmark.triangle")
                .foregroundStyle(theme.warningText)
                .fixedSize(horizontal: false, vertical: true)
            if let command = copy.endCommand {
                Button { copyToClipboard(command) } label: {
                    Text("Copy the Command That Ends the One on \(copy.machine)").multilineTextAlignment(.leading)
                }
                .buttonStyle(.link)
                .help("Copies: \(command). Run it in a terminal of this Mac.")
                .accessibilityLabel("Copy the command that ends the terminal of \(role) on \(copy.machine)")
            }
        }
        .font(.system(size: typography.caption))
        .padding(.leading, 24)
        .padding(.trailing, 8)
        .padding(.bottom, 3)
        .accessibilityElement(children: .contain)
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // Apart from the row, whose type takes the compiler seconds to find with these texts in it.
    private func roleHelp(_ row: CrewRosterRow) -> String {
        action(of: row) + (row.isWriter ? " \(row.name) writes the board." : "")
    }

    private func action(of row: CrewRosterRow) -> String {
        if row.addresses.isEmpty {
            if let place = row.place {
                return (row.live ? "\(row.name) runs on \(place.machine), and wooloo shows no terminal of another machine: this row’s menu copies the command that opens it. "
                        : "The crew places \(row.name) on \(place.machine). ") + "Click to edit the role."
            }
            return "No terminal is running for \(row.name). Click to edit the role."
        }
        guard row.restart?.update != nil else { return "Open the terminal for \(row.name)." }
        return "Open the terminal for \(row.name). A newer Claude is installed: its menu restarts it to apply the update, "
            + "resuming the conversation it was started with."
    }

    /// The dot of an agent's state. A role that is not seen on its machine has a question mark instead: a dot, also an empty one, would say
    /// something of it that isn't known.
    @ViewBuilder private func stateMark(_ row: CrewRosterRow) -> some View {
        if let place = row.place, !row.live {
            AgentStatusDot(state: nil).hidden().overlay {
                Image(systemName: "questionmark.circle").font(.system(size: typography.caption, weight: .semibold))
                    .foregroundStyle(place.isWarning ? theme.warningText : theme.subtext)
            }
        } else {
            AgentStatusDot(state: row.state)
        }
    }

    private func roleLabel(_ row: CrewRosterRow) -> String {
        let machine = row.place.map { "on \($0.machine)" }
        // `spokenState` already says where a role that is not seen should be.
        let parts: [String?] = [row.name, machine, row.isWriter ? "board writer" : nil, row.spokenState, row.live ? row.placeLine : nil, row.now,
                                question(row), row.restart?.caption]
        return parts.compactMap { $0 }.joined(separator: ", ")
    }

    /// What the role asks: as the Agents list has it, which follows Herdr's events, else as its terminal said it.
    private func question(_ row: CrewRosterRow) -> String? {
        guard row.needsYou else { return nil }
        return row.addresses.lazy.compactMap { agents[$0]?.says }.first ?? row.says
    }

    private func since(_ row: CrewRosterRow) -> Date? {
        guard let state = row.state else { return nil }
        return row.addresses.lazy.compactMap { times.since($0, in: state) }.first
    }

    /// The role and its state. Where they don't fit, the time goes first and then the machine's name; the role's never does.
    private func roleHeading(_ row: CrewRosterRow) -> some View {
        ViewThatFits(in: .horizontal) {
            roleHeading(row, showsTime: true, namesMachine: true)
            roleHeading(row, showsTime: false, namesMachine: true)
            roleHeading(row, showsTime: false, namesMachine: false)
            roleHeading(row, showsTime: false, namesMachine: false, fits: false)
        }
    }

    private func roleHeading(_ row: CrewRosterRow, showsTime: Bool, namesMachine: Bool, fits: Bool = true) -> some View {
        let rests = !row.live || row.state == .idle
        return HStack(spacing: 7) {
            stateMark(row).accessibilityHidden(true)
            Text(row.name)
                .font(.system(size: typography.body, weight: .medium))
                .foregroundStyle(rests ? AnyShapeStyle(theme.subtext) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .fixedSize(horizontal: fits, vertical: false)
            if row.addresses.count > 1 {
                Text("×\(row.addresses.count)")
                    .font(.system(size: typography.caption))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if let place = row.place {
                HStack(spacing: 3) {
                    Image(systemName: "network")
                    if namesMachine { Text(place.machine).lineLimit(1) }
                }
                .font(.system(size: typography.caption))
                .foregroundStyle(.secondary)
                .fixedSize()
            }
            Spacer(minLength: 0)
            if let word = row.stateWord {
                AgentStateText(word: word, state: row.state, since: showsTime ? since(row) : nil)
                    .font(.system(size: typography.secondary))
                    .fixedSize()
            }
        }
    }

    /// A role: its name and state, what the board says it is doing, and what it asks. Clicking opens its
    /// terminal; editing the role is in its context menu.
    private func roleRow(_ row: CrewRosterRow) -> some View {
        Button {
            if let address = row.addresses.first { open(address, for: row.name) } else { manage(false, row.name) }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                roleHeading(row)
                Group {
                    if let line = row.placeLine, let place = row.place {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if place.isWarning { Image(systemName: "exclamationmark.triangle") }
                            Text(line).fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(place.isWarning ? AnyShapeStyle(theme.warningText) : AnyShapeStyle(.secondary))
                    }
                    if let now = row.now { Text(now).lineLimit(2) }
                    if let line = row.boardLine { Text(line).lineLimit(1) }
                    if let caption = row.restart?.caption {
                        Text(caption).font(.system(size: typography.caption)).lineLimit(2)
                    }
                }
                .font(.system(size: typography.secondary))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .padding(.leading, 13)
                if let question = question(row) { AgentSaysText(question) }
            }
            .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
        .sidebarRow(selected: activePaneID.map(row.addresses.contains) == true)
        .contextMenu {
            Button("Edit \(row.name)…") { manage(false, row.name) }
            ForEach(Array(zip(row.addresses, row.openTitles)), id: \.0) { address, title in
                Button(title) { open(address, for: row.name) }
            }
            if let command = row.place?.openCommand {
                Button("Copy the Command That Opens Its Terminal") { copyToClipboard(command) }
            }
            if let offer = row.restart {
                Divider()
                Button(offer.title) { restartRoles([row.name]) }
                    .disabled(!offer.isReady || restart.run != nil || start.run != nil)
                if let why = offer.unavailable { Text(why) }
            }
        }
        .help(roleHelp(row))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(roleLabel(row))
        .accessibilityHint(row.addresses.isEmpty ? "Opens the role’s settings" : "Opens its terminal")
        .accessibilityAction(named: "Edit Role") { manage(false, row.name) }
        .accessibilityAction(named: row.restart?.title ?? "Restart Claude") {
            if row.restart?.isReady == true, restart.run == nil, start.run == nil { restartRoles([row.name]) }
        }
    }
}

/// What the roster offers for the project's crew: "Set Up" as a link while there is none, the
/// rest in its "⋯" menu.
enum CrewRosterAction: Hashable {
    case setUp, manage, preview, board, revoke

    var title: String {
        switch self {
        case .setUp: "Set Up Crew…"
        case .manage: "Manage Crew…"
        case .preview: "Start Crew…"
        case .board: "Crew Board…"
        case .revoke: CrewRevokeWords.action
        }
    }

    /// Bring Crew Up is Start Crew…, so only Start Crew… is listed; a crew wooloo can't edit, it can't start.
    /// Revoke does not depend on a plan: it is there whenever a machine may have access.
    static func actions(exists: Bool?, supported: Bool, givesAccess: Bool = false) -> [CrewRosterAction] {
        if exists == false { return [.setUp] }
        return (supported ? [.manage, .preview, .board] : [.manage, .board]) + (givesAccess ? [.revoke] : [])
    }
}
