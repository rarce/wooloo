import AppKit
import CodeEditTextView
import SwiftUI
import XCTest
@testable import wooloo

/// Pixel snapshots of a few key screens, to catch layout regressions. Rendering depends on the
/// macOS version and its fonts, so each snapshot is saved per macOS version: a missing one is
/// recorded and the test skipped. CI does not run these. Set `WOOLOO_RECORD_SNAPSHOTS=1` to
/// record them again after an intended change.
@MainActor
final class ViewSnapshotTests: XCTestCase {
    private static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("Snapshots/Views")
    private static let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
    private var recorded: [String] = []
    /// The view `render` is drawing, for `ready` conditions that look inside AppKit views.
    private var rendered: NSView?
    /// Preview fixtures share one isolated store across their header and rendered content.
    private var snapshotDefaults: UserDefaults?

    private static var systemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS\(version.majorVersion).\(version.minorVersion)"
    }

    /// Renders a view at a fixed size in the theme's appearance, as ContentView sets it, waiting
    /// until asynchronous loads settle: once `ready`, `settle` captures in a row, 0.1 s apart,
    /// must match the one before. A spinner drawn offscreen does not move, so views that show
    /// one while loading pass a `ready` that checks their model.
    private func render<Content: View>(_ content: Content, size: NSSize, theme: WoolooTheme = ViewSnapshotTests.theme, settle: Int = 1,
                                       ready: () -> Bool = { true }) -> NSBitmapImageRep {
        let defaults = snapshotDefaults ?? .standard
        // These snapshots cover layout with fixed fixtures. Inline blame includes live commit ages
        // and has its own editor test for positioning.
        let inlineBlame = defaults.object(forKey: EditorGitBlame.storageKey)
        defaults.set(false, forKey: EditorGitBlame.storageKey)
        defer { defaults.set(inlineBlame, forKey: EditorGitBlame.storageKey) }
        // The snapshots must not read the developer's own editor preferences: line wrapping, indentation and the
        // syntax associations all change what the editor and its status bar draw.
        let pinned: [(String, Any)] = [(EditorLineWrapping.storageKey, false), ("EditorIndentUsesTabs", false),
                                       ("EditorIndentWidth", 4), (SyntaxAssociation.storageKey, "[]")]
        let kept = pinned.map { ($0.0, defaults.object(forKey: $0.0)) }
        for (key, value) in pinned { defaults.set(value, forKey: key) }
        defer { for (key, value) in kept { defaults.set(value, forKey: key) } }
        // And not the Mac's clock format either: a time in a status bar reads "10:13 PM" in every zone.
        let savedClock = EditorDiskClock.clockFormat
        EditorDiskClock.clockFormat = { date in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US")
            formatter.timeZone = TimeZone(identifier: "GMT")
            formatter.dateFormat = "h:mm a"
            return formatter.string(from: date)
        }
        defer { EditorDiskClock.clockFormat = savedClock }
        let host = NSHostingView(rootView: content
            .defaultAppStorage(defaults)
            .environment(\.woolooTheme, theme)
            .environment(\.woolooTypography, WoolooTypography())
            .preferredColorScheme(theme.colorScheme)
            .frame(width: size.width, height: size.height)
            // Views that leave their background to the window, such as the settings sheet.
            .background(SwiftUI.Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        window.contentView = host
        rendered = host
        defer { window.close(); rendered = nil }

        func capture() -> NSBitmapImageRep {
            Self.useLegacyScrollers(in: host)
            host.layoutSubtreeIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return bitmap
        }
        var previous = capture()
        var matches = 0
        for _ in 0..<60 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let next = capture()
            matches = ready() && next.tiffRepresentation == previous.tiffRepresentation ? matches + 1 : 0
            if matches >= settle { return next }
            previous = next
        }
        XCTAssertTrue(ready(), "The view did not finish loading")
        return previous
    }

    func testCrewBoardDisplaysValidatedTasksAndDecisions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent(".herdr")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try WorkspaceFiles.run("/usr/bin/git", ["-C", root.path, "init", "-q"], limit: 4096)
        let definition = """
        version=1
        [workspace]
        label="Release review"
        [board]
        writer="lead"
        tab="status"
        [[roles]]
        name="lead"
        prompt="Coordinate the release."
        """
        try definition.write(to: directory.appendingPathComponent("crew.toml"), atomically: true, encoding: .utf8)
        let content = #"{"version":1,"updatedAt":"2026-12-02T12:00:00Z","updatedBy":"lead","sessions":[{"role":"lead","state":"working","now":"Review the release checklist","next":["Verify the signed build"]}],"owner":{"urgent":["Approve the release window"],"beforeMain":[],"optional":[]},"recent":[{"at":"2026-12-02T11:45:00Z","text":"Build completed"}]}"#
        try content.write(to: directory.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let core = FakeCore()
        let backend = CoreSessionBackend(target: .local(hc: "/unused", session: "fixture"), makeTransport: { _ in core.connect() })
        _ = try backend.connection()
        defer { backend.disconnect() }
        let space = CrewSpace(id: "board", label: "Release review", root: root.path, context: "local", backend: backend)
        let model = CrewBoardModel()
        let bitmap = render(CrewBoardView(space: space, model: model), size: NSSize(width: 720, height: 660),
                            settle: 2, ready: { model.board?.state == .ready })
        XCTAssertEqual(model.board?.content?.sessions.first?.now, "Review the release checklist")
        let image = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: image, uniformTypeIdentifier: "public.png")
        attachment.name = "crew-board.png"
        attachment.lifetime = .keepAlways
        add(attachment)

        model.start(identity: space.identity) { try await space.read(.board) }
        defer { model.stop() }
        let previousTerminalRequests = core.callsTo("terminal.list").count
        let panels = HStack(alignment: .top, spacing: 8) {
            CrewRosterPanel(space: space, unavailable: "", editing: false, boardModel: model, start: CrewStartModel(), restart: CrewRestartModel(),
                            manage: { _, _ in }, focus: { _ in false }).frame(width: 260)
        }.padding(8)
        let status = render(panels, size: NSSize(width: 276, height: 220), settle: 2) {
            model.board?.state == .ready && core.callsTo("terminal.list").count > previousTerminalRequests
        }
        let statusAttachment = XCTAttachment(data: try XCTUnwrap(status.representation(using: .png, properties: [:])),
                                            uniformTypeIdentifier: "public.png")
        statusAttachment.name = "crew-status.png"
        statusAttachment.lifetime = .keepAlways
        add(statusAttachment)
        try assertSnapshot(status, named: "crew-roster")
        try skipIfRecorded()
    }

    func testCrewBoardPanelWidths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent(".herdr")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try WorkspaceFiles.run("/usr/bin/git", ["-C", root.path, "init", "-q"], limit: 4096)
        let definition = """
        version=1
        [workspace]
        label="Release review"
        [board]
        writer="lead"
        tab="status"
        [[roles]]
        name="lead"
        prompt="Coordinate the release."
        [[roles]]
        name="reviewer"
        prompt="Review the release."
        """
        try definition.write(to: directory.appendingPathComponent("crew.toml"), atomically: true, encoding: .utf8)
        let content = #"{"version":1,"updatedAt":"2026-12-02T12:00:00Z","updatedBy":"lead","sessions":[{"role":"lead","state":"working","now":"Review the release checklist","next":["Verify the signed build"]},{"role":"reviewer","state":"idle","now":"Wait for RC tag","next":[]}],"owner":{"urgent":["Approve the release window"],"beforeMain":["Check release notes"],"optional":[]},"recent":[{"at":"2026-12-02T11:45:00Z","text":"Build completed"}]}"#
        try content.write(to: directory.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let core = FakeCore()
        let backend = CoreSessionBackend(target: .local(hc: "/unused", session: "fixture"), makeTransport: { _ in core.connect() })
        _ = try backend.connection()
        defer { backend.disconnect() }
        let space = CrewSpace(id: "board", label: "Release review", root: root.path, context: "local", backend: backend)
        let model = CrewBoardModel()
        model.start(identity: space.identity) { try await space.read(.board) }
        defer { model.stop() }
        for width in [160, 206] {
            let panel = CrewBoardPanel(space: space, unavailable: "", boardModel: model, terminals: [],
                                       focus: { _ in false }, openFullBoard: {}, manageCrew: { _ in })
                .frame(width: CGFloat(width), alignment: .leading)
                .padding(.vertical, 8)
            let bitmap = render(panel, size: NSSize(width: CGFloat(width), height: 340),
                                settle: 2, ready: { model.board?.state == .ready })
            XCTAssertEqual(model.board?.state, .ready)
            let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                           uniformTypeIdentifier: "public.png")
            attachment.name = "crew-board-panel-\(width).png"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testCrewPreviewEntryPlansWithoutStarting() throws {
        let space = CrewSpace(id: "review", label: "Review", root: "/workspace/review", context: "fixture",
                              backend: CoreSessionBackend(target: .local(hc: "/unused", session: "fixture")))
        var operations: [CrewOperation] = []
        let view = CrewSpaceView(space: space, previewOnOpen: true, request: { operation, _, _, _ in
            operations.append(operation)
            var payload: [String: Any] = ["version": 1, "root": space.root, "crew": "review", "supported": true,
                                          "exists": true, "revision": "one", "writer": "lead", "instances": [],
                                          "actions": [], "warnings": [], "roles": [["name": "lead", "agent": "claude"]]]
            if operation == .plan {
                payload["preview"] = "reviewed"
                payload["actions"] = [["role": "lead", "action": "create"]]
            }
            return try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject: payload))
        }, focus: { _ in false })
        let bitmap = render(view, size: NSSize(width: 700, height: 480), settle: 2) { operations.contains(.plan) }
        XCTAssertEqual(operations, [.inspect, .plan])
        try assertSnapshot(bitmap, named: "crew-startup-plan")
        let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                       uniformTypeIdentifier: "public.png")
        attachment.name = "crew-startup-plan.png"
        attachment.lifetime = .keepAlways
        add(attachment)
        try skipIfRecorded()
    }

    func testCrewManagementStates() throws {
        let root = "/workspace/example"
        let space = CrewSpace(id: "example", label: "Example project", root: root, context: "local",
                              backend: CoreSessionBackend(target: .local(hc: "/unused", session: "snapshot")))
        for state in ["create", "roles", "inspect"] {
            let names = state == "create" ? [] : state == "inspect" ? ["lead"] : ["lead", "dev-a", "dev-b", "reviewer"]
            let roles = names.map { name in
                ["name": name, "agent": state == "inspect" ? "codex" : "claude",
                 "model": state == "inspect" ? "gpt-6.2-sol" : "sonnet",
                 "prompt": "Coordinate the project and keep the board current.", "checkout": root]
            }
            let payload: [String: Any] = ["version": 1, "root": root, "crew": "example", "writer": "lead",
                                          "topology": state == "inspect" ? "Tree" : "Tabs", "memory": "JSON",
                                          "workers": state == "inspect" ? ["dev", "reviewer"] : [],
                                          "roles": roles, "supported": state != "inspect", "exists": state != "create",
                                          "instances": [], "actions": [], "warnings": []]
            let reply = try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject: payload))
            var loaded = false
            let view = CrewSpaceView(space: space, request: { _, _, _, _ in loaded = true; return reply }, focus: { _ in false })
            let bitmap = render(view, size: NSSize(width: 700, height: 480), settle: 2, ready: { loaded })
            let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
            attachment.name = "crew-" + state + ".png"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func attach(_ bitmap: NSBitmapImageRep, _ name: String) throws {
        let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        attachment.name = name + ".png"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Each picture is attached to the results, in a dark and a light theme, at the sheet's usual size and at its smallest with long names.
    private func eachLook(_ sizes: (usual: NSSize, small: NSSize), _ body: @MainActor (_ theme: WoolooTheme, _ size: NSSize, _ long: Bool, _ name: String) throws -> Void) throws {
        for id in [WoolooTheme.fallbackID, "catppuccin-latte"] {
            let theme = try XCTUnwrap(WoolooTheme.named(id)), tone = theme.isDark ? "dark" : "light"
            try body(theme, sizes.usual, false, tone)
            try body(theme, sizes.small, true, tone + "-small")
        }
    }

    func testRevokeSheetStates() throws {
        try eachLook((NSSize(width: 560, height: 460), NSSize(width: 440, height: 340))) { theme, size, long, look in
            let lead = long ? "release-coordinator-and-integration-lead" : "lead", dev = long ? "backend-developer-for-the-payments-service" : "dev"
            let machine = long ? "build-server-in-the-frankfurt-office" : "build-box"
            let space = CrewSpace(id: "revoke", label: long ? "A Space whose name goes on for longer than anyone would like it to" : "Release review",
                                  root: "/workspace/review", context: "fixture", backend: CoreSessionBackend(target: .local(hc: "/unused", session: "fixture")))
            func ends(_ hubs: [String]) -> CrewRevokeEnds {
                CrewRevokeEnds(terminals: hubs.map { CrewPlanTerminal(address: $0, state: "live", labels: ["crew.project": "crew-1", "crew.remote": "1"]) },
                               crew: "crew-1", hubRole: lead, core: "core-1", root: space.root, hosts: nil, manifest: nil)
            }
            let placed = "\(dev) is still placed on \(machine), so it gets access to \(lead)'s new terminal. To keep \(machine) out, take \(dev) off it first."
            let first = CrewLauncher.Revocation(ends: ends(["t3"]), says: [placed])
            var whole = first
            whole.lead = "resume (session 1)"
            whole.replaceIfIdle = [.init(role: dev, machine: machine, address: "\(machine)/t2", session: "2")]
            whole.strays = [long ? "old-laptop-that-nobody-uses-any-more" : "old-laptop"]
            let done = CrewReply.native(root: space.root)
            var revoked = done
            revoked.warnings = ["Revoked: \(lead)'s terminal was ended, and 1 record of an ended terminal was removed.", "\(dev) was started again on \(machine), which has access to \(lead)'s new terminal."]
            // What a look that never ends, or a machine that does not answer, leaves on the screen.
            func hang() async throws -> CrewLauncher.Revocation { try await Task.sleep(for: .seconds(3600)); throw CancellationError() }
            @MainActor func show(_ state: String, _ work: CrewRevokeModel.Work, confirming: Bool = false,
                                 until ready: @escaping @MainActor (CrewRevokeModel) -> Bool) throws {
                let model = CrewRevokeModel()
                model.announce = { _ in }
                var asked = false
                let bitmap = render(CrewRevokeSheet(space: space, model: model, work: work), size: size, theme: theme, settle: 2) {
                    if confirming, !asked, model.phase == .ready, let shown = model.revocation?.ends {
                        asked = true
                        Task { await model.revoke(shown, work) }
                    }
                    return ready(model)
                }
                try attach(bitmap, "crew-revoke-\(state)-\(look)")
            }
            let answers: @MainActor (Bool) async throws -> CrewLauncher.Revocation = { $0 ? whole : first }
            let refuse: @MainActor (String, [CrewLauncher.Revocation.Role]?, Bool, ProcessCancellation, @escaping @Sendable (String) -> Void) async throws -> CrewReply
                = { _, _, _, _, _ in throw CancellationError() }
            try show("asking", .init(look: { asks in asks ? try await hang() : first }, revoke: refuse)) { $0.phase == .ready }
            try show("ready", .init(look: answers, revoke: refuse)) { $0.isComplete }
            try show("nothing", .init(look: { _ in .init(ends: ends([]), says: []) }, revoke: refuse)) { $0.isComplete }
            // The words are the launcher's own: core that can't be reached, and so no list and no note. That folder has no crew, so the role's name is put here.
            var unread = ""
            do {
                let core = FakeCore()
                core.repliesTooLarge = { ["events.subscribe", "terminal.list"].contains($0.method) }
                let connection = CoreConnection(transport: core.connect())
                try connection.open()
                defer { connection.close() }
                XCTAssertThrowsError(try CrewLauncher.revokeEnds(root: "/private/tmp", session: "wooloo", on: connection, host: .live)) { unread = $0.localizedDescription }
            }
            try show("commands", .init(look: { _ in throw CrewLauncher.Failure(unread.replacingOccurrences(of: "the lead's", with: "\(lead)'s")) }, revoke: refuse)) { $0.problem != nil }
            try show("running", .init(look: answers, revoke: { _, _, _, _, said in
                said("Waiting for a message to \(dev) on \(machine) to end")
                _ = try await hang()
                return done
            }), confirming: true) { $0.phase == .running("Waiting for a message to \(dev) on \(machine) to end", stopping: false) }
            @MainActor func ended(_ model: CrewRevokeModel) -> Bool { if case .done = model.phase { true } else { false } }
            try show("revoked", .init(look: answers, revoke: { _, _, _, _, _ in revoked }), confirming: true, until: ended)
            try show("failed", .init(look: answers, revoke: { _, _, _, _, _ in
                throw CrewLauncher.Failure("\(lead)'s terminal was ended, but another command was still changing this crew and may have given access again. Revoke again. "
                    + "A message to \(dev) on \(machine) is still being sent: it may be typed there after this.")
            }), confirming: true, until: ended)
        }
    }

    /// The Crew tab with roles on other machines: one that is well, one that can't reach the lead, one whose machine is not connected, one that is not
    /// listed, and an old copy of a role.
    func testCrewRosterWithMachines() throws {
        try eachLook((NSSize(width: 276, height: 520), NSSize(width: 176, height: 900))) { theme, size, long, look in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root.appendingPathComponent(".herdr"), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            _ = try WorkspaceFiles.run("/usr/bin/git", ["-C", root.path, "init", "-q"], limit: 4096)
            let suffix = long ? "-for-the-payments-service" : "", machine = long ? "-in-the-frankfurt-office" : ""
            let roles = ["lead"] + ["dev", "qa", "docs", "ops"].map { $0 + suffix }
            let definition = "version=1\n[workspace]\nlabel=\"Release review\"\n[board]\nwriter=\"lead\"\ntab=\"status\"\n"
                + roles.map { "[[roles]]\nname=\"\($0)\"\nprompt=\"Work.\"\n" }.joined()
            try definition.write(to: root.appendingPathComponent(".herdr/crew.toml"), atomically: true, encoding: .utf8)
            var hosts = CrewHosts()
            for (role, name) in zip(roles.dropFirst(), ["build-box", "studio", "mini", "rack"]) {
                hosts = try hosts.placing(role: role, on: name + machine, root: "/srv/review")
                hosts = try hosts.launched(XCTUnwrap(hosts.placement(on: name + machine)), on: name + machine, by: "fixture", core: name)
            }
            try hosts.encode().write(to: root.appendingPathComponent(".git/" + CrewHosts.file), atomically: true, encoding: .utf8)
            let core = FakeCore(), crew = try CrewNative.inspect(root.path).crew
            func terminal(_ address: String, _ role: String, _ state: String, hub: String? = nil) -> CoreTerminal {
                var labels = ["crew.project": crew, "crew.tab": role, "crew.core": address == "t1" ? "aaaa" : "bbbb"]
                if let hub { labels.merge(["crew.hub": hub, "crew.hub.core": "aaaa", "crew.hub.server": core.coreID, "crew.hub.session": "fixture"]) { $1 } }
                return CoreTerminal(address: address, labels: labels, state: "live", status: CoreStatus(state: state, app: "claude", msg: nil, title: nil))
            }
            core.lock.withLock {
                core.terminals += [terminal("t1", "lead", "working"), terminal("build-box\(machine)/t2", roles[1], "working", hub: "t1"),
                                   terminal("studio\(machine)/t4", roles[2], "idle", hub: "t9"), terminal("old-laptop\(machine)/t7", roles[4], "idle", hub: "t1")]
                core.machines = [("build-box", "connected"), ("studio", "connected"), ("mini", "down"), ("rack", "connected"), ("old-laptop", "connected")].map {
                    ["name": $0.0 + machine, "state": $0.1, "id": $0.0]
                }
            }
            let backend = CoreSessionBackend(target: .local(hc: "/unused", session: "fixture"), makeTransport: { _ in core.connect() })
            _ = try backend.connection()
            defer { backend.disconnect() }
            let space = CrewSpace(id: "roster", label: "Release review", root: root.path, context: "local", backend: backend)
            let model = CrewBoardModel()
            let panel = CrewRosterPanel(space: space, unavailable: "", editing: false, boardModel: model, start: CrewStartModel(), restart: CrewRestartModel(),
                                        manage: { _, _ in }, focus: { _ in false })
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(8).background(theme.sidebarBackground)
            try attach(render(panel, size: size, theme: theme, settle: 3) { core.callsTo("machine.list").count > 0 }, "crew-roster-machines-\(look)")
        }
    }

    /// The access that a start gives to a machine, before the person accepts it.
    func testCrewMachineConsent() throws {
        try eachLook((NSSize(width: 860, height: 600), NSSize(width: 700, height: 480))) { theme, size, long, look in
            let lead = long ? "release-coordinator-and-integration-lead" : "lead", dev = long ? "backend-developer-for-the-payments-service" : "dev"
            let machines = long ? ["build-server-in-the-frankfurt-office", "second-build-server-in-the-frankfurt-office"] : ["build-box"]
            let space = CrewSpace(id: "consent", label: "Release review", root: "/workspace/review", context: "fixture",
                                  backend: CoreSessionBackend(target: .local(hc: "/unused", session: "fixture")))
            var planned = false
            let view = CrewSpaceView(space: space, previewOnOpen: true, request: { operation, _, _, _ in
                var payload: [String: Any] = ["version": 1, "root": space.root, "crew": "crew-1", "supported": true, "exists": true, "revision": "one",
                                              "writer": lead, "instances": [], "actions": [], "warnings": [],
                                              "roles": [["name": lead, "agent": "claude"], ["name": dev, "agent": "claude"]]]
                if operation == .plan {
                    planned = true
                    payload["preview"] = "reviewed"
                    payload["actions"] = [["role": lead, "action": "create"], ["role": dev, "action": "create"]]
                    payload["consents"] = machines.map { ["machine": $0, "hub": lead, "text": CrewHostsConsent.text(machine: $0, hub: lead)] }
                    payload["consentsFingerprint"] = "one"
                }
                return try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject: payload))
            }, focus: { _ in false })
            try attach(render(view, size: size, theme: theme, settle: 2) { planned }, "crew-consent-\(look)")
        }
    }

    /// The Machine page of a role, in the sheet: what is chosen, what a machine that doesn't answer asks, what came of it, and the lead, which stays.
    func testCrewMachinePage() throws {
        try eachLook((NSSize(width: 860, height: 600), NSSize(width: 700, height: 480))) { theme, size, long, look in
            let lead = long ? "release-coordinator-and-integration-lead" : "lead", dev = long ? "backend-developer-for-the-payments-service" : "dev"
            let suffix = long ? "-in-the-frankfurt-office" : "", box = "build-box" + suffix, studio = "studio" + suffix
            let space = CrewSpace(id: "machines", label: "Release review", root: "/workspace/review", context: "fixture",
                                  backend: CoreSessionBackend(target: .local(hc: "/unused", session: "fixture")))
            let payload: [String: Any] = ["version": 1, "root": space.root, "crew": "crew-1", "supported": true, "exists": true, "revision": "one", "writer": lead,
                                          "instances": [], "actions": [], "warnings": [], "roles": [["name": lead, "agent": "claude"], ["name": dev, "agent": "claude"]]]
            let reply = try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject: payload))
            var hosts = try CrewHosts().placing(role: dev, on: box, root: "/srv/review")
            hosts = try hosts.launched(XCTUnwrap(hosts.placement(on: box)), on: box, by: "fixture", core: "box-1")
            let machines = [CrewMachines.Machine(name: box, state: "unreachable", id: "box-1"), .init(name: studio, state: "connected", id: "studio-1")]
            let place = CrewPlacementChange.Place(machine: studio, root: "/srv/review")
            let moved = try CrewHosts().placing(role: dev, on: studio, root: "/srv/review")
            let question = CrewPlacementChange.Unanswered(role: dev, machine: box, now: box, why: .silent, hub: lead)
            @MainActor func show(_ state: String, role: String, hosts: CrewHosts, choosing: Bool = false, _ outcome: CrewPlacementChange.Outcome? = nil,
                                 until ready: @escaping @MainActor (CrewPlacementModel) -> Bool) throws {
                let model = CrewPlacementModel(), facts = CrewPlacementFacts(hosts: .hosts(hosts), machines: machines, writer: lead, roles: [lead, dev])
                model.announce = { _ in }
                let work = CrewPlacementModel.Work(load: { facts }, save: { _, _, _, _ in
                    guard let outcome else { try await Task.sleep(for: .seconds(3600)); throw CancellationError() }
                    return outcome
                })
                var view = CrewSpaceView(space: space, initialRole: role, request: { _, _, _, _ in reply }, focus: { _ in false }, placements: work, placement: model)
                view.opensMachinePage = true
                var asked = false
                let bitmap = render(view, size: size, theme: theme, settle: 2) {
                    if choosing, !asked, model.facts != nil {
                        asked = true
                        model.choose(.init(machine: place.machine, folder: place.root), for: role)
                        if state != "chosen" { Task { await model.save(role, to: place, work) } }
                    }
                    return ready(model)
                }
                try attach(bitmap, "crew-machine-\(state)-\(look)")
            }
            try show("lead", role: lead, hosts: CrewHosts()) { $0.facts != nil }
            try show("here", role: dev, hosts: CrewHosts()) { $0.facts != nil }
            try show("chosen", role: dev, hosts: hosts, choosing: true) { $0.pending == [dev] }
            try show("checking", role: dev, hosts: hosts, choosing: true) { $0.saving != nil }
            try show("unanswered", role: dev, hosts: hosts, choosing: true, .unanswered(question)) { $0.questions[dev] != nil }
            try show("saved", role: dev, hosts: hosts, choosing: true, .saved(moved, warnings: ["\(box) keeps its access to \(lead) until you press Revoke"])) { $0.said[dev] != nil }
        }
    }

    /// Gives every scroll view the always shown scrollers the snapshots were recorded with. With
    /// "Show scroll bars: Automatic", macOS picks overlay or legacy scrollers by the pointing
    /// devices connected, and a legacy scroller takes a column from the content.
    private static func useLegacyScrollers(in view: NSView) {
        if let scrollView = view as? NSScrollView, scrollView.scrollerStyle != .legacy {
            scrollView.scrollerStyle = .legacy
        }
        view.subviews.forEach { useLegacyScrollers(in: $0) }
    }

    /// Compares with the saved snapshot, allowing for a few antialiased pixels.
    private func assertSnapshot(_ bitmap: NSBitmapImageRep, named name: String,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        let url = Self.directory.appendingPathComponent("\(name)-\(Self.systemVersion).png")
        let record = ProcessInfo.processInfo.environment["WOOLOO_RECORD_SNAPSHOTS"] == "1"
        if record || !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
            recorded.append(url.lastPathComponent)
            return
        }
        let expected = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)))
        let actual = try XCTUnwrap(TerminalRenderHarness.pixels(of: bitmap))
        let saved = try XCTUnwrap(TerminalRenderHarness.pixels(of: expected))
        guard actual.width == saved.width, actual.height == saved.height else {
            return XCTFail("\(name): \(actual.width)×\(actual.height) instead of \(saved.width)×\(saved.height)",
                           file: file, line: line)
        }
        var differing = 0
        for index in stride(from: 0, to: actual.bytes.count, by: 4)
            where (0..<4).contains(where: { abs(Int(actual.bytes[index + $0]) - Int(saved.bytes[index + $0])) > 8 }) {
            differing += 1
        }
        if differing > actual.width * actual.height / 1000 {
            let failure = FileManager.default.temporaryDirectory.appendingPathComponent("wooloo-\(name)-actual.png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: failure)
            XCTFail("\(name): \(differing) pixels differ from \(url.lastPathComponent); actual image at \(failure.path)",
                    file: file, line: line)
        }
    }

    /// Skips a test that recorded snapshots instead of comparing them.
    private func skipIfRecorded() throws {
        if !recorded.isEmpty { throw XCTSkip("Recorded snapshots: \(recorded.joined(separator: ", "))") }
    }

    func testThemePicker() throws {
        let view = Form {
            ThemeSettingsView(name: .constant("tokyo-night"), autoSwitch: .constant(true),
                              lightName: .constant("catppuccin-latte"), darkName: .constant("tokyo-night"))
        }
        .formStyle(.grouped)
        // Match the settings grid width and include every theme and the appearance controls.
        try assertSnapshot(render(view, size: NSSize(width: 636, height: 2200)), named: "theme-picker")
        try skipIfRecorded()
    }

    /// Settings as they open for a config with a few values set, in two sections.
    func testSettings() throws {
        let config = try TemporaryHerdrConfig("""
            [ui.sound]
            enabled = false

            [ui.toast]
            delivery = "herdr"

            [keys]
            prefix = "ctrl+a"
            """, name: "preferences-snapshot")
        defer { config.restore() }
        let defaults = UserDefaults.standard
        let keys = [WoolooTypography.baseKey, WoolooTypography.codeKey, HerdrNotifier.dockBadgeKey, HerdrNotifier.bounceDockKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        keys.forEach(defaults.removeObject(forKey:))

        let size = NSSize(width: 880, height: 620)
        try assertSnapshot(render(HerdrSettingsView(socketPath: "/nonexistent.sock", sessionName: "work"), size: size),
                           named: "settings-terminal")
        // From a herdr-core window: whose file it is, and Save without a reload (#585).
        try assertSnapshot(render(HerdrSettingsView(socketPath: "", sessionName: "work", isCoreSession: true), size: size),
                           named: "settings-terminal-core")
        try assertSnapshot(render(HerdrSettingsView(socketPath: "/nonexistent.sock", sessionName: "work",
                                                    showShortcuts: true), size: size),
                           named: "settings-shortcuts")
        try skipIfRecorded()
    }

    func testRemoteConfigurationSettings() throws {
        let config = try TemporaryHerdrConfig("[theme]\nname = \"rose-pine\"\n", name: "remote-preferences-snapshot")
        let sandbox = try WorkspaceGitSandbox()
        let previousSSH = WorkspaceFiles.sshExecutable
        defer { WorkspaceFiles.sshExecutable = previousSSH; sandbox.tearDown(); config.restore() }
        let ready = sandbox.path("ready")
        try sandbox.write(["ssh": """
            #!/bin/sh
            printf '%s\\0' '/home/dev/.config/herdr/config.toml' '/home/dev/dotfiles/herdr.toml' 'dev' 'dev-server' '/home/dev/.local/bin/herdr' '1'
            printf '%s\\n' '# Development server' '[ui]' 'pane_gaps = true'
            : > \(WorkspaceFiles.quote(ready))
            """], in: ".")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sandbox.path("ssh"))
        WorkspaceFiles.sshExecutable = sandbox.path("ssh")
        let machine = HerdrMachineProfile(id: "dev", label: "Development server", target: "ssh://dev@server.example.test:2222",
                                          session: "wooloo-ui-test", enabled: true)
        for (category, name) in [(HerdrSettingsView.Category.advanced, "settings-ssh-advanced"), (.shortcuts, "settings-local-on-ssh")] {
            let view = HerdrSettingsView(socketPath: "/nonexistent.sock", sessionName: machine.session,
                                        machine: machine, initialCategory: category)
            try assertSnapshot(render(view, size: NSSize(width: 880, height: 620), settle: 2,
                                      ready: { category.isLocal || FileManager.default.fileExists(atPath: ready) }), named: name)
        }
        try skipIfRecorded()
    }

    func testRemoteAccessSettings() throws {
        let sandbox = try WorkspaceGitSandbox(name: "view-remote-access")
        let previousSSH = WorkspaceFiles.sshExecutable
        defer { WorkspaceFiles.sshExecutable = previousSSH; sandbox.tearDown() }
        let ready = sandbox.path("ready")
        let hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPL0n3RNg08SCe1ezkGWADmJUd0dqkjBMG/0hF2rKRlT server"
        try sandbox.write(["ssh": """
            #!/bin/sh
            if [ "$1" = '-G' ]; then
                printf 'hostname server.example.test\\nport 2222\\n'
            else
                printf '%s\\0' 'mobile-user' '/home/mobile-user' '/home/mobile-user/.local/bin/herdr'
                printf '%s\\n' \(WorkspaceFiles.quote(hostKey))
                : > \(WorkspaceFiles.quote(ready))
            fi
            """], in: ".")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sandbox.path("ssh"))
        WorkspaceFiles.sshExecutable = sandbox.path("ssh")
        let machine = HerdrMachineProfile(id: "remote", label: "Development server", target: "work-alias",
                                          session: "remote-work", enabled: true)
        let view = HerdrSettingsView(socketPath: "/nonexistent.sock", sessionName: machine.session,
                                    machine: machine, showRemoteAccess: true)
        let image = render(view, size: NSSize(width: 880, height: 620), settle: 2,
                           ready: { FileManager.default.fileExists(atPath: ready) })
        let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/mobile-remote-settings.png")
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: output)
        try assertSnapshot(image, named: "settings-remote-access")
        try skipIfRecorded()
    }

    func testConnectionsPanel() throws {
        let defaultsName = "connections-snapshot-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defaults.set(true, forKey: HerdrRuntimePaths.completedKey)
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        // Not the hosts saved on this Mac, nor its home folder.
        let paths = ["WOOLOO_RUNTIME_ROOT": "/private/tmp/wooloo-tests/none", "XDG_CONFIG_HOME": "/private/tmp/wooloo-tests/config"]
        let saved = paths.keys.map { ($0, ProcessInfo.processInfo.environment[$0]) }
        for (name, path) in paths { setenv(name, path, 1) }
        defer { for (name, value) in saved { if let value { setenv(name, value, 1) } else { unsetenv(name) } } }
        let store = HerdrStore()
        store.connect(to: "wooloo-ui-test", remember: false, startImmediately: false)
        let destinations = HerdrDestinations(store: store, notifier: HerdrNotifier())
        let sessions = try JSONDecoder().decode([HerdrLocalSession].self, from: Data(#"[{"name":"default","running":true},{"name":"wooloo-ui-test","running":false}]"#.utf8))
        let machine = HerdrMachineProfile(id: "demo", label: "erp-dev", target: "erp-dev", session: "default", enabled: true)
        let catalog = HerdrConnectionCatalog(machines: [machine], sessions: sessions, refreshesInventory: false)
        let view = HerdrConnectionsView(destinations: destinations, documents: WorkspaceDocumentStore(persistence: nil),
            catalog: catalog, runtime: HerdrRuntimeModel(defaults: defaults), closeConnection: { destinations.remove($0) })
        let image = render(view, size: NSSize(width: 760, height: 510), settle: 2)
        let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/connections-panel.png")
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: output)
        try assertSnapshot(image, named: "connections-panel")
        try skipIfRecorded()
    }

    func testDiskComparison() throws {
        let location = WorkspaceFileLocation(machine: nil, session: "test", workspaceID: "w", workspaceLabel: "w",
                                             root: "/private/tmp/wooloo-no-such-comparison-repo")
        let disk = #"let value = "external change""# + "\n"
        let buffer = #"let value = "my edits""# + "\n"
        var comparison = WorkspaceDiskComparison(documentID: "snapshot", location: location, path: "compare.swift",
                                                  buffer: buffer, syntaxOverride: nil)
        comparison.disk = disk
        comparison.diskVersion = "snapshot"
        comparison.patch = try WorkspaceFiles.comparisonPatch(disk: disk, buffer: buffer, path: "compare.swift")
        comparison.isLoading = false
        let store = WorkspaceDocumentStore()
        store.diskComparison = comparison
        let previous = UserDefaults.standard.object(forKey: DiffDisplayMode.storageKey)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: DiffDisplayMode.storageKey) }
            else { UserDefaults.standard.removeObject(forKey: DiffDisplayMode.storageKey) }
        }
        for mode in DiffDisplayMode.allCases {
            UserDefaults.standard.set(mode.rawValue, forKey: DiffDisplayMode.storageKey)
            var syntaxReady = false
            let view = WorkspaceDiskComparisonView(store: store, onDetectedSyntax: { _ in syntaxReady = true })
            let bitmap = render(view, size: NSSize(width: 1000, height: 420), settle: 3) { syntaxReady }
            try assertSnapshot(bitmap, named: "compare-disk-\(mode.rawValue.lowercased())")
        }
        try skipIfRecorded()
    }

    func testDiff() throws {
        let patch = """
            diff --git a/src/greeting.swift b/src/greeting.swift
            --- a/src/greeting.swift
            +++ b/src/greeting.swift
            @@ -1,6 +1,7 @@
             import Foundation

            -func greet(_ name: String) -> String {
            -    "Hello, " + name
            +/// Greets someone by name.
            +func greet(_ name: String, excited: Bool = false) -> String {
            +    "Hello, \\(name)" + (excited ? "!" : ".")
             }

             print(greet("world"))
            """
        let location = WorkspaceFileLocation(machine: nil, session: "test", workspaceID: "w", workspaceLabel: "w",
                                             root: "/private/tmp/wooloo-tests/no-such-repo")
        let source = DiffSource(location: location, path: "src/greeting.swift", originalPath: nil, commit: nil, scope: .all)
        for mode in DiffDisplayMode.allCases {
            // Wider than the 900 pt below which Split is shown as Unified.
            try assertSnapshot(render(WorkspaceDiffView(text: patch, source: source, mode: mode),
                                      size: NSSize(width: 1000, height: 300)),
                               named: "diff-\(mode.rawValue.lowercased())")
        }
        try skipIfRecorded()
    }

    /// The Git bar with its commit editor, over a repository with one changed file.
    func testGitBar() throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let repo = try sandbox.repository("repo", files: ["README.md": "one\n"])
        try sandbox.write(["README.md": "two\n"], in: "repo")
        let changes = [WorkspaceFileChange(path: "README.md", indexStatus: " ", worktreeStatus: "M", originalPath: nil)]
        let model = WorkspaceGitBarModel()
        let bar = WorkspaceGitBar(location: repo, listingIdentity: repo.identity, changes: changes, onChange: {},
                                  onOpenWorktree: nil, onError: { XCTFail($0 + ": " + $1) }, model: model)
        let bitmap = render(bar, size: NSSize(width: 300, height: 150), settle: 2) {
            model.status != nil && model.repository != nil
        }
        try assertSnapshot(bitmap, named: "git-bar")
        try skipIfRecorded()
    }

    /// The Git bar at the narrowest sidebar (200 pt) with the Review button: the Review label goes first, then the
    /// sync button's title (it keeps its icon and chevron), and only then does the branch name truncate, in the
    /// middle: a name of 12 characters reads "feat…/abc1" and one of 49 "feat…-long".
    func testGitBarBranchNamesAtMinimumWidth() throws {
        for (branch, name) in [("feature/abc1", "git-bar-branch-short"),
                               ("feature/a-branch-with-a-name-that-is-much-too-long", "git-bar-branch-long")] {
            let sandbox = try WorkspaceGitSandbox()
            defer { sandbox.tearDown() }
            let repo = try sandbox.repository("repo", files: ["README.md": "one\n"])
            try sandbox.sh("git checkout -q -b '\(branch)'", in: "repo")
            try sandbox.write(["README.md": "two\n"], in: "repo")
            let changes = [WorkspaceFileChange(path: "README.md", indexStatus: " ", worktreeStatus: "M", originalPath: nil)]
            let model = WorkspaceGitBarModel()
            let bar = WorkspaceGitBar(location: repo, listingIdentity: repo.identity, changes: changes,
                                      onChange: {}, onOpenWorktree: nil, onError: { XCTFail($0 + ": " + $1) },
                                      changeCount: 1, canOpenReview: true, onOpenReview: {}, model: model)
            let bitmap = render(bar, size: NSSize(width: 200, height: 150), settle: 2) {
                model.status != nil && model.repository != nil
            }
            try assertSnapshot(bitmap, named: name)
        }
        try skipIfRecorded()
    }

    func testGitBarLoadErrorAtMinimumWidth() throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let repo = try sandbox.repository("repo")
        try sandbox.write([".git/index": "invalid index"], in: "repo")
        let model = WorkspaceGitBarModel()
        let bar = WorkspaceGitBar(location: repo, changes: nil, onChange: {},
                                  onOpenWorktree: nil, onError: { XCTFail($0 + ": " + $1) }, model: model)
        let bitmap = render(bar, size: NSSize(width: 200, height: 32), settle: 2) {
            model.loadError != nil
        }
        try assertSnapshot(bitmap, named: "git-bar-load-error-narrow")
        try skipIfRecorded()
    }

    /// The Git bar before its Space was ever read, and with a branch that could not be refreshed: dimmed, with a way to try again,
    /// also at the narrowest width.
    func testGitBarWithoutACurrentBranch() throws {
        let repo = WorkspaceFileLocation(machine: nil, session: "test", workspaceID: "w1", workspaceLabel: "repo", root: "/repo")
        let status = WorkspaceBranchStatus(branch: "feature/login", shortHead: "1234567", upstream: "origin/feature/login", ahead: 2, behind: 0,
                                           remotes: ["origin"])
        let answers = Locked(0)
        func bar(_ model: WorkspaceGitBarModel) -> WorkspaceGitBar {
            WorkspaceGitBar(location: repo, changes: nil, onChange: {}, onOpenWorktree: nil, onError: { XCTFail($0 + ": " + $1) },
                            changeCount: 1, canOpenReview: true, onOpenReview: {}, model: model)
        }
        let never = WorkspaceGitBarModel(store: SpaceGitStore(read: { _, _ in
            try? await Task.sleep(for: .seconds(60))
            return SpaceGitReading(status: .success(status), repository: .failure(CancellationError()))
        }))
        try assertSnapshot(render(bar(never), size: NSSize(width: 300, height: 32), settle: 1) { true }, named: "git-bar-reading")
        for width in [200, 300] {
            answers.withLock { $0 = 0 }
            let store = SpaceGitStore(read: { _, _ in
                let isFirst = answers.withLock { $0 += 1; return $0 == 1 }
                return SpaceGitReading(status: isFirst ? .success(status) : .failure(WorkspaceFileError.message("No route to host")),
                                       repository: .success(WorkspaceRepositoryListing(branches: [], worktrees: [], root: "/repo")))
            })
            let model = WorkspaceGitBarModel(store: store)
            var asked = false
            let bitmap = render(bar(model), size: NSSize(width: width, height: 32), settle: 2) {
                if model.status != nil, !asked { asked = true; store.changed(at: repo, .now) }
                return model.loadError != nil
            }
            try assertSnapshot(bitmap, named: "git-bar-old-\(width)")
        }
        try skipIfRecorded()
    }

    func testDivergedGitBar() throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        try sandbox.sh("git init -q --bare -b main origin.git")
        let repo = try sandbox.repository("repo")
        try sandbox.sh("git remote add origin ../origin.git && git push -qu origin main", in: "repo")
        try sandbox.sh("git clone -q origin.git other")
        try sandbox.configure("other")
        try sandbox.sh("echo remote > remote.txt && git add . && git commit -qm Remote && git push -q", in: "other")
        try sandbox.sh("echo local > local.txt && git add . && git commit -qm Local && git fetch -q", in: "repo")
        let model = WorkspaceGitBarModel()
        let bar = WorkspaceGitBar(location: repo, changes: nil, onChange: {},
                                  onOpenWorktree: nil, onError: { XCTFail($0 + ": " + $1) }, model: model)
        let bitmap = render(bar, size: NSSize(width: 300, height: 50), settle: 2) { model.status?.syncTarget != nil }
        try assertSnapshot(bitmap, named: "git-bar-diverged")
        try skipIfRecorded()
    }

    /// The branch picker over local, remote and worktree branches, filtered by a query.
    func testBranchPicker() throws {
        func branch(_ name: String, remote: Bool = false, current: Bool = false, upstream: String = "") -> WorkspaceBranch {
            WorkspaceBranch(id: (remote ? "refs/remotes/" : "refs/heads/") + name, name: name, isRemote: remote,
                            isCurrent: current, upstream: upstream)
        }
        let branches = [branch("main", current: true, upstream: "origin/main"), branch("bugfix/login"),
                        branch("topic/feature"), branch("origin/main", remote: true), branch("origin/release", remote: true)]
        let worktrees = [WorkspaceWorktree(path: "/repo-feature", branch: "topic/feature", isBare: false,
                                           isLocked: false, isPrunable: false)]
        let panel = WorkspaceBranchPickerPanel(branches: branches, otherWorktrees: worktrees, remotes: ["origin"], current: "main",
                                               opensWorktrees: true, onChoose: { _ in }, onCancel: {})
        try assertSnapshot(render(panel, size: NSSize(width: 340, height: 190)), named: "branch-picker")
        try skipIfRecorded()
    }

    /// A repository with three dated commits, a few branches, a worktree and every kind of
    /// change, in a sandbox with a fixed path so the worktree paths shown do not change.
    private func snapshotRepository() throws -> (sandbox: WorkspaceGitSandbox, location: WorkspaceFileLocation) {
        let sandbox = try WorkspaceGitSandbox(name: "view-snapshots")
        try sandbox.sh("git init -q -b main repo")
        try sandbox.sh("git config user.name 'Ada Lovelace' && git config user.email ada@example.com", in: "repo")
        func commit(_ message: String, _ date: String) throws {
            try sandbox.sh("git add -A && GIT_AUTHOR_DATE='\(date)' GIT_COMMITTER_DATE='\(date)' git commit -q -m '\(message)'",
                           in: "repo")
        }
        try sandbox.write([
            ".gitignore": "build/\n",
            "README.md": "# Greeter\n",
            "Package.swift": "// swift-tools-version:5.9\n",
            "Sources/App/main.swift": "print(greet())\n",
            "Sources/App/Greeting.swift": "func greet() -> String { \"Hello\" }\n",
            "Sources/Core/Model.swift": "struct Model {}\n",
            "docs/guide.md": "# Guide\n",
            "docs/old-notes.md": "Notes\n",
        ], in: "repo")
        try commit("Initial", "2024-03-01T09:00:00+0000")
        try sandbox.write(["Tests/AppTests/GreetingTests.swift": "import XCTest\n"], in: "repo")
        try commit("Add greeting tests", "2024-03-12T14:30:00+0000")
        try sandbox.write([
            "Sources/App/Greeting.swift": "func greet(_ name: String) -> String {\n    \"Hello, \\(name)\"\n}\n",
            "Sources/App/main.swift": "print(greet(\"world\"))\n",
            "Sources/Core/Person.swift": "struct Person {\n    let name: String\n}\n",
        ], in: "repo")
        try sandbox.sh("rm docs/old-notes.md", in: "repo")
        try commit("Greet people by name", "2024-03-14T16:45:00+0000")
        try sandbox.sh("""
            git branch feature/search HEAD~1
            git branch fix-typo
            git update-ref refs/remotes/origin/main HEAD~1
            git worktree add -q ../repo-docs fix-typo
            """, in: "repo")
        // One staged change, one staged new file, one unstaged change, one untracked and one ignored file.
        try sandbox.write([
            "README.md": "# Greeter\n\nGreets people.\n",
            "Sources/Core/Store.swift": "final class Store {}\n",
        ], in: "repo")
        try sandbox.sh("git add README.md Sources/Core/Store.swift", in: "repo")
        try sandbox.write([
            "Sources/App/Greeting.swift": "func greet(_ name: String) -> String {\n    \"Hello, \\(name)!\"\n}\n",
            "docs/notes.md": "Ideas\n",
            "build/output.log": "ok\n",
        ], in: "repo")
        return (sandbox, sandbox.location("repo"))
    }

    /// Relative commit ages are measured from a fixed day, a day after the last commit.
    private func fixClock() -> () -> Void {
        let saved = WorkspaceCommit.now
        WorkspaceCommit.now = { Date(timeIntervalSince1970: 1_710_504_000) } // 2024-03-15 12:00 UTC
        return { WorkspaceCommit.now = saved }
    }

    /// The explorer's Files and Changes trees with a few folders open and a file selected, over
    /// staged, unstaged, untracked and ignored files. The repository panel is collapsed here.
    func testExplorer() throws {
        let (sandbox, repo) = try snapshotRepository()
        defer { sandbox.tearDown() }
        let defaults = UserDefaults.standard
        let savedCollapsed = defaults.object(forKey: "GitHubCollapsed")
        defer { defaults.set(savedCollapsed, forKey: "GitHubCollapsed") }
        defaults.set(true, forKey: "GitHubCollapsed")
        let snapshot = try JSONDecoder().decode(HerdrSnapshot.self, from: JSONSerialization.data(withJSONObject: [
            "workspaces": [["workspace_id": "repo", "label": "repo"]],
            "tabs": [["tab_id": "repo:t1", "workspace_id": "repo", "label": "1"]],
            "panes": [["pane_id": "p1", "workspace_id": "repo", "tab_id": "repo:t1", "cwd": repo.root]],
            "agents": [], "layouts": [], "focused_pane_id": "p1",
        ] as [String: Any]))
        let location = try XCTUnwrap(WorkspaceFiles.location(snapshot: snapshot, workspaceID: "repo",
                                                             session: "test", machine: nil))

        for (name, changes, folders, selected) in [
            ("explorer-files", false, ["Sources", "Sources/App", "docs", "build"], "Sources/App/Greeting.swift"),
            ("explorer-changes", true, ["Sources", "Sources/App", "Sources/Core", "docs"], "Sources/App/Greeting.swift"),
        ] {
            let model = WorkspaceExplorerModel()
            model.showsChanges = changes
            let identity = model.treeIdentity(location)
            for folder in folders { model.tree.expand(folder, in: identity) }
            model.tree.selected = identity + "|" + selected
            let view = WorkspaceBrowserView(location: WorkspaceFiles.location(snapshot: snapshot, workspaceID: "repo", session: "test", machine: nil),
                                            machine: nil, refreshVersion: 0,
                                            onOpenFile: { _, _, _ in }, onOpenDiff: { _, _, _, _ in }, onNewTab: { _ in },
                                            onNewSpace: { _, _ in },
                                            onFindInFolder: { _, _ in }, onOpenWorktree: { _, _ in },
                                            onOpenCommitFile: { _, _, _ in }, model: model, explorerTab: changes ? "changes" : "files")
            // The Git bar under the tree loads its branch after the listing, out of the model's sight.
            try assertSnapshot(render(view, size: NSSize(width: 300, height: 600), settle: 5) {
                model.listing != nil && !model.isLoading
            }, named: name)
            XCTAssertNil(model.error)
        }
        try skipIfRecorded()
    }

    /// The Files tree scrolled into Sources/App, with Sources and App pinned at its top.
    func testExplorerStickyFolders() throws {
        let (sandbox, repo) = try snapshotRepository()
        defer { sandbox.tearDown() }
        let defaults = UserDefaults.standard
        let savedCollapsed = defaults.object(forKey: "GitHubCollapsed")
        defer { defaults.set(savedCollapsed, forKey: "GitHubCollapsed") }
        defaults.set(true, forKey: "GitHubCollapsed")
        let snapshot = try JSONDecoder().decode(HerdrSnapshot.self, from: JSONSerialization.data(withJSONObject: [
            "workspaces": [["workspace_id": "repo", "label": "repo"]],
            "tabs": [["tab_id": "repo:t1", "workspace_id": "repo", "label": "1"]],
            "panes": [["pane_id": "p1", "workspace_id": "repo", "tab_id": "repo:t1", "cwd": repo.root]],
            "agents": [], "layouts": [], "focused_pane_id": "p1",
        ] as [String: Any]))
        let location = try XCTUnwrap(WorkspaceFiles.location(snapshot: snapshot, workspaceID: "repo",
                                                             session: "test", machine: nil))
        let model = WorkspaceExplorerModel()
        let identity = model.treeIdentity(location)
        for folder in ["build", "docs", "Sources", "Sources/App", "Sources/Core"] { model.tree.expand(folder, in: identity) }
        let view = WorkspaceBrowserView(location: WorkspaceFiles.location(snapshot: snapshot, workspaceID: "repo", session: "test", machine: nil),
                                        machine: nil, refreshVersion: 0,
                                        onOpenFile: { _, _, _ in }, onOpenDiff: { _, _, _, _ in }, onNewTab: { _ in },
                                        onNewSpace: { _, _ in },
                                        onFindInFolder: { _, _ in }, onOpenWorktree: { _, _ in },
                                        onOpenCommitFile: { _, _, _ in }, model: model)
        var scrolled = false
        try assertSnapshot(render(view, size: NSSize(width: 300, height: 340), settle: 5) {
            guard model.listing != nil, !model.isLoading else { return false }
            guard !scrolled else { return true }
            // The root row, then build, its log, docs, its two files, Sources and App above the top.
            guard let scrollView = rendered.flatMap({ Self.treeScrollView(in: $0) }) else { return false }
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: 27 + 6 * 23 + 8))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            scrolled = true
            return false
        }, named: "explorer-sticky")
        try skipIfRecorded()
    }

    /// The scroll view of the explorer's tree: the one that can scroll.
    private static func treeScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView, let document = scrollView.documentView,
           document.frame.height > scrollView.contentView.bounds.height + 1 { return scrollView }
        for subview in view.subviews { if let found = treeScrollView(in: subview) { return found } }
        return nil
    }

    /// The repository panel's history, a commit's files, and its branches and worktrees.
    func testRepository() throws {
        let (sandbox, repo) = try snapshotRepository()
        defer { sandbox.tearDown() }
        let restoreClock = fixClock()
        defer { restoreClock() }
        let head = try XCTUnwrap(sandbox.shownCommits(at: repo).first).commit
        XCTAssertEqual(head.subject, "Greet people by name")

        func snapshot(tab: Int = 0, commit: WorkspaceCommit? = nil, height: CGFloat = 340) -> NSBitmapImageRep {
            // Its own store: the sandbox's path is the same in every test.
            let model = WorkspaceRepositoryModel(store: SpaceGitStore()), history = WorkspaceHistoryModel()
            let panel = WorkspaceRepositoryView(location: repo, refreshVersion: 0,
                                                onChange: {}, onNewSpace: nil, onOpenCommitFile: { _, _, _ in }, historyPath: .constant(nil),
                                                model: model, history: history, selectedTab: tab, selectedCommit: .constant(commit))
            let explorer = VStack(alignment: .leading, spacing: 0) {
                Text("EXPLORER").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .tracking(0.7).padding(.horizontal, 11).frame(height: 35)
                Divider()
                PanelTabStrip(tabs: PanelTab.explorer, selection: .constant(tab == 0 ? "history" : "branches"),
                              keepsTitles: true)
                Divider()
                panel
            }
            return render(explorer, size: NSSize(width: 300, height: height), settle: 2) {
                model.listing != nil && !model.isLoading && (commit == nil || model.commitFiles != nil)
                    && (tab == 1 || history.graph != nil)
            }
        }
        try assertSnapshot(snapshot(), named: "repository-history")
        try assertSnapshot(snapshot(commit: head), named: "repository-commit")
        try assertSnapshot(snapshot(tab: 1, height: 420), named: "repository-branches")
        try skipIfRecorded()
    }

    /// The graph at the narrowest width of the sidebar and at the one it starts with, in a dark and a light theme.
    func testHistoryGraph() throws {
        let restoreClock = fixClock()
        defer { restoreClock() }
        for (state, reading) in HistoryFixture.pictures {
            for width in [200, 244] {
                for id in [WoolooTheme.fallbackID, "catppuccin-latte"] {
                    let theme = try XCTUnwrap(WoolooTheme.named(id))
                    let model = HistoryFixture.model(reading).model
                    let picture = render(HistoryFixture.panel(model), size: NSSize(width: width, height: 640), theme: theme, settle: 2) {
                        model.graph != nil && (state == "alone" || (model.agents.count == 4 && model.landed.count == 1))
                    }
                    try assertSnapshot(picture, named: "history-\(state)-\(width)-\(theme.isDark ? "dark" : "light")")
                }
            }
        }
        try skipIfRecorded()
    }

    /// Both lists at the sidebar's usual width and at a narrow one, in a dark and a light theme, and the folded header.
    func testGitHubPanels() throws {
        let repo = WorkspaceFileLocation(machine: nil, session: "test", workspaceID: "github",
                                         workspaceLabel: "Wooloo", root: "/private/tmp/github-preview")
        let createdAt = Date().addingTimeInterval(-7_200)
        func item(_ number: Int, _ title: String, by author: String? = "roberto", labels: [WorkspaceGitHubLabel] = [],
                  closedBy: Int? = nil, branch: String? = nil, isDraft: Bool = false) -> WorkspaceGitHubItem {
            WorkspaceGitHubItem(number: number, title: title, url: "https://github.com/rarce/wooloo/issues/\(number)",
                                author: author.map { .init(login: $0) }, isDraft: isDraft, createdAt: createdAt, labels: labels,
                                closedByPullRequestsReferences: closedBy.map { [.init(number: $0)] }, headRefName: branch)
        }
        let bug = WorkspaceGitHubLabel(name: "bug", color: "d73a4a"), enhancement = WorkspaceGitHubLabel(name: "enhancement", color: "a2eeef")
        let needsMac = WorkspaceGitHubLabel(name: "needs-mac", color: "5319e7")
        let issues = [
            item(142, "Improve SSH reconnection", labels: [bug, enhancement]),
            item(138, "Keep file history close to Explorer", by: "a-rather-long-account-name", labels: [enhancement], closedBy: 140),
            item(131, "One Git state per worktree, shared by the Space list and Explorer", labels: [bug, enhancement, needsMac]),
            item(120, "Without labels", by: nil)
        ]
        let pulls = [
            item(145, "Preserve terminal focus"), item(144, "Name icon-only controls"),
            item(143, "Refresh Explorer and GitHub navigation", isDraft: true), item(140, "File history in Explorer", branch: "feature/history"),
            item(139, "Resolve the lock file")
        ]
        func status(_ mergeState: String, _ results: [WorkspaceGitHubCheck.Result] = [.passed], isDraft: Bool = false) -> WorkspacePullRequestStatus {
            WorkspacePullRequestStatus(checks: results.enumerated().map { .init(id: "\($0)", name: "Check", result: $1) },
                                       mergeState: mergeState, review: nil, isDraft: isDraft)
        }
        let statuses = [145: status("CLEAN"), 144: status("UNSTABLE", [.failed, .passed]), 143: status("DRAFT", isDraft: true),
                        140: status("BLOCKED", [.running, .passed]), 139: status("DIRTY")]
        func model() -> WorkspaceGitHubModel {
            WorkspaceGitHubModel(loadRepository: { _ in
                WorkspaceGitHubRepository(nameWithOwner: "rarce/wooloo", url: "https://github.com/rarce/wooloo", hasIssuesEnabled: true,
                                          issues: .init(totalCount: 4), pullRequests: .init(totalCount: 5))
            }, loadItems: { _, kind, _ in kind == .issues ? issues : pulls }, loadStatuses: { _, _ in statuses })
        }
        for (tab, width) in [("issues", 244.0), ("issues", 200), ("prs", 244), ("prs", 200)] {
            // Vesper's surfaces are almost its panel, where a pill drawn with one disappears.
            for id in ["catppuccin", "catppuccin-latte"] + (tab == "issues" && width == 244 ? ["vesper"] : []) {
                let theme = try XCTUnwrap(WoolooTheme.named(id)), model = model()
                let view = WorkspaceGitHubView(location: repo, isCollapsed: .constant(false), model: model, branch: "feature/history", selectedTab: tab)
                    .environment(\.locale, Locale(identifier: "en_US"))
                try assertSnapshot(render(view, size: NSSize(width: width, height: tab == "issues" ? 400 : 520), theme: theme, settle: 3) {
                    model.items != nil && !model.isLoading && (tab == "issues" || model.failedPullRequests == 1)
                }, named: "github-\(tab)-\(Int(width))-\(id == "vesper" ? id : theme.isDark ? "dark" : "light")")
            }
        }
        let folded = model()
        try assertSnapshot(render(WorkspaceGitHubView(location: repo, isCollapsed: .constant(true), model: folded),
                                  size: NSSize(width: 244, height: 39), settle: 3) { folded.failedPullRequests == 1 }, named: "github-folded")
        try skipIfRecorded()
    }

    /// The files column at 700 pt with GitHub asking to sign in, which leaves the room to the files and has a Retry that
    /// looks like a button, and with a list, which shares the column (#585) even with nothing in it.
    func testExplorerOverGitHub() throws {
        let (sandbox, repo) = try snapshotRepository()
        defer { sandbox.tearDown() }
        let defaults = UserDefaults.standard
        let savedCollapsed = defaults.object(forKey: "GitHubCollapsed")
        defer { defaults.set(savedCollapsed, forKey: "GitHubCollapsed") }
        defaults.set(false, forKey: "GitHubCollapsed")
        for (name, signedIn) in [("explorer-github-sign-in", false), ("explorer-github-list", true), ("explorer-github-empty", true)] {
            let github = WorkspaceGitHubModel(loadRepository: { _ in
                guard signedIn else { throw WorkspaceFileError.message("To get started with GitHub CLI, please run:  gh auth login") }
                return WorkspaceGitHubRepository(nameWithOwner: "rarce/wooloo", url: "https://github.com/rarce/wooloo", hasIssuesEnabled: true)
            }, loadItems: { _, _, _ in
                name == "explorer-github-empty" ? [] :
                [WorkspaceGitHubItem(number: 142, title: "Improve SSH reconnection", url: "https://github.com/rarce/wooloo/issues/142",
                                     author: .init(login: "roberto"))]
            })
            let model = WorkspaceExplorerModel()
            let view = WorkspaceBrowserView(location: repo, machine: nil, refreshVersion: 0,
                                            onOpenFile: { _, _, _ in }, onOpenDiff: { _, _, _, _ in }, onNewTab: { _ in },
                                            onNewSpace: { _, _ in },
                                            onFindInFolder: { _, _ in }, onOpenWorktree: { _, _ in },
                                            onOpenCommitFile: { _, _, _ in }, model: model, githubModel: github)
            try assertSnapshot(render(view, size: NSSize(width: 244, height: 700), settle: 5) {
                model.listing != nil && !model.isLoading && !github.isLoading && github.needsRoom == signedIn
                    && (signedIn || github.error != nil)
            }, named: name)
        }
        try skipIfRecorded()
    }

    /// What a window says of a herdr-core session that is down: the command is code to copy, apart from the prose (#585).
    func testDownCoreConnection() throws {
        let detail = HerdrConnectionDetail(
            text: "Waiting for herdr-core session “work” on this Mac to restart. wooloo keeps trying. If the session is stopped, start it by running this in Terminal:",
            command: CrewMachines.command("server start", session: "work"), next: "Or choose another session in the sidebar.")
        let view = ContentUnavailableView {
            Label("Disconnected", systemImage: "network.slash")
        } description: {
            HerdrConnectionDetailView(detail: detail)
        }
        try assertSnapshot(render(view, size: NSSize(width: 640, height: 320)), named: "core-disconnected")
        try skipIfRecorded()
    }

    func testGitHubDetails() throws {
        let sandbox = try WorkspaceGitSandbox()
        let previousSSH = WorkspaceFiles.sshExecutable
        defer { WorkspaceFiles.sshExecutable = previousSSH; sandbox.tearDown() }
        let repository = WorkspaceGitHubRepository(nameWithOwner: "team/app", url: "https://github.com/team/app",
                                                    hasIssuesEnabled: true)
        let item = WorkspaceGitHubItem(number: 7, title: "Update the setup guide", url: repository.url + "/issues/7",
                                       author: .init(login: "ana"))
        let markdown = """
            <!-- Template instructions --> ## Steps to reproduce

            1. Open **Settings**.
            2. Select the [setup guide](https://example.org/guide).

            ![Setup preview](../blob/main/docs/setup.png?raw=true)

            - [x] Confirm the current version
            - [ ] Update the example

            ```sh
            wooloo --version
            ```

            | Platform | Status |
            | --- | --- |
            | macOS | Verified |
            """
        let json = try JSONSerialization.data(withJSONObject: ["number": item.number, "title": item.title,
            "url": item.url, "author": ["login": "ana"], "state": "OPEN", "body": markdown,
            "labels": [["name": "documentation", "color": "0075ca"]]])
        func check(_ name: String, _ conclusion: String) -> [String: String] {
            ["name": name, "status": conclusion.isEmpty ? "IN_PROGRESS" : "COMPLETED", "conclusion": conclusion, "detailsUrl": repository.url]
        }
        let pull = WorkspaceGitHubItem(number: 8, title: "Rewrite the setup guide for the new installer", url: repository.url + "/pull/8",
                                       author: .init(login: "ana"))
        let pullJSON = try JSONSerialization.data(withJSONObject: ["number": pull.number, "title": pull.title, "url": pull.url,
            "author": ["login": "ana"], "state": "OPEN", "isDraft": false, "body": "Closes #7.\n\n## What changes\n\nThe guide follows the installer.",
            "headRefName": "docs/a-long-branch-name-for-the-setup-guide", "baseRefName": "main", "additions": 145, "deletions": 67,
            "changedFiles": 12, "statusCheckRollup": [check("Classify changes", "SUCCESS"), check("Build and every quick test on macOS", ""),
                                                      check("Links", "FAILURE")]])
        // Whichever is asked for: the last argument of ssh is the whole command.
        try sandbox.write(["issue.json": String(decoding: json, as: UTF8.self), "pull.json": String(decoding: pullJSON, as: UTF8.self), "ssh": """
            #!/bin/sh
            case "$*" in
                *baseRefName*) cat \(WorkspaceFiles.quote(sandbox.path("pull.json"))); touch \(WorkspaceFiles.quote(sandbox.path("prs"))) ;;
                *) cat \(WorkspaceFiles.quote(sandbox.path("issue.json"))); touch \(WorkspaceFiles.quote(sandbox.path("issues"))) ;;
            esac
            """], in: ".")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sandbox.path("ssh"))
        WorkspaceFiles.sshExecutable = sandbox.path("ssh")
        let machine = HerdrMachineProfile(id: "test", label: "Test", target: "test.example",
                                          session: "wooloo-ui-test", enabled: true)
        let location = WorkspaceFileLocation(machine: machine, session: machine.session, workspaceID: "repo",
                                             workspaceLabel: "Test", root: "/repo")
        for (kind, item, name) in [(WorkspaceGitHubKind.issues, item, "github-issue-detail"), (.prs, pull, "github-pr-detail")] {
            let detail = WorkspaceGitHubDetailView(item: item, kind: kind, repository: repository, location: location, reload: 0, onBack: {})
            try assertSnapshot(render(detail, size: NSSize(width: kind == .issues ? 300 : 244, height: 520), settle: 3) {
                FileManager.default.fileExists(atPath: sandbox.path(kind.rawValue))
            }, named: name)
        }
        try skipIfRecorded()
    }

    /// A committed repository with a few Swift sources and a README, at a fixed path, for the
    /// search results and the document editor.
    private func snapshotSources() throws -> (sandbox: WorkspaceGitSandbox, location: WorkspaceFileLocation) {
        let sandbox = try WorkspaceGitSandbox(name: "view-snapshots")
        let location = try sandbox.repository("repo", files: [
            "Sources/App/Greeter.swift": """
                import Foundation

                /// Greets people by name, politely or with some excitement.
                struct Greeter {
                    enum Tone: String, CaseIterable {
                        case polite, excited
                    }

                    let tone: Tone
                    var greetings = 0

                    init(tone: Tone = .polite) {
                        self.tone = tone
                    }

                    mutating func greet(_ name: String) -> String {
                        greetings += 1
                        switch tone {
                        case .polite: return "Hello, \\(name)."
                        case .excited: return "Hi \\(name)!" + String(repeating: "!", count: 2)
                        }
                    }

                    // Everyone in the list, one line each.
                    mutating func greetAll(_ names: [String]) -> [String] {
                        names.map { greet($0) }
                    }
                }

                """,
            "Sources/App/main.swift": """
                var greeter = Greeter(tone: .excited)
                for name in CommandLine.arguments.dropFirst() {
                    print(greeter.greet(name))
                }

                """,
            "Sources/Core/Person.swift": """
                struct Person: Hashable {
                    let name: String
                    var nickname: String?

                    var displayName: String { nickname ?? name }
                }

                """,
            "README.md": """
                # Greeter

                A tiny command line tool that **greets people** by name. See `Sources/App` for the code.

                ## Usage

                1. Build it with `swift build`.
                2. Run it with the names to greet:

                ```sh
                swift run greeter Ada Grace
                ```

                | Tone | Output |
                | --- | --- |
                | polite | Hello, Ada. |
                | excited | Hi Ada!!! |

                > Greetings are counted, so a greeter knows how many people it met.

                """,
        ])
        return (sandbox, location)
    }

    /// Project search results for a query in three files, and the same with the replace field.
    func testSearch() throws {
        let (sandbox, repo) = try snapshotSources()
        defer { sandbox.tearDown() }
        for (name, replace) in [("search-results", false), ("search-replace", true)] {
            let model = WorkspaceSearchModel()
            model.options.query = "name"
            model.showsReplace = replace
            model.replacement = replace ? "fullName" : ""
            model.setLocation(repo)
            let view = WorkspaceSearchView(model: model, onOpen: { _, _, _, _ in })
            try assertSnapshot(render(view, size: NSSize(width: 820, height: 480), settle: 2) {
                model.result != nil && !model.isSearching
            }, named: name)
            XCTAssertNil(model.error)
            XCTAssertEqual(model.matches.count, 15)
        }
        try skipIfRecorded()
    }

    /// A loaded document as ContentView shows it, with its text already read.
    private func loadedDocument(_ path: String, at location: WorkspaceFileLocation) throws -> Binding<WorkspaceDocument> {
        let contents = try WorkspaceFiles.read(path, at: location)
        var document = WorkspaceDocument(location: location, path: path, kind: .file)
        document.text = contents.text
        document.savedText = contents.text
        document.version = contents.version
        document.isLoading = false
        return Binding(get: { document }, set: { document = $0 })
    }

    /// The editor's text view once tree-sitter has colored it: its text has several colors.
    /// Its caret, the system insertion indicator, fades in and out on its own even offscreen,
    /// so it is hidden.
    private func highlightedEditor() -> TextView? {
        func find(_ view: NSView) -> TextView? {
            if let textView = view as? TextView { return textView }
            return view.subviews.lazy.compactMap(find).first
        }
        guard let host = rendered, let textView = find(host) else { return nil }
        for case let caret as NSTextInsertionIndicator in textView.subviews { caret.displayMode = .hidden }
        let storage = textView.textStorage!
        var colors = Set<NSColor>()
        storage.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let color = value as? NSColor { colors.insert(color) }
        }
        return colors.count >= 4 ? textView : nil
    }

    /// A Swift file in the editor, highlighted, then with the find bar open on a query.
    func testConfigurationEditor() throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let repo = try sandbox.repository("repo", files: ["server.conf": """
        # Application server
        [server]
        host = "localhost"
        port = 8080
        enabled = true
        timeout = 30 ; seconds

        [logging]
        level = "info"
        path = /var/log/app.log
        """])
        let view = WorkspaceDocumentView(document: try loadedDocument("server.conf", at: repo))
        try assertSnapshot(render(view, size: NSSize(width: 820, height: 420), settle: 3) {
            highlightedEditor() != nil
        }, named: "editor-configuration")
        try skipIfRecorded()
    }

    func testDocumentEditor() throws {
        let (sandbox, repo) = try snapshotSources()
        defer { sandbox.tearDown() }
        let size = NSSize(width: 820, height: 560)
        let path = "Sources/App/Greeter.swift"

        let plain = WorkspaceDocumentView(document: try loadedDocument(path, at: repo))
        try assertSnapshot(render(plain, size: size, settle: 3) { highlightedEditor() != nil },
                           named: "editor-swift")

        // The find bar is opened once the view is up, as ⌘F does, so it searches the loaded text.
        let find = DocumentFindModel()
        find.options.query = "greet"
        let searching = WorkspaceDocumentView(document: try loadedDocument(path, at: repo), find: find)
        DispatchQueue.main.async { find.open(replace: false, query: nil) }
        try assertSnapshot(render(searching, size: size, settle: 3) {
            guard let textView = highlightedEditor(), find.current == 0 else { return false }
            let layers = textView.layer?.sublayers?.filter { $0.cornerRadius == 2 && $0.backgroundColor != nil }
            return layers?.count == find.count
        }, named: "editor-find")
        XCTAssertEqual(find.count, 7)
        try skipIfRecorded()
    }

    /// An edited file that changed on disk: the banner offers to reload it or keep the edits.
    func testDocumentChangedOnDisk() throws {
        let (sandbox, repo) = try snapshotSources()
        defer { sandbox.tearDown() }
        let binding = try loadedDocument("Sources/App/Greeter.swift", at: repo)
        binding.wrappedValue.text += "// mine\n"
        binding.wrappedValue.diskState = .changed(version: WorkspaceFiles.gitBlobHash(Data("theirs".utf8)))
        let view = WorkspaceDocumentView(document: binding)
        try assertSnapshot(render(view, size: NSSize(width: 820, height: 300), settle: 3) { highlightedEditor() != nil },
                           named: "editor-changed-on-disk")
        try skipIfRecorded()
    }

    /// The editor pane at the narrowest width ContentView leaves it (its `mainMinimum`, 360 pt), with the most the
    /// status bar can hold: unsaved edits over a newer version on disk that Keep Mine kept, uncommitted changes, and
    /// the viewed item. Nothing may be cut in the middle of a glyph, and the trailing items stay at the right edge.
    func testEditorStatusBarAtMinimumWidthKeepingMine() throws {
        let (sandbox, repo) = try snapshotSources()
        defer { sandbox.tearDown() }
        let original = try String(contentsOf: URL(fileURLWithPath: sandbox.path("repo/Sources/App/Greeter.swift")), encoding: .utf8)
        try sandbox.write(["Sources/App/Greeter.swift": original + "\nlet changedOnDisk = 1\n"], in: "repo")
        let binding = try loadedDocument("Sources/App/Greeter.swift", at: repo)
        binding.wrappedValue.text += "// mine\n"
        let theirs = WorkspaceFiles.gitBlobHash(Data("theirs".utf8))
        binding.wrappedValue.diskState = .changed(version: theirs)
        let moment = Date(timeIntervalSince1970: 1_700_000_000)
        binding.wrappedValue.kept = EditorKeptEdits(overVersion: theirs, keptAt: moment, changedAt: moment)
        let view = WorkspaceDocumentView(document: binding)
        try assertSnapshot(render(view, size: NSSize(width: 360, height: 300), settle: 3) { highlightedEditor() != nil },
                           named: "editor-narrow-keep-mine")
        try skipIfRecorded()
    }

    /// The same width with a file that changed on disk under a clean tab: the changed-on-disk notice and the counts.
    func testEditorStatusBarAtMinimumWidthChangedOnDisk() throws {
        let (sandbox, repo) = try snapshotSources()
        defer { sandbox.tearDown() }
        let original = try String(contentsOf: URL(fileURLWithPath: sandbox.path("repo/Sources/App/Greeter.swift")), encoding: .utf8)
        try sandbox.write(["Sources/App/Greeter.swift": original + "\nlet changedOnDisk = 1\n"], in: "repo")
        let binding = try loadedDocument("Sources/App/Greeter.swift", at: repo)
        let moment = Date(timeIntervalSince1970: 1_700_000_000)
        binding.wrappedValue.unseen = UnseenChange(baseline: "before\n", changedAt: moment)
        let view = WorkspaceDocumentView(document: binding)
        try assertSnapshot(render(view, size: NSSize(width: 360, height: 300), settle: 3) { highlightedEditor() != nil },
                           named: "editor-narrow-changed-on-disk")
        try skipIfRecorded()
    }

    /// A README in the document's rendered Markdown preview.
    func testMarkdownPreview() throws {
        let (sandbox, repo) = try snapshotSources()
        defer { sandbox.tearDown() }
        try withPreviewStyle(.theme) {
            let view = WorkspaceDocumentView(document: try loadedDocument("README.md", at: repo))
            try assertSnapshot(render(view, size: NSSize(width: 820, height: 560), settle: 3), named: "markdown-preview")
        }
        try skipIfRecorded()
    }

    /// The same README as a white document page on the dark theme.
    func testMarkdownPreviewDocument() throws {
        let (sandbox, repo) = try snapshotSources()
        defer { sandbox.tearDown() }
        try withPreviewStyle(.document) {
            let view = WorkspaceDocumentView(document: try loadedDocument("README.md", at: repo))
            try assertSnapshot(render(view, size: NSSize(width: 820, height: 560), settle: 3),
                               named: "markdown-preview-document")
        }
        try skipIfRecorded()
    }

    func testMarkdownTables() throws {
        try markdownTables(style: .theme, name: "markdown-tables")
    }

    func testMarkdownTablesDocument() throws {
        try markdownTables(style: .document, name: "markdown-tables-document")
    }

    func testNotebookPreview() async throws {
        try await notebookPreview(style: .theme, name: "notebook-preview")
    }

    func testNotebookPreviewDocument() async throws {
        try await notebookPreview(style: .document, name: "notebook-preview-document")
    }

    private func notebookPreview(style: MarkdownPreviewStyle, name: String) async throws {
        let harness = NotebookPreviewHarness(try NotebookPreviewFixtures.snapshot, style: style)
        defer { harness.close() }
        let web = try await harness.ready()
        let image = try await harness.capture(web)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        let viewport = harness.viewport
        let suffix = viewport["width"] == 1000 && viewport["height"] == 800 ? ""
            : "-viewport\(viewport["width"] ?? 0)x\(viewport["height"] ?? 0)"
        try assertSnapshot(bitmap, named: name + suffix)
        try skipIfRecorded()
    }

    private func markdownTables(style: MarkdownPreviewStyle, name: String) throws {
        let location = WorkspaceFileLocation(machine: nil, session: "work", workspaceID: "tables",
                                             workspaceLabel: "Tables", root: "/private/tmp")
        try withPreviewStyle(style) {
            let preview = MarkdownPreviewView(text: MarkdownTableFixtures.snapshot, path: "tables.md",
                                              location: location, onOpenFile: { _ in })
            try assertSnapshot(render(preview, size: NSSize(width: 1000, height: 800), settle: 3), named: name)
        }
        try skipIfRecorded()
    }

    private func withPreviewStyle(_ style: MarkdownPreviewStyle, _ body: () throws -> Void) rethrows {
        let suite = "wooloo-snapshot-preview-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let previous = snapshotDefaults
        snapshotDefaults = defaults
        defer {
            snapshotDefaults = previous
            defaults.removePersistentDomain(forName: suite)
        }
        defaults.set(style.rawValue, forKey: MarkdownPreviewStyle.storageKey)
        try body()
    }

    /// The terminal font of the saved window snapshots; with the fallback font every glyph differs.
    private func skipWithoutTerminalFont() throws {
        guard ProcessInfo.processInfo.environment["WOOLOO_RECORD_SNAPSHOTS"] == "1"
                || NSFont(name: "FiraCodeNFM-Reg", size: 12) != nil else {
            throw XCTSkip("Snapshots with a terminal are compared only where FiraCode Nerd Font Mono is installed")
        }
    }

    /// A fixed reading of this Mac for the sidebar's HOST section.
    private static let hostSample: HostSample = {
        var sample = HostSample(hostname: "studio")
        sample.cpuUsage = 0.23
        sample.loadAverage = [1.52, 1.31, 1.07]
        sample.cpuCount = 12
        sample.memoryUsed = 19_750_000_000
        sample.memoryTotal = 34_359_738_368
        sample.uptime = 273_900
        sample.diskFree = 312_000_000_000
        sample.diskTotal = 994_000_000_000
        return sample
    }()

    /// Two Spaces over the snapshot repository and its worktree, four agents in different
    /// states, and a first tab split in two panes.
    private static func herdrSnapshot(repo: String, docs: String) -> [String: Any] {
        [
            "workspaces": [
                ["workspace_id": "w1", "label": "greeter", "agent_status": "working", "active_tab_id": "w1:t1"],
                ["workspace_id": "w2", "label": "docs", "agent_status": "done", "active_tab_id": "w2:t1"],
            ],
            "tabs": [
                ["tab_id": "w1:t1", "workspace_id": "w1", "label": "build"],
                ["tab_id": "w1:t2", "workspace_id": "w1", "label": "review"],
                ["tab_id": "w2:t1", "workspace_id": "w2", "label": "1"],
            ],
            "panes": [
                ["pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "cwd": repo],
                ["pane_id": "w1:p2", "workspace_id": "w1", "tab_id": "w1:t1", "cwd": repo, "agent_status": "working"],
                ["pane_id": "w1:p3", "workspace_id": "w1", "tab_id": "w1:t2", "cwd": repo, "agent_status": "blocked"],
                ["pane_id": "w1:p4", "workspace_id": "w1", "tab_id": "w1:t2", "cwd": repo, "agent_status": "idle"],
                ["pane_id": "w2:p1", "workspace_id": "w2", "tab_id": "w2:t1", "cwd": docs, "agent_status": "done"],
            ],
            "agents": [
                ["pane_id": "w1:p2", "workspace_id": "w1", "tab_id": "w1:t1", "agent": "claude",
                 "agent_status": "working", "title": "Greet people by nickname"],
                ["pane_id": "w1:p3", "workspace_id": "w1", "tab_id": "w1:t2", "agent": "codex",
                 "agent_status": "blocked", "title": "Allow running swift test?"],
                ["pane_id": "w1:p4", "workspace_id": "w1", "tab_id": "w1:t2", "agent": "opencode", "agent_status": "idle"],
                ["pane_id": "w2:p1", "workspace_id": "w2", "tab_id": "w2:t1", "agent": "claude",
                 "agent_status": "done", "title": "Document the greeter"],
            ],
            "layouts": [
                ["tab_id": "w1:t1", "area": ["x": 0, "y": 0, "width": 100, "height": 40],
                 "panes": [["pane_id": "w1:p1", "rect": ["x": 0, "y": 0, "width": 50, "height": 40]],
                           ["pane_id": "w1:p2", "rect": ["x": 50, "y": 0, "width": 50, "height": 40]]]],
            ],
            "focused_workspace_id": "w1", "focused_tab_id": "w1:t1", "focused_pane_id": "w1:p1",
        ]
    }

    /// A surface frame of the first tab: a shell on the left, an agent on the right and Herdr's
    /// border between them, filling `width` × `height` cells.
    private static func terminalFrame(width: Int, height: Int) -> Data {
        let split = width / 2
        var rows = Array(repeating: RowBuilder(width: split), count: height)
        var agent = Array(repeating: RowBuilder(width: width - split - 1), count: height)
        let prompt = Color.ansi(3), path = Color.ansi(5), dim = Color.palette(244)
        func shell(_ y: Int, _ command: String) {
            rows[y].put("~/greeter", foreground: path, modifier: 1)
            rows[y].put(" main ", foreground: Color.ansi(6))
            rows[y].put("$ ", foreground: prompt, modifier: 1)
            rows[y].put(command)
        }
        shell(0, "git status --short")
        rows[1].put("M  ", foreground: Color.ansi(3)); rows[1].put("README.md")
        rows[2].put(" M ", foreground: Color.ansi(2)); rows[2].put("Sources/App/Greeting.swift")
        rows[3].put("A  ", foreground: Color.ansi(3)); rows[3].put("Sources/Core/Store.swift")
        rows[4].put("?? ", foreground: dim); rows[4].put("docs/notes.md")
        shell(6, "swift build")
        rows[7].put("Building for debugging...", foreground: dim)
        rows[8].put("[1/4] ", foreground: dim); rows[8].put("Compiling Core Person.swift")
        rows[9].put("[2/4] ", foreground: dim); rows[9].put("Compiling App Greeting.swift")
        rows[10].put("Greeting.swift:2:5: ", modifier: 1)
        rows[10].put("warning: ", foreground: Color.ansi(4), modifier: 1)
        rows[10].put("unused result")
        rows[11].put("[4/4] ", foreground: dim); rows[11].put("Linking greeter")
        rows[12].put("Build complete! ", foreground: Color.ansi(3), modifier: 1)
        rows[12].put("(1.84s)", foreground: dim)
        shell(14, "swift run greeter Ada Grace")
        rows[15].put("Hello, Ada!")
        rows[16].put("Hello, Grace!")
        shell(18, "")

        agent[0].put("\u{256D}" + String(repeating: "\u{2500}", count: 30) + "\u{256E}", foreground: Color.rgb(0xD97757))
        agent[1].put("\u{2502} ", foreground: Color.rgb(0xD97757)); agent[1].put("Claude Code", modifier: 1)
        agent[2].put("\u{2502} ", foreground: Color.rgb(0xD97757)); agent[2].put("cwd: ~/greeter", foreground: dim)
        for y in 1...2 { agent[y].put(String(repeating: " ", count: 31 - agent[y].column) + "\u{2502}", foreground: Color.rgb(0xD97757)) }
        agent[3].put("\u{2570}" + String(repeating: "\u{2500}", count: 30) + "\u{256F}", foreground: Color.rgb(0xD97757))
        agent[5].put("> ", foreground: dim); agent[5].put("Greet people by their nickname when they have one")
        agent[7].put("\u{25CF} ", foreground: Color.ansi(3)); agent[7].put("Read(Sources/Core/Person.swift)", modifier: 1)
        agent[8].put("  \u{23BF} Read 4 lines", foreground: dim)
        agent[10].put("\u{25CF} ", foreground: Color.ansi(3)); agent[10].put("Update(Sources/App/Greeting.swift)", modifier: 1)
        agent[11].put("  \u{23BF} Updated with 2 additions and 1 removal", foreground: dim)
        agent[12].put("    2 ", foreground: dim)
        agent[12].put("-    \"Hello, \\(name)!\"", foreground: Color.rgb(0xF7768E))
        agent[13].put("    2 ", foreground: dim)
        agent[13].put("+    \"Hello, \\(person.displayName)!\"", foreground: Color.rgb(0x9ECE6A))
        agent[15].put("\u{273B} ", foreground: Color.rgb(0xD97757))
        agent[15].put("Running tests\u{2026} ", foreground: Color.rgb(0xD97757))
        agent[15].put("(esc to interrupt)", foreground: dim)

        var model = SurfaceModel(width: width, height: height)
        for y in 0..<height {
            var row = rows[y].cells + [HerdrCell(symbol: "\u{2502}", foreground: dim, background: 0, modifier: 0, skip: false)]
            row += agent[y].cells
            model.setRow(y, row)
        }
        model.cursor = HerdrCursor(x: 17, y: 18, visible: true, shape: 0)
        // The same full frame as `SurfaceModel.surfaceFrame`, with two panes.
        var writer = SurfaceWireWriter()
        writer.number(13)
        writer.string(model.bootID)
        writer.number(model.projectionRevision)
        writer.number(model.revision)
        writer.number(model.cells.count)
        for cell in model.cells { writer.cell(cell) }
        writer.number(width)
        writer.number(height)
        writer.cursor(model.cursor)
        writer.number(0) // hyperlinks
        writer.number(0) // legacy graphics bytes
        writer.number(2)
        for (index, (id, rect)) in [("w1:p1", HerdrRect(x: 0, y: 0, width: split, height: height)),
                                    ("w1:p2", HerdrRect(x: split + 1, y: 0, width: width - split - 1, height: height))]
            .enumerated() {
            writer.string(id)
            writer.number(1) // content revision
            writer.rect(rect)
            writer.rect(rect)
            writer.byte(0) // scroll region: None
            writer.byte(0) // scrollbar: None
            writer.byte(index == 0 ? 1 : 0) // focused
            writer.byte(0) // mouse reporting
            writer.byte(0) // sgr pixel mouse
            writer.byte(0) // alternate screen
            writer.number(0); writer.number(0)
        }
        writer.number(0) // splits
        writer.byte(0) // popup: None
        writer.number(0) // graphics assets
        writer.number(0) // graphics placements
        writer.number(0) // retained graphics keys
        return writer.data
    }

    /// Hides text carets, which fade in and out on their own even offscreen.
    private func hideCarets(in view: NSView) {
        if let caret = view as? NSTextInsertionIndicator { caret.displayMode = .hidden }
        view.subviews.forEach(hideCarets)
    }

    private func containsProgressIndicator(_ view: NSView) -> Bool {
        view is NSProgressIndicator || view.subviews.contains(where: containsProgressIndicator)
    }

    /// Renders the whole window against a fake Herdr session "work": two Spaces over the
    /// snapshot repository and its worktree, agents in four states, a tab split between a shell
    /// and an agent from the binary client endpoint, the explorer and repository panel, and fixed
    /// host stats. `documents` opens editor tabs at the selected Space's location beforehand.
    private func renderMainWindow(size: NSSize = NSSize(width: 1280, height: 800),
                                  agentsInSelectedSpaceOnly: Bool = false,
                                  configureSnapshot: (inout [String: Any]) -> Void = { _ in },
                                  documents: ((WorkspaceFileLocation) -> WorkspaceDocumentStore)? = nil,
                                  ready: @escaping () -> Bool = { true }) throws -> NSBitmapImageRep {
        let (sandbox, repo) = try snapshotRepository()
        defer { sandbox.tearDown() }
        let restoreClock = fixClock()
        defer { restoreClock() }
        let config = try TemporaryHerdrConfig("""
            [ui.toast]
            delivery = "off"
            """)
        defer { config.restore() }
        let savedSample = HostProbe.localSample
        HostProbe.localSample = { _ in Self.hostSample }
        defer { HostProbe.localSample = savedSample }
        AgentQuotaMonitor.isPollingEnabled = false
        let quotas = AgentQuotaMonitor.shared(for: nil)
        quotas.apply(.claude, .success(AgentQuota(windows: [
            QuotaWindow(id: "five_hour", label: "5H", usedFraction: 0.12, resetsAt: nil),
            QuotaWindow(id: "seven_day", label: "7D", usedFraction: 0.31, resetsAt: nil),
        ], plan: "max", capturedAt: Date())))
        quotas.apply(.codex, .success(AgentQuota(windows: [
            QuotaWindow(id: "codex-primary", label: "7D", usedFraction: 0.78, resetsAt: nil),
        ], plan: "plus", capturedAt: Date())))
        defer {
            AgentQuotaMonitor.isPollingEnabled = true
            for provider in AgentProvider.allCases { quotas.apply(provider, .success(nil)) }
        }

        let defaults = UserDefaults.standard
        let values: [String: Any] = [
            "HerdrLastSession": "work", "SidebarWidth": 206.0, "FilesSidebarWidth": 244.0,
            "AgentsInSelectedSpaceOnly": agentsInSelectedSpaceOnly, "HostStatsCollapsed": false, "GitHubCollapsed": false,
            "AgentQuotasCollapsed": true, "AgentQuotasInSelectedSpaceOnly": false,
            AgentQuotaConsent.storageKey: AgentQuotaConsent(machines: [AgentQuotaConsent.key(for: nil)]).stored,
            WoolooTypography.baseKey: WoolooTypography.defaultBase, WoolooTypography.codeKey: WoolooTypography.defaultCode,
            HerdrNotifier.dockBadgeKey: false, DiffDisplayMode.storageKey: DiffDisplayMode.unified.rawValue,
            MarkdownPreviewStyle.storageKey: MarkdownPreviewStyle.theme.rawValue,
        ]
        let saved = values.keys.map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        for (key, value) in values { defaults.set(value, forKey: key) }

        // A fixed root, never the user's sessions; short, for the 104-byte socket path limit.
        let root = URL(fileURLWithPath: "/private/tmp/wooloo-tests/main-window")
        try? FileManager.default.removeItem(at: root)
        let savedRoot = HerdrStore.sessionRoot
        HerdrStore.sessionRoot = root
        defer {
            HerdrStore.sessionRoot = savedRoot
            try? FileManager.default.removeItem(at: root)
        }
        let store = HerdrStore()
        XCTAssertEqual(store.sessionName, "work")
        var snapshot = Self.herdrSnapshot(repo: repo.root, docs: sandbox.path("repo-docs"))
        configureSnapshot(&snapshot)
        let server = try FakeHerdrServer(path: store.socketPath) { method, _ in
            switch method {
            case "session.snapshot": return ["result": ["snapshot": snapshot]]
            case "pane.read": return ["result": ["read": ["text": ""]]]
            default: return ["error": ["message": "\(method) is not allowed here"]]
            }
        }
        defer { server.stop() }
        // The terminal area of the window with both sidebars at their default widths.
        let columns = Int((size.width - 206 - 244 - 2 - 20) / TerminalPaneView.cellWidth)
        let lines = Int((size.height - 35 - 31 - 2 - 18) / TerminalPaneView.cellHeight)
        let endpoint = try FakeSurfaceEndpoint(path: store.clientSocketPath,
                                               afterHello: [Self.terminalFrame(width: columns, height: lines)])
        defer { endpoint.stop() }
        defer { store.stop() }

        let decoded = try JSONDecoder().decode(HerdrSnapshot.self, from: JSONSerialization.data(withJSONObject: snapshot))
        let location = try XCTUnwrap(WorkspaceFiles.location(snapshot: decoded, workspaceID: "w1",
                                                             session: "work", machine: nil))
        let window = ContentView(herdr: store, documents: documents?(location))
            // Offscreen windows are never key; the HOST section samples only in an active window.
            .environment(\.controlActiveState, .key)
        let bitmap = render(window, size: size, settle: 5) {
            guard let host = rendered else { return false }
            hideCarets(in: host)
            return store.isConnected && store.surfaceLayout?.paneIDs.count == 2
                && !containsProgressIndicator(host) && ready()
        }
        XCTAssertEqual(store.selectedTabID, "w1:t1")
        return bitmap
    }

    func testDestinationSidebarGroups() throws {
        let oldSession = UserDefaults.standard.string(forKey: "HerdrLastSession")
        let oldSSH = WorkspaceFiles.sshExecutable
        defer {
            UserDefaults.standard.set(oldSession, forKey: "HerdrLastSession")
            WorkspaceFiles.sshExecutable = oldSSH
        }
        UserDefaults.standard.set("default", forKey: "HerdrLastSession")
        WorkspaceFiles.sshExecutable = "/usr/bin/false"
        let local = HerdrStore()
        let remote = HerdrStore()
        remote.setPresentationActive(false)
        remote.connect(to: HerdrMachineProfile(id: "preview", label: "Devbox", target: "preview.invalid", session: "agents", enabled: true))
        // Freeze fixtures before rendering: no test connects to a saved host or a user session.
        remote.stop()
        defer { local.stop(); remote.stop() }
        let snapshot = try JSONDecoder().decode(HerdrSnapshot.self,
            from: JSONSerialization.data(withJSONObject: Self.herdrSnapshot(repo: "/work/wooloo", docs: "/work/docs")))
        local.receive(snapshot)
        local.select(workspaceID: "w1")
        remote.receive(snapshot)
        let notifier = HerdrNotifier()
        defer { notifier.reset() }
        let view = VStack(alignment: .leading, spacing: 14) {
            HerdrDestinationSection(store: local, notifier: notifier, spaceDrag: SpaceDragModel(), tabDrag: TabDragModel(), active: true, grouped: true,
                select: { _ in }, create: {}, rename: { _ in }, close: { _ in }, collapsed: .constant(false))
            HerdrDestinationSection(store: remote, notifier: notifier, spaceDrag: SpaceDragModel(), tabDrag: TabDragModel(), active: false, grouped: true,
                select: { _ in }, create: {}, rename: { _ in }, close: { _ in }, collapsed: .constant(false))
            Spacer()
        }.padding(10)
        try assertSnapshot(render(view, size: NSSize(width: 246, height: 340)), named: "destination-groups")
        try skipIfRecorded()
    }

    /// The Crew and Board tabs of the AGENTS section, at the sidebar's default and least widths.
    func testCrewAndBoardTabs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent(".herdr")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try WorkspaceFiles.run("/usr/bin/git", ["-C", root.path, "init", "-q"], limit: 4096)
        let roles = ["lead", "dev", "reviewer", "docs"]
        try (["version=1", "[workspace]", "label=\"greeter\"", "[board]", "writer=\"lead\"", "tab=\"status\""]
            + roles.flatMap { ["[[roles]]", "name=\"\($0)\"", "prompt=\"Work.\""] }).joined(separator: "\n")
            .write(to: directory.appendingPathComponent("crew.toml"), atomically: true, encoding: .utf8)
        // Always as old, so the picture does not age.
        let updated = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-5.5 * 60))
        try #"""
        {"version":1,"updatedAt":"\#(updated)","updatedBy":"lead","sessions":[
        {"role":"lead","state":"working","now":"Review the release checklist","next":["Verify the signed build"]},
        {"role":"dev","state":"working","now":"Greet people by nickname","next":["Add the nickname to the profile","Test it"]},
        {"role":"reviewer","state":"idle","now":"idle","next":[]},
        {"role":"docs","state":"working","now":"Document the nicknames","next":["Update the guide"]}],
        "owner":{"urgent":["Approve the release window"],"beforeMain":["Name the release"],"optional":[]},"recent":[]}
        """#.write(to: directory.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let crew = CrewRoot.crewID(root: root.path)
        let core = FakeCore()
        func terminal(_ address: String, _ role: String, _ state: String, msg: String? = nil) -> CoreTerminal {
            CoreTerminal(address: address, argv: ["claude"], cwd: root.path, labels: ["crew.project": crew, "crew.tab": role],
                         state: "live", status: CoreStatus(state: state, app: "claude-code", msg: msg, title: nil))
        }
        core.lock.withLock {
            core.terminals = [terminal("t1", "lead", "working"), terminal("t2", "dev", "blocked", msg: "Allow running swift test?"),
                              terminal("t3", "reviewer", "idle")]
        }
        let backend = CoreSessionBackend(target: .local(hc: "/unused", session: "fixture"), makeTransport: { _ in core.connect() })
        _ = try backend.connection()
        defer { backend.disconnect() }
        let space = CrewSpace(id: "board", label: "greeter", root: root.path, context: "local", backend: backend)
        let model = CrewBoardModel()
        model.start(identity: space.identity) { try await space.read(.board) }
        defer { model.stop() }
        let agents = [("t1", AgentState.working), ("t2", .blocked), ("t3", .idle)].map {
            WoolooAgent(paneID: $0.0, spaceID: nil, tabID: nil, kind: "claude", name: $0.0, detail: nil, state: $0.1, statusLabel: "", progress: 0)
        }
        var times = AgentTimes()
        times.observe([], at: Date())
        times.observe(agents.map { ($0.paneID, $0.state, 0) }, at: Date().addingTimeInterval(-12.5 * 60))
        for theme in [try XCTUnwrap(WoolooTheme.named("vesper")), try XCTUnwrap(WoolooTheme.named("catppuccin-latte"))] {
            for width in theme.isDark ? [192.0, 146] : [192] {
                let requests = core.callsTo("terminal.list").count
                var menu: CrewRosterMenu?
                let panel = CrewRosterPanel(space: space, unavailable: "", editing: false, showsBoardTab: true, boardModel: model,
                                            start: CrewStartModel(), restart: CrewRestartModel(), manage: { _, _ in }, focus: { _ in false },
                                            menuChanged: { menu = $0 }, agents: Dictionary(uniqueKeysWithValues: agents.map { ($0.paneID, $0) }),
                                            times: times, activePaneID: "t1")
                let name = "\(Int(width))-\(theme.id)"
                let roster = render(panel.frame(width: width).padding(7).frame(maxHeight: .infinity, alignment: .top).background(theme.sidebarBackground), size: NSSize(width: width + 14, height: 330), theme: theme, settle: 3) {
                    model.board?.state == .ready && core.callsTo("terminal.list").count > requests
                }
                try assertSnapshot(roster, named: "crew-tab-\(name)")
                XCTAssertEqual(menu?.actions.contains(.manage), true, "the header's menu")
                let board = render(CrewBoardPanel(space: space, unavailable: "", boardModel: model,
                                                  terminals: core.lock.withLock { core.terminals }, focus: { _ in false },
                                                  openFullBoard: {}, manageCrew: { _ in }).frame(width: width).padding(7)
                                    .frame(maxHeight: .infinity, alignment: .top).background(theme.sidebarBackground),
                                   size: NSSize(width: width + 14, height: 400), theme: theme, settle: 3) { model.board?.state == .ready }
                try assertSnapshot(board, named: "board-tab-\(name)")
            }
        }
        try skipIfRecorded()
    }

    func testAgentSidebarShowsRequestDetailsAndOffersToResetAnEmptyFilter() throws {
        try skipWithoutTerminalFont()
        for spaceOnly in [false, true] {
            let bitmap = try renderMainWindow(agentsInSelectedSpaceOnly: spaceOnly, configureSnapshot: { snapshot in
                // The selected Space has no agents. Two requests in the other Space share a prefix.
                var panes = snapshot["panes"] as? [[String: Any]] ?? []
                panes.append(["pane_id": "w2:p2", "workspace_id": "w2", "tab_id": "w2:t1"])
                snapshot["panes"] = panes
                snapshot["agents"] = ["README.md", "LICENSE"].enumerated().map { index, file in
                    ["pane_id": "w2:p\(index + 1)", "workspace_id": "w2", "tab_id": "w2:t1",
                     "agent": "codex", "agent_status": "blocked", "title": "Allow the changes to \(file)?"]
                }
            })
            // Compare only the agent list and its controls.
            let image = try XCTUnwrap(bitmap.cgImage)
            let scale = CGFloat(image.width) / 1280
            let region = CGRect(x: 0, y: 158 * scale, width: 206 * scale, height: 330 * scale)
            let sidebar = NSBitmapImageRep(cgImage: try XCTUnwrap(image.cropping(to: region)))
            try assertSnapshot(sidebar, named: spaceOnly ? "agents-empty-filter" : "agents-blocked-details")
        }
        try skipIfRecorded()
    }

    /// Why a jump to an agent failed, at the sidebar's default width: a pane that closed, and a
    /// dropped connection with its way back.
    func testAgentNavigationNotice() throws {
        let notices = VStack(spacing: 0) {
            AgentNavigationNoticeView(message: "The pane for codex is no longer available.", disconnected: false,
                                      showConnections: {}, dismiss: {})
            Divider()
            AgentNavigationNoticeView(message: "Disconnected. Reconnect to return to codex.", disconnected: true,
                                      showConnections: {}, dismiss: {})
            Spacer(minLength: 0)
        }
        .background(Self.theme.sidebarBackground)
        try assertSnapshot(render(notices, size: NSSize(width: 206, height: 140)), named: "agents-navigation-notice")
        try skipIfRecorded()
    }

    func testMainWindow() throws {
        try skipWithoutTerminalFont()
        try assertSnapshot(renderMainWindow(), named: "main-window")
        try skipIfRecorded()
    }

    /// The same window with two files open and a changed Swift file active in the editor.
    func testMainWindowEditing() throws {
        try skipWithoutTerminalFont()
        let bitmap = try renderMainWindow(documents: { location in
            let documents = WorkspaceDocumentStore()
            documents.open(.file, path: "README.md", at: location)
            documents.open(.file, path: "Sources/App/Greeting.swift", at: location)
            return documents
        }, ready: { [unowned self] in highlightedEditor() != nil })
        try assertSnapshot(bitmap, named: "main-window-editor")
        try skipIfRecorded()
    }

    /// The editing window at the narrowest width ContentView allows, with both sidebars open.
    func testMainWindowAtMinimumWidth() throws {
        try skipWithoutTerminalFont()
        let bitmap = try renderMainWindow(size: NSSize(width: 850, height: 480), documents: { location in
            let documents = WorkspaceDocumentStore()
            documents.open(.file, path: "README.md", at: location)
            documents.open(.file, path: "Sources/App/Greeting.swift", at: location)
            return documents
        }, ready: { [unowned self] in highlightedEditor() != nil })
        try assertSnapshot(bitmap, named: "main-window-narrow")
        try skipIfRecorded()
    }
}
