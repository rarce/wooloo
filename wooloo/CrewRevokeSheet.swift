import SwiftUI

/// One Revoke, from what it ends to what came of it (design.md, phase 5). What is ended is there at once and can be confirmed then: the machines, which
/// say only what the crew does afterwards, are asked meanwhile and may not answer.
@MainActor
final class CrewRevokeModel: ObservableObject {
    /// What a Revoke does, replaced in tests.
    struct Work {
        var look: @MainActor (_ asksMachines: Bool) async throws -> CrewLauncher.Revocation
        /// `expected` is nil when nothing was shown of what is replaced: the machines had not answered, or no plan could be made.
        var revoke: @MainActor (_ confirmed: String, _ expected: [CrewLauncher.Revocation.Role]?, _ startsAgain: Bool, ProcessCancellation,
                                _ progress: @escaping @Sendable (String) -> Void) async throws -> CrewReply
    }

    struct Outcome: Equatable {
        let lines: [String]
        let failed: Bool
    }

    enum Phase: Equatable {
        case looking
        case ready
        case running(String, stopping: Bool)
        case done(Outcome)
    }

    @Published private(set) var phase = Phase.looking
    @Published private(set) var revocation: CrewLauncher.Revocation?
    /// Why it isn't known what gives access.
    @Published private(set) var problem: String?
    /// The machines have answered, or could not be asked: `revocation` says all there is.
    @Published private(set) var isComplete = false
    @Published var startsAgain = true
    /// Said to VoiceOver on the start and the result.
    var announce: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

    private var cancellation: ProcessCancellation?
    /// Tells the answers of an earlier look, which are for nothing now.
    private var round = 0

    var isRunning: Bool { if case .running = phase { true } else { false } }

    func look(_ work: Work) async {
        guard !isRunning else { return }
        round += 1
        let mine = round
        (phase, revocation, problem, isComplete) = (.looking, nil, nil, false)
        do {
            let ends = try await work.look(false)
            guard mine == round else { return }
            (revocation, phase) = (ends, .ready)
        } catch {
            guard mine == round else { return }
            (problem, phase, isComplete) = (error.localizedDescription, .ready, true)
            return
        }
        guard revocation?.ends.isEmpty == false else {
            isComplete = true
            return
        }
        let whole = try? await work.look(true)
        // One that is running, or done, was confirmed from what was shown.
        guard mine == round, phase == .ready else { return }
        if let whole { revocation = whole }
        isComplete = true
    }

    /// Ends `shown`, which is what the button said: an answer that came under the pointer and says something else is not confirmed by that click.
    func revoke(_ shown: CrewRevokeEnds, _ work: Work) async {
        guard phase == .ready, let revocation, revocation.ends == shown, !shown.isEmpty else { return }
        let cancellation = ProcessCancellation()
        self.cancellation = cancellation
        round += 1
        phase = .running("Ending what gives access…", stopping: false)
        announce("Revoking machine access.")
        let outcome: Outcome
        do {
            let reply = try await work.revoke(shown.confirmation, isComplete && revocation.lead != nil ? revocation.replaceIfIdle : nil, startsAgain, cancellation) { said in
                Task { @MainActor [weak self] in self?.progress(said) }
            }
            outcome = Outcome(lines: reply.warnings.isEmpty ? ["Revoked."] : reply.warnings, failed: false)
        } catch is CancellationError {
            outcome = Outcome(lines: ["Stopped before anything was ended: the machines still have access."], failed: true)
        } catch {
            outcome = Outcome(lines: [error.localizedDescription], failed: true)
        }
        self.cancellation = nil
        phase = .done(outcome)
        announce(outcome.lines.joined(separator: " "))
    }

    /// Stops the waits and the start. What has ended stays ended.
    func stop() {
        guard case .running(let said, false) = phase else { return }
        phase = .running(said, stopping: true)
        cancellation?.cancel()
    }

    private func progress(_ said: String) {
        guard case .running(_, let stopping) = phase else { return }
        phase = .running(said, stopping: stopping)
    }
}

/// Revoke Machine Access: what it ends, what the crew does afterwards, and what came of it.
struct CrewRevokeSheet: View {
    let space: CrewSpace
    @StateObject private var model: CrewRevokeModel
    private let work: CrewRevokeModel.Work
    @Environment(\.dismiss) private var dismiss
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    private let minimumSize = CGSize(width: 440, height: 340)
    private let idealSize = CGSize(width: 560, height: 460)

