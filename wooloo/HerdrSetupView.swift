import AppKit
import SwiftUI

struct HerdrSetupView: View {
    @ObservedObject var runtime: HerdrRuntimeModel
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    @State private var useBundled = true
    @State private var folder: URL?
    @State private var executable = HerdrRuntimePaths.externalCandidates.first(where: FileManager.default.isExecutableFile(atPath:))
        .map { URL(fileURLWithPath: $0) }
    @State private var existingSession = "default"
    /// The sessions the chosen Herdr says are running, and the one setup suggests.
    @State private var runningSessions: [String] = []
    @State private var detectedSession: String?
    /// Setup preselects nothing once the user has made a choice of their own.
    @State private var hasChosen = false
    /// A reopened setup whose managed session has Spaces only connects to it.
    @State private var hasSpaces = false
    /// The herdr-core option, offered while herdr-core connections are turned on in Settings.
    @State private var usesCore = false
    @State private var coreExecutable = HerdrCoreSupport.locateLocal()
    @State private var coreSession = "default"
    @State private var confirmsCoreInstall = false
    @State private var installingCore = false
    @State private var coreInstallNotice: String?

    private enum Choice: Hashable { case bundled, existing, core }
    private var choice: Binding<Choice> {
        Binding(get: { usesCore ? .core : useBundled ? .bundled : .existing },
                set: {
                    hasChosen = true
                    usesCore = $0 == .core
                    if $0 != .core { useBundled = $0 == .bundled }
                })
    }

