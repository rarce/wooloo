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

    @Published var form = CrewSetupForm()
    @Published private(set) var context: CrewSetupContext?
    @Published private(set) var baseStatus: CrewSetupBaseStatus?
    @Published private(set) var preview = Preview.none
    @Published private(set) var claude: CrewClaudeAvailability.Report?
    @Published private(set) var checkingClaude = false
    @Published private(set) var creating = false
    /// Why the project could not be read, or the crew could not be created.
    @Published private(set) var failure: String?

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

    /// What `claude` needs to list for the crew as it is now, judged on what was found.
    var claudeRow: CrewSetupClaudeRow? {
        claude.map { CrewSetupClaudeRow.make($0.requiring(form.requiredFlags)) }
    }

    /// Reads the project and asks about `claude`, which the plan will want anyway.
    func load() async {
        guard context == nil else { return }
        do {
            let read = try await services.context(root)
            context = read
            form = CrewSetupForm(context: read)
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

    /// The files the crew would be created with, whenever what the person chose can be written.
    func refreshPreview() async {
        guard context != nil, blocker == nil else { preview = .none; return }
        let wanted = setup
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
        claude = await services.claude(form.requiredFlags, refresh)
    }

    /// Creates the crew; nil, with `failure` set, when it was not.
    func create() async -> CrewSetupWriter.Created? {
        guard canCreate else { return nil }
        creating = true
        defer { creating = false }
        do {
            let created = try await services.create(setup, root)
            failure = nil
            return created
        } catch {
            failure = error.localizedDescription
            return nil
        }
    }
}