    /// `model` and `work` are replaced in tests.
    init(space: CrewSpace, model: @autoclosure @escaping @MainActor () -> CrewRevokeModel = CrewRevokeModel(), work: CrewRevokeModel.Work? = nil) {
        self.space = space
        _model = StateObject(wrappedValue: model())
        self.work = work ?? .init(
            look: { try await space.backend.crewRevocation(root: space.root, space: space.id, asksMachines: $0) },
            revoke: { confirmed, expected, startsAgain, cancellation, progress in
                try await space.backend.revokeCrewAccess(root: space.root, space: space.id, confirmed: confirmed, expected: expected,
                                                         startsAgain: startsAgain, cancellation: cancellation, progress: progress)
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(CrewRevokeWords.title).font(.system(size: typography.title, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(space.label).foregroundStyle(theme.subtext).lineLimit(2).truncationMode(.middle)
            }
            ScrollView {
                content.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            buttons
        }
        .font(.system(size: typography.body))
        .padding(20)
        .frame(minWidth: minimumSize.width, idealWidth: idealSize.width, maxWidth: .infinity,
               minHeight: minimumSize.height, idealHeight: idealSize.height, maxHeight: .infinity)
        .background(theme.contentBackground)
        .background(ResizableSheet(minimumSize: minimumSize, initialSize: idealSize))
        .preferredColorScheme(theme.colorScheme)
        .interactiveDismissDisabled(model.isRunning)
        .task { if model.phase == .looking { await model.look(work) } }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .looking: waiting("Reading what gives access…")
        case .running(let said, let stopping): waiting(stopping ? "Stopping…" : said)
        case .done(let outcome):
            VStack(alignment: .leading, spacing: 8) {
                if outcome.failed {
                    Label("Not everything was done", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(theme.errorText).font(.system(size: typography.emphasis, weight: .semibold))
                }
                lines(outcome.lines)
            }
        case .ready:
            if let problem = model.problem {
                lines([problem], failed: true)
            } else if let revocation = model.revocation {
                ready(revocation)
            }
        }
    }

    @ViewBuilder
    private func ready(_ revocation: CrewLauncher.Revocation) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if revocation.ends.isEmpty {
                lines(revocation.says.isEmpty ? [CrewRevokeWords.nothing] : revocation.says)
            } else {
                lines(CrewRevokeWords.ends(revocation.ends) + revocation.says)
                Toggle("Start the crew again afterwards", isOn: $model.startsAgain)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Afterwards").font(.system(size: typography.heading, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    if model.isComplete || !model.startsAgain {
                        lines(CrewRevokeWords.after(revocation, startsAgain: model.startsAgain))
                    } else {
                        waiting(CrewRevokeWords.asking)
                        Text("You don’t have to wait for them to revoke.").foregroundStyle(theme.subtext)
                    }
                }
            }
            if !revocation.ends.isEmpty || !revocation.says.isEmpty {
                Text(CrewRevokeWords.removing).foregroundStyle(theme.subtext).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            switch model.phase {
            case .running(_, let stopping):
                Button("Stop") { model.stop() }.disabled(stopping)
                    .help("Stop waiting and don’t start the crew. What has ended stays ended.")
            case .done(let outcome):
                if outcome.failed { Button("Look Again") { Task { await model.look(work) } } }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            case .looking, .ready:
                Button(model.revocation?.ends.isEmpty == true ? "Done" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if model.problem != nil { Button("Try Again") { Task { await model.look(work) } } }
                if let ends = model.revocation?.ends, !ends.isEmpty {
                    // Not the default button: Return must not end a conversation.
                    Button(CrewRevokeWords.confirm(startsAgain: model.startsAgain), role: .destructive) { Task { await model.revoke(ends, work) } }
                }
            }
        }
    }

    private func waiting(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// `failed`: the first line says what went wrong, and the rest is what to do.
    private func lines(_ lines: [String], failed: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(lines.flatMap(CrewRevokeWords.parts).enumerated()), id: \.offset) { at, part in
                switch part {
                case .text(let line):
                    Text(line).foregroundStyle(failed && at == 0 ? theme.errorText : theme.text)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                case .command(let command): self.command(command)
                }
            }
        }
    }

    private func command(_ command: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(command).font(.system(size: typography.secondary, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            .controlSize(.small)
            .accessibilityLabel("Copy \(command)")
        }
        .padding(.leading, 16)
    }
}
