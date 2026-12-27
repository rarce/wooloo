import AppKit
import SwiftUI

/// One surface for per-window membership and Herdr-owned SSH profile administration.
struct HerdrConnectionsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    @ObservedObject var destinations: HerdrDestinations
    @ObservedObject var documents: WorkspaceDocumentStore
    @ObservedObject var catalog: HerdrConnectionCatalog
    @ObservedObject var runtime: HerdrRuntimeModel
    let closeConnection: (HerdrStore) async -> Void
    @State private var selection: String?
    @State private var operation = false
    @State private var error: String?
    @State private var adding = false
    @State private var machinesTab = false
    @State private var machineSelection: String?
    @State private var sessionHostID: String?
    @AppStorage(HerdrCoreSupport.settingKey) private var coreEnabled = false

    private var machines: [HerdrMachineProfile] { catalog.machines + coreHosts }
    private var sessionHost: HerdrMachineProfile? { machines.first { $0.id == sessionHostID } }
    @State private var session = "default"
    @State private var target = ""
    @State private var label = ""
    /// Adds a herdr-core session instead of a Herdr TUI one; offered behind `HerdrCoreSupport`.
    @State private var usesCore = false
    /// Hosts wooloo keeps itself for herdr-core over SSH (`WoolooHostProfiles`).
    @State private var coreHosts = WoolooHostProfiles.load()
    @State private var rename: HerdrMachineProfile?
    @State private var newLabel = ""
    @State private var confirmation: ProfileAction?
    /// The herdr-core host waiting for the user to confirm an install, and the last result.
    @State private var installHost: HerdrMachineProfile?
    @State private var installNotice: String?
    @State private var noticeHostID: String?

    private struct ProfileAction: Identifiable {
        let profile: HerdrMachineProfile
        let command: String
        var id: String { profile.id + command }
        var title: String {
            switch command {
            case "remove": "Remove saved SSH profile?"
            case "disable": "Disable SSH profile?"
            default: "Enable SSH profile?"
            }
        }
    }

    private var connections: [HerdrWindowConnection] {
        var result = catalog.sessions.map { HerdrWindowConnection(session: $0.name) }
        for item in destinations.stores.filter({ $0.machine == nil }).map(HerdrWindowConnection.init)
            + destinations.retired.filter({ $0.machine == nil }) where !result.contains(where: { $0.id == item.id }) {
            result.append(item)
        }
        result.sort { $0.session == "default" ? $1.session != "default" : $1.session != "default" && $0.session < $1.session }
        for profile in catalog.machines {
            result.append(HerdrWindowConnection(session: profile.session, machine: profile))
        }
        for host in coreHosts {
            result.append(HerdrWindowConnection(session: host.session, machine: host, backend: .core))
        }
        for item in destinations.stores.map(HerdrWindowConnection.init) + destinations.retired
            where item.machine != nil && !result.contains(where: { $0.id == item.id }) {
            result.append(item)
        }
        return result
    }
    private var selected: HerdrWindowConnection? { connections.first { $0.id == selection } }
    private var drafts: [WorkspaceDocument] { documents.preservedTextDrafts }
    private func opened(_ connection: HerdrWindowConnection) -> HerdrStore? {
        destinations.stores.first { $0.contextID == connection.id }
    }
    private func nativeSession(_ connection: HerdrWindowConnection) -> HerdrLocalSession? {
        guard connection.backendKind == .tui else { return nil }
        return catalog.sessions.first { $0.name == connection.session }
    }
    private func status(_ connection: HerdrWindowConnection) -> String {
        if let store = opened(connection), store.isConnected { return "Connected" }
        if connection.backendKind == .core {
            guard let store = opened(connection) else { return "herdr-core · not open" }
            return store.errorMessage ?? "Connecting…"
        }
        if let profile = connection.machine {
            if !catalog.machinesLoaded { return "Checking saved profile…" }
            if !catalog.machines.contains(where: { $0 == profile }) { return "Profile changed or removed" }
            return profile.enabled ? "Server state not verified" : "Profile disabled"
        }
        return nativeSession(connection)?.status ?? "State not verified"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Connections").font(.system(size: typography.title, weight: .semibold))
                    Text("Herdr sessions on this Mac and on your SSH machines").foregroundStyle(theme.subtext)
                }
                Spacer()
                Button(machinesTab ? "Add Machine…" : "Add Session…", systemImage: "plus") {
                    session = "default"
                    target = ""
                    label = ""
                    sessionHostID = nil
                    usesCore = false
                    error = nil
                    adding = true
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("Manage", selection: $machinesTab) {
                Text("Sessions").tag(false)
                Text("Machines").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            HSplitView {
                if machinesTab {
                    List(machines, selection: $machineSelection) { host in
                        VStack(alignment: .leading) {
                            Label(host.label, systemImage: "network")
                            Text(host.target).font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                        }
                        .listRowSelection(machineSelection == host.id, theme)
                        .tag(host.id)
                    }
                    .scrollContentBackground(.hidden).background(theme.sidebarBackground)
                    .frame(minWidth: 245, idealWidth: 280)
                } else {
                    List(selection: $selection) {
                        ForEach(connections) { connection in
                            VStack(alignment: .leading, spacing: 4) {
                                Label(connection.label, systemImage: connection.machine == nil ? "desktopcomputer" : "network")
                                    .fontWeight(.medium)
                                Text(status(connection)).font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                                Text(opened(connection) == nil ? "Not open in this window" : "Open in this window")
                                    .font(.system(size: typography.caption))
                            }
                            .padding(.vertical, 4)
                            .listRowSelection(selection == connection.id, theme)
                            .tag(connection.id)
                        }
                    }
                    .scrollContentBackground(.hidden).background(theme.sidebarBackground)
                    .frame(minWidth: 245, idealWidth: 280)
                }
                Group {
                    if machinesTab {
                        if let host = machines.first(where: { $0.id == machineSelection }) {
                            machineDetail(host)
                        } else { ContentUnavailableView("Choose an SSH machine", systemImage: "network") }
                    } else if let selected { detail(selected) }
                    else { ContentUnavailableView("Choose a connection", systemImage: "network") }
                }
                .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.leading, 18)
            }
            .frame(minHeight: 280, idealHeight: 350)
            if !machinesTab && !drafts.isEmpty {
                DisclosureGroup("Preserved drafts (\(drafts.count))") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(drafts) { document in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(document.title)
                                        Text("\(document.location.machineLabel) · \(document.location.session) · \(document.location.workspaceLabel)")
                                            .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                                    }
                                    Spacer()
                                    Button("Save a Copy…") { export(document) }
                                }
                            }
                        }
                    }.frame(maxHeight: 130)
                }
            }
            HStack {
                Button("Refresh", systemImage: "arrow.clockwise") { coreHosts = WoolooHostProfiles.load(); catalog.refresh() }
                Button("Set Up Local Herdr…") {
                    dismiss()
                    runtime.reopenSetup()
                }
                .help("Use the included Herdr or choose your own Herdr for this Mac.")
                if catalog.busy || operation { ProgressView().controlSize(.small) }
                Spacer()
                Text("Herdr: \(HerdrRuntimePaths.configRoot.path)").font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                    .textSelection(.enabled)
            }
            if let error = error ?? catalog.error {
                Text(error).font(.system(size: typography.caption)).foregroundStyle(theme.errorText).textSelection(.enabled)
                if let failure = runtime.serverStartFailure, failure.message == error, let log = failure.log {
                    Button("Show Log") { AppActions.reveal(log.path) }
                }
            }
        }
        .padding(20)
        .frame(width: 760)
        .modifier(ConnectionsAppearance(theme: theme, typography: typography))
        .disabled(operation)
        .interactiveDismissDisabled(operation)
        .onAppear {
            selection = destinations.isActiveDestinationOpen ? destinations.active.contextID : destinations.retired.last?.id
            catalog.refresh()
        }
        .task(id: destinations.recoverySpaces) { await documents.recoverConnectionDrafts(in: destinations.recoverySpaces) }
        .sheet(isPresented: $adding) { addForm }
        .alert("Rename SSH Profile", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } })) {
            TextField("Label", text: $newLabel)
            Button("Save") {
                if let rename { perform(["rename", rename.id, "--label", newLabel], expected: rename) }
                rename = nil
            }.disabled(newLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) { rename = nil }
        }
        .alert(confirmation?.title ?? "SSH profile", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })) {
            Button("Confirm", role: confirmation?.command == "enable" ? nil : .destructive) {
                if let confirmation { perform([confirmation.command, confirmation.profile.id], expected: confirmation.profile) }
                confirmation = nil
            }
            Button("Cancel", role: .cancel) { confirmation = nil }
        } message: {
            Text("\(confirmation?.profile.label ?? "") · \(confirmation?.profile.target ?? "") · \(confirmation?.profile.session ?? "")\n\nThis changes Herdr's saved catalog for every client using it. Remote files and sessions remain on the host.")
        }
    }

    @ViewBuilder
    private func detail(_ connection: HerdrWindowConnection) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(connection.session).font(.system(size: typography.heading, weight: .semibold)).textSelection(.enabled)
            Text((connection.machine.map { "SSH · \($0.label) · \($0.target)" } ?? "Local · This Mac")
                 + (connection.backendKind == .core ? " · herdr-core" : ""))
                .foregroundStyle(theme.subtext).textSelection(.enabled)
            Text(status(connection))
            if let native = nativeSession(connection), connection.machine == nil, let failure = native.connectionError {
                Text(failure).font(.system(size: typography.caption)).foregroundStyle(theme.subtext).textSelection(.enabled)
            }
            if let store = opened(connection) {
                // What the session needs first: start it when stopped, show it when another
                // connection is in front. Removing comes last.
                VStack(alignment: .leading, spacing: 8) {
                    if connection.machine == nil, nativeSession(connection)?.isVerifiedStopped == true {
                        Button("Start and Connect") { open(connection, start: true) }
                            .buttonStyle(.borderedProminent)
                    }
                    if store !== destinations.active {
                        Button("Show in This Window") { destinations.select(store); dismiss() }
                            .disabled(!store.destinationEnabled)
                    }
                    Button("Remove from This Window", systemImage: "xmark") {
                        operation = true
                        Task { await closeConnection(store); operation = false }
                    }
                }
                Text("Removing closes only this window's connection. Herdr keeps the session and its data.")
                    .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
            } else if connection.backendKind == .core {
                let current = connection.machine?.enabledProfile(in: machines)
                Button("Open in This Window") {
                    guard connection.machine == nil || current != nil else { return }
                    openCore(session: connection.session, machine: current)
                }.buttonStyle(.borderedProminent)
                .disabled(connection.machine != nil && current == nil)
            } else if let profile = connection.machine {
                if catalog.machines.contains(profile) {
                    Button("Open in This Window") { openRemote(profile) }
                        .buttonStyle(.borderedProminent).disabled(!profile.enabled || !catalog.machinesLoaded)
                } else {
                    Text("This profile has changed or was removed. Its previous context and drafts are preserved.")
                        .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                }
            } else if let native = nativeSession(connection) {
                Button(native.isVerifiedStopped ? "Start and Open" : native.running ? "Open in This Window" : "Check State") {
                    if native.connectionError != nil { catalog.refresh() }
                    else { open(connection, start: native.isVerifiedStopped) }
                }.buttonStyle(.borderedProminent)
            } else {
                Button("Check State") { catalog.refresh() }
            }
            Spacer(minLength: 0)
        }
    }

    private func machineDetail(_ host: HerdrMachineProfile) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(host.label).font(.system(size: typography.heading, weight: .semibold))
            Text(WoolooHostProfiles.isOwned(host) ? "herdr-core · Default session: \(host.session)" : "Herdr SSH profile · \(host.enabled ? "Enabled" : "Disabled") · \(host.session)")
                .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
            Text(host.target).foregroundStyle(theme.subtext).textSelection(.enabled)
            if coreEnabled {
                Button("Install herdr-core \(HerdrCoreInstall.version) on This Host…") { installHost = host }
                    .disabled(operation || !host.enabled)
                    .alert("Install herdr-core on \(host.label)?", isPresented: Binding(
                        get: { installHost == host }, set: { if !$0 { installHost = nil } })) {
                        Button("Install") { install(on: host) }
                        Button("Cancel", role: .cancel) { installHost = nil }
                    } message: {
                        Text("wooloo downloads herdr-core \(HerdrCoreInstall.version) from releases.herdr.dev, checks it against the checksum built into wooloo, and installs it in ~/.local/bin on the host. On a Mac host it also checks Herdr's code signature and installs Herdr Core.app in ~/.local/share/herdr-core, with links in ~/.local/bin, as herdr.dev/core's installer does. A herdr-core that is already there is kept.")
                    }
                if let installNotice, noticeHostID == host.id {
                    Text(installNotice).font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                }
            }
            if WoolooHostProfiles.isOwned(host) {
                Button("Remove Saved Host", role: .destructive) {
                    do {
                        try WoolooHostProfiles.remove(id: host.id)
                        coreHosts = WoolooHostProfiles.load()
                        machineSelection = nil
                    } catch { self.error = error.localizedDescription }
                }.disabled(destinations.stores.contains { $0.machine?.id == host.id })
            }
            if let profile = catalog.machines.first(where: { $0.id == host.id }) {
                Divider()
                Text("Saved SSH profile").fontWeight(.medium)
                Text("Changes affect clients that use this Herdr catalog.").font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                HStack {
                    Button("Rename…") { rename = profile; newLabel = profile.label }
                    Button(profile.enabled ? "Disable…" : "Enable…") {
                        confirmation = ProfileAction(profile: profile, command: profile.enabled ? "disable" : "enable")
                    }
                }
                Button("Remove Saved Profile…", role: .destructive) {
                    confirmation = ProfileAction(profile: profile, command: "remove")
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(machinesTab ? "Add SSH Machine" : "Add Session").font(.system(size: typography.title, weight: .semibold))
            Toggle("Offer herdr-core sessions (preview)", isOn: $coreEnabled)
                .onChange(of: coreEnabled) { _, enabled in
                    if !enabled {
                        usesCore = false
                        sessionHostID = nil
                    }
                }
            if coreEnabled {
                Picker("Backend", selection: $usesCore) {
                    Text("Herdr (TUI)").tag(false)
                    Text("herdr-core").tag(true)
                }.pickerStyle(.segmented)
                .onChange(of: usesCore) { _, core in
                    if !core, let sessionHost {
                        if WoolooHostProfiles.isOwned(sessionHost) { sessionHostID = nil }
                        else { session = sessionHost.session }
                    }
                }
            }
            if machinesTab {
                TextField("SSH alias, user@host, or ssh://user@host:port", text: $target)
                TextField("Label (optional)", text: $label)
            } else {
                Picker("Machine", selection: $sessionHostID) {
                    Text("This Mac").tag(nil as String?)
                    ForEach(machines.filter { $0.enabled && (usesCore || !WoolooHostProfiles.isOwned($0)) }) { host in
                        Text(host.label).tag(Optional(host.id))
                    }
                }.onChange(of: sessionHostID) { _, _ in
                    if let sessionHost { session = sessionHost.session }
                }
            }
            TextField(machinesTab ? "Default session" : "Session name", text: $session)
                .disabled(!machinesTab && sessionHost != nil && !usesCore)
            if !machinesTab && !usesCore && sessionHost != nil {
                Text("Herdr opens the remote session configured in this SSH profile.")
                    .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
            }
            HStack {
                Button("Cancel") { adding = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(machinesTab ? (usesCore ? "Save Machine" : "Prepare and Save Machine") : "Open Session") { add() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!validForm)
            }
        }.padding(20).frame(width: 500)
            .modifier(ConnectionsAppearance(theme: theme, typography: typography))
            .disabled(operation).interactiveDismissDisabled(operation)
    }

    private func open(_ connection: HerdrWindowConnection, start: Bool) {
        operation = true
        Task {
            defer { operation = false }
            let checked = await BlockingWork.run { Result { try WorkspaceFiles.localSessions() } }
            let current: HerdrLocalSession?
            do {
                current = try checked.get().first { $0.name == connection.session }
                if let failure = current?.connectionError { throw WorkspaceFileError.message(failure) }
                if !start, current?.running != true {
                    throw WorkspaceFileError.message("The session is no longer running. Refresh it, then choose Start and Open.")
                }
            } catch { self.error = error.localizedDescription; return }
            if start {
                guard await runtime.startServer(session: connection.session) else {
                    error = runtime.serverStartFailure.flatMap { $0.session == connection.session ? $0.message : nil }
                        ?? "Another Herdr operation is running. Retry when it finishes."
                    return
                }
            }
            guard destinations.isRunning else { return }
            destinations.localSession(connection.session)
            selection = connection.id
            catalog.refresh()
        }
    }

    private func install(on host: HerdrMachineProfile) {
        installHost = nil
        noticeHostID = host.id
        operation = true
        installNotice = "Installing herdr-core on \(host.label)…"
        Task {
            defer { operation = false }
            do {
                let current = try await verifiedCoreHost(host)
                switch try await WorkspaceFiles.blocking(on: current, { try HerdrCoreInstall.install(on: current) }) {
                case .present(let path): installNotice = "herdr-core is already installed on this host (\(path)); nothing was changed."
                case .installed(let path): installNotice = "Installed herdr-core \(HerdrCoreInstall.version) at \(path)."
                }
            } catch {
                installNotice = nil
                self.error = error.localizedDescription
            }
        }
    }

    private func openCore(session: String, machine: HerdrMachineProfile?) {
        operation = true
        Task {
            defer { operation = false }
            do {
                var current: HerdrMachineProfile?
                if let machine { current = try await verifiedCoreHost(machine) }
                guard destinations.isRunning else { return }
                destinations.openCore(session: session, machine: current)
                selection = HerdrWindowConnection(session: session, machine: current, backend: .core).id
            } catch { self.error = error.localizedDescription }
        }
    }

    private func verifiedCoreHost(_ expected: HerdrMachineProfile) async throws -> HerdrMachineProfile {
        let profiles: [HerdrMachineProfile]
        if WoolooHostProfiles.isOwned(expected) {
            coreHosts = WoolooHostProfiles.load()
            profiles = coreHosts
        } else {
            profiles = await catalog.freshMachines() ?? []
        }
        guard let current = expected.enabledProfile(in: profiles) else {
            throw WorkspaceFileError.message("The saved machine changed or is unavailable. Refresh and choose it again.")
        }
        return current
    }

    private func openRemote(_ profile: HerdrMachineProfile) {
        operation = true
        Task {
            defer { operation = false }
            guard let profiles = await catalog.freshMachines(), profiles.contains(profile) else {
                error = "The saved profile could not be verified or has changed. Refresh and choose it again."
                return
            }
            destinations.refresh(profiles)
            destinations.openMachine(profile)
            selection = profile.contextID(session: profile.session)
        }
    }

    private var validForm: Bool {
        let name = session.trimmingCharacters(in: .whitespacesAndNewlines)
        let ssh = target.trimmingCharacters(in: .whitespacesAndNewlines)
        return (usesCore ? name.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil : HerdrSessionName.isValid(name))
            && (!machinesTab || (!ssh.isEmpty && !ssh.hasPrefix("-")))
            && (machinesTab || sessionHostID == nil || sessionHost?.enabled == true)
    }

    private func add() {
        let name = session.trimmingCharacters(in: .whitespacesAndNewlines)
        if usesCore, coreEnabled {
            adding = false
            if machinesTab {
                do {
                    let host = try WoolooHostProfiles.add(target: target, label: label, session: name)
                    coreHosts = WoolooHostProfiles.load()
                    machineSelection = host.id
                } catch { self.error = error.localizedDescription }
            } else {
                openCore(session: name, machine: sessionHost)
            }
            return
        }
        if !machinesTab {
            adding = false
            if let sessionHost {
                openRemote(sessionHost)
                return
            }
            // The session might have changed since the catalog was read. Do not turn an
            // authentication/permission error into an attempted server start.
            if let known = catalog.sessions.first(where: { $0.name == name }), known.connectionError != nil {
                error = "The session state could not be verified. Refresh it before starting."
                return
            }
            open(HerdrWindowConnection(session: name), start: true)
            return
        }
        let ssh = target.trimmingCharacters(in: .whitespacesAndNewlines)
        var arguments = ["add", ssh, "--remote-session", name]
        if !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { arguments += ["--label", label] }
        let oldIDs = Set(catalog.machines.map(\.id))
        operation = true
        Task {
            defer { operation = false }
            do {
                try await catalog.manage(arguments)
                destinations.refresh(catalog.machines)
                if let profile = catalog.machines.first(where: { !oldIDs.contains($0.id) && $0.target == ssh && $0.session == name }) {
                    machineSelection = profile.id
                }
                adding = false
            } catch { self.error = error.localizedDescription; adding = false }
        }
    }

    private func perform(_ arguments: [String], expected: HerdrMachineProfile) {
        guard catalog.machines.contains(expected) else {
            error = "The SSH profile changed. Refresh and try again."
            return
        }
        operation = true
        Task {
            defer { operation = false }
            do {
                try await documents.flushPersistence()
                try await catalog.manage(arguments, expected: expected)
                destinations.refresh(catalog.machines)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func export(_ document: WorkspaceDocument) {
        guard document.canSave else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = document.isUntitled ? "Draft.txt" : (document.path as NSString).lastPathComponent
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let text = document.text
            Task {
                let result = await BlockingWork.run { Result { try Data(text.utf8).write(to: url, options: .atomic) } }
                if case .failure(let failure) = result { error = failure.localizedDescription }
            }
        }
    }
}

/// The window's text, type size, accent and ground, which a sheet does not take from the window by itself (#584).
private struct ConnectionsAppearance: ViewModifier {
    let theme: WoolooTheme
    let typography: WoolooTypography

    func body(content: Content) -> some View {
        content
            .font(.system(size: typography.body))
            .foregroundStyle(theme.text)
            .tint(theme.accent)
            .background(theme.contentBackground)
            .preferredColorScheme(theme.colorScheme)
    }
}
