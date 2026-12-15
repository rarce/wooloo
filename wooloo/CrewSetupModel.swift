import Foundation
import SwiftUI

/// The setup assistant's state. Everything it reads or writes goes through `CrewSetupServices`, so that
/// tests run it with answers of their own; the form's rules are `CrewSetupForm`'s.
@MainActor
final class CrewSetupModel: ObservableObject {
    /// What the preview of the files shows, or why there is none.
    enum Preview: Equatable {
        case none
        case ready(CrewSetupWriter.Preview)
        case problem(String)
    }

    /// Any change to the form drops what a failed Create said, which was about the form as it was.
    @Published var form = CrewSetupForm() {
        didSet {
            guard form != oldValue else { return }
            createFailure = nil
            crewAppeared = false
        }
    }
    @Published private(set) var context: CrewSetupContext?
    @Published private(set) var baseStatus: CrewSetupBaseStatus?
    @Published private(set) var preview = Preview.none
    @Published private(set) var claude: CrewClaudeAvailability.Report?
    @Published private(set) var checkingClaude = false
    @Published private(set) var creating = false
    /// Why the project could not be read.
    @Published private(set) var failure: String?
    /// Why the crew could not be created, until the form changes.
    @Published private(set) var createFailure: String?
    /// A crew.toml appeared while the assistant was open: the sheet should read the project again.
    @Published private(set) var crewAppeared = false

    let root: String
    private let services: CrewSetupServices
    private let debounce: Duration

    init(root: String, services: CrewSetupServices, debounce: Duration = .milliseconds(350)) {
        self.root = root
        self.services = services
        self.debounce = debounce
    }

    var setup: CrewSetup { form.setup(context) }
    var usesWorktrees: Bool { form.usesWorktrees(context) }
    var blocker: String? { form.blocker(context, baseStatus: baseStatus) }
    var canCreate: Bool { blocker == nil && !creating && context != nil }

    /// The flags `claude` must list: counted from the files the crew would have, as the plan counts
    /// them, and from the form's fields until there is a preview.
    var requiredFlags: Set<String> {
        if case .ready(let preview) = preview { return preview.requiredFlags }
        return form.requiredFlags
    }

    /// What `claude` needs to list for the crew as it is now, judged on what was found.
    var claudeRow: CrewSetupClaudeRow? {
        claude.map { CrewSetupClaudeRow.make($0.requiring(requiredFlags)) }
    }

    /// Reads the project and asks about `claude`, which the plan will want anyway. What the person typed
    /// before the project arrived stays.
    func load() async {
        guard context == nil else { return }
        do {
            let read = try await services.context(root)
            context = read
            form = form.filled(from: read)
            failure = nil
        } catch {
            failure = error.localizedDescription
            return
        }
        await checkClaude(refresh: false)
    }

    /// Asks Git about the base, once the person stops typing.
    func refreshBase() async {
        guard usesWorktrees else { baseStatus = nil; return }
        let base = form.trimmedBase
        guard !base.isEmpty, baseStatus?.base != base else { return }
        // A keystroke later this task is cancelled: nothing is asked for a half-typed name.
        do { try await Task.sleep(for: debounce) } catch { return }
        let status = await services.checkBase(root, base)
        guard !Task.isCancelled, base == form.trimmedBase else { return }
        // What the person accepted was another branch.
        if baseStatus?.base != status.base { form.useUnfetchedBase = false }
        baseStatus = status
    }

    /// The files the crew would be created with, whenever what the person chose can be written. Every
    /// preview reads `.gitignore` and asks Git, so it waits for the person to stop typing too.
    func refreshPreview() async {
        guard context != nil, blocker == nil else { preview = .none; return }
        let wanted = setup
        do { try await Task.sleep(for: debounce) } catch { return }
        do {
            let result = try await services.preview(wanted, root)
            guard !Task.isCancelled, wanted == setup else { return }
            preview = .ready(result)
        } catch {
            guard !Task.isCancelled, wanted == setup else { return }
            preview = .problem(error.localizedDescription)
        }
    }

    func checkClaude(refresh: Bool) async {
        checkingClaude = true
        defer { checkingClaude = false }
        claude = await services.claude(requiredFlags, refresh)
    }

    /// Creates the crew; nil, with `createFailure` set (or `crewAppeared`), when it was not.
    func create() async -> CrewSetupWriter.Created? {
        guard canCreate else { return nil }
        creating = true
        defer { creating = false }
        do {
            let created = try await services.create(setup, root)
            createFailure = nil
            return created
        } catch let exists as CrewSetupWriter.AlreadyExists {
            createFailure = exists.localizedDescription
            crewAppeared = true
            return nil
        } catch {
            createFailure = error.localizedDescription
            return nil
        }
    }
}