    private var trimmedSession: String { existingSession.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Offers the Herdr already running on this Mac instead of a new, empty session.
    private func findSessions() async {
        runningSessions = []
        detectedSession = nil
        guard let executable else { return }
        let path = executable.path
        let listed = await BlockingWork.run { Result { try WorkspaceFiles.localSessions(executable: path) } }
        guard !Task.isCancelled, case .success(let sessions) = listed else { return }
        // The managed session is wooloo's own, not a Herdr the user already had; so is a server an
        // earlier install left under its default name.
        let others = sessions.filter { $0.name != runtime.managedSessionName }
        let suggestion = HerdrSetupSuggestion.choose(externalExecutable: executable, sessions: others)
        guard let session = suggestion.session else { return }
        runningSessions = HerdrSetupSuggestion.running(others)
        detectedSession = session
        if !runningSessions.contains(existingSession) { existingSession = session }
        if !hasChosen, folder == nil, !runtime.isBusy {
            useBundled = !suggestion.existing
            existingSession = session
        }
    }

    /// Installs herdr-core on this Mac after the user confirmed it, then finds it as on launch.
    private func installCore() {
        installingCore = true
        coreInstallNotice = "Installing herdr-core \(HerdrCoreInstall.version)…"
        Task {
            defer { installingCore = false }
            do {
                let (outcome, found) = try await WorkspaceFiles.blocking(on: nil) {
                    (try HerdrCoreInstall.installLocally(), HerdrCoreSupport.locateLocal())
                }
                coreExecutable = found
                switch outcome {
                case .present(let path): coreInstallNotice = "herdr-core is already installed (\(path)); nothing was changed."
                case .installed(let path): coreInstallNotice = "Installed herdr-core \(HerdrCoreInstall.version) at \(path)."
                }
            } catch {
                coreInstallNotice = error.localizedDescription
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 24)
                Image(systemName: "terminal.fill")
                    .font(.system(size: typography.metric(24), weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(spacing: 8) {
                    Text("Welcome to wooloo").font(.system(size: typography.title, weight: .semibold))
                    paragraph("A home for your terminals and coding agents.")
                }
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 12) {
                        if let detectedSession {
                            paragraph("Herdr is already running on this Mac (session “\(detectedSession)”). Connect to it to see its Spaces and agents.")
                        }
                        Picker("Herdr to use", selection: choice) {
                            Text("Use included Herdr").tag(Choice.bundled)
                            Text("Use my existing Herdr").tag(Choice.existing)
                            if HerdrCoreSupport.isEnabled { Text("Use herdr-core (preview)").tag(Choice.core) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .accessibilityLabel("Herdr to use")
                        if usesCore {
                            coreOptions
                        } else if useBundled {
                            bundledOptions
                        } else {
                            existingOptions
                        }
                    }
                    .disabled(runtime.isBusy)
                    if let error = runtime.error { failure(error) }
                    actions
                }
                .padding(24)
                .background(theme.sidebarBackground, in: RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: 590)
                Spacer(minLength: 24)
            }
            .padding(24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.contentBackground)
        .task(id: executable) { await findSessions() }
        .task { hasSpaces = await runtime.managedSessionHasSpaces() }
        .onChange(of: runtime.error) { _, error in
            guard let error else { return }
            AccessibilityNotification.Announcement(error).post()
            // A server that stopped since setup opened asks for a folder again.
            Task { hasSpaces = await runtime.managedSessionHasSpaces() }
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(.system(size: typography.body))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: typography.secondary))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var coreOptions: some View {
        if let coreExecutable {
            paragraph("Found herdr-core at \(coreExecutable).")
                .textSelection(.enabled)
        } else {
            HStack {
                paragraph("herdr-core (hc) is not installed on this Mac. wooloo can install it, or you can use its own installer. Its own updater keeps it current either way.")
                Spacer()
                Button("Install herdr-core \(HerdrCoreInstall.version)…") { confirmsCoreInstall = true }
                    .disabled(installingCore)
                Link("Get herdr-core", destination: URL(string: "https://herdr.dev/core")!)
                Button("Check Again") { coreExecutable = HerdrCoreSupport.locateLocal() }
                    .disabled(installingCore)
            }
            .alert("Install herdr-core on this Mac?", isPresented: $confirmsCoreInstall) {
                Button("Install") { installCore() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("wooloo downloads herdr-core \(HerdrCoreInstall.version) from releases.herdr.dev and checks it against the checksum built into wooloo. As herdr.dev/core's installer does, it checks Herdr's code signature and installs Herdr Core.app in ~/.local/share/herdr-core, with hc and herdr-core in ~/.local/bin. A herdr-core that is already there is kept.")
            }
        }
        if let coreInstallNotice {
            note(coreInstallNotice).textSelection(.enabled)
        }
        TextField("Session", text: $coreSession)
            .textFieldStyle(.roundedBorder)
        paragraph("Preview: wooloo keeps its Spaces, tabs and splits in the core, shows the official app's Spaces read-only, and draws terminals itself. Starting a session starts the core if it is not running.")
    }

    @ViewBuilder private var bundledOptions: some View {
        paragraph("wooloo includes Herdr, the server that runs your terminals and agents. Nothing to download and no administrator password.")
        if hasSpaces {
            paragraph("Your “\(runtime.managedSessionName)” session already has Spaces. Connect to open them.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Folder for your first Space").font(.system(size: typography.emphasis, weight: .semibold))
                HStack {
                    Text(folder?.path ?? "No folder chosen")
                        .font(.system(size: typography.body))
                        .lineLimit(2).textSelection(.enabled).foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose Folder…") { chooseFolder() }
                }
                note("A Space keeps a folder, its terminals and its agents together.")
                if let folder, HerdrRuntimePaths.isPrivacyProtected(folder) {
                    note("macOS may ask to allow access to this folder the first time a terminal or wooloo reads it.")
                }
            }
        }
        paragraph("Herdr runs in the background, so your terminals and agents keep running after you quit wooloo. Git and agent CLIs such as claude or codex are installed separately.")
    }

    @ViewBuilder private var existingOptions: some View {
        HStack {
            Text(executable?.path ?? "No Herdr executable chosen")
                .font(.system(size: typography.body))
                .lineLimit(2).foregroundStyle(.secondary)
            Spacer()
            Button("Choose Herdr…") { chooseExecutable() }
        }
        if runningSessions.isEmpty {
            TextField("Running session", text: $existingSession)
                .textFieldStyle(.roundedBorder)
            if !existingSession.isEmpty && !HerdrSessionName.isValid(trimmedSession) {
                note("Use 1–64 letters, numbers, dots, hyphens or underscores.")
            }
        } else {
            Picker("Session", selection: $existingSession) {
                ForEach(runningSessions, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
        }
        paragraph("Connects to an existing running session. Its server and configuration stay under your control.")
    }

    private func failure(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                Text(error).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: typography.body))
            .foregroundStyle(theme.errorText)
            if let log = runtime.errorLog {
                Button("Show Log") { AppActions.reveal(log.path) }
            }
        }
    }

    private var actions: some View {
        HStack {
            if runtime.isBusy {
                ProgressView().controlSize(.small)
                Text(runtime.progress).font(.system(size: typography.body)).foregroundStyle(.secondary)
            }
            Spacer()
            if runtime.isBusy {
                Button("Cancel") { runtime.cancelSetup() }
                    .keyboardShortcut(.cancelAction)
            } else {
                if runtime.canDismissSetup {
                    Button("Cancel") { runtime.dismissSetup() }
                }
                if usesCore {
                    Button("Connect to herdr-core") {
                        runtime.chooseCore(session: coreSession.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(coreExecutable == nil || coreSession.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    Button(useBundled && !hasSpaces ? "Create Space and Start" : "Connect") {
                        runtime.startSetup(useBundled: useBundled, executable: executable,
                                           session: useBundled ? runtime.managedSessionName : trimmedSession,
                                           folder: hasSpaces ? nil : folder)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(useBundled ? !hasSpaces && folder == nil
                              : executable == nil || !HerdrSessionName.isValid(trimmedSession))
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Folder"
        panel.message = "Choose the folder for your first Space. Its first terminal starts there."
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.begin { response in if response == .OK { folder = panel.url } }
    }

    private func chooseExecutable() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "Use Herdr"
        panel.begin { response in if response == .OK { executable = panel.url } }
    }
}
