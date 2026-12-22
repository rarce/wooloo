import SwiftUI

@main
struct WoolooApp: App {
    @NSApplicationDelegateAdaptor(WoolooAppDelegate.self) private var appDelegate
    /// Unit tests run inside the app; they must not connect to a Herdr session.
    nonisolated static let isHostingTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init() {
        // Writing to a pipe or socket whose reader is gone must fail with EPIPE, which every
        // writer handles, never end the app. Sockets also set SO_NOSIGPIPE, but a write that
        // races a closing connection (a slow SSH bridge being replaced, a core that exits)
        // can reach a descriptor without it. Process resets SIGPIPE in its children, so the
        // shells, Git and SSH commands wooloo starts still stop on a closed pipe as usual.
        signal(SIGPIPE, SIG_IGN)
        Launch551.begin()
        // Opens the metrics file at launch, so a run that never shows a surface still records its start.
        _ = TerminalPipelineMetrics.shared
        TerminalTypingProbe.start()
    }

    var body: some Scene {
        WindowGroup {
            if Self.isHostingTests {
                Text("Running tests").onAppear { Launch551.say("the window's text appears") }
            } else {
                ContentView()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .commands { WoolooCommands() }
    }
}

/// Throwaway (#551): when the app starts, shows its first window, and keeps the main run loop busy.
enum Launch551 {
    nonisolated(unsafe) static var woke = Date()
    nonisolated(unsafe) static var observers: [Any] = []

    static func say(_ text: String) {
        let line = "\(Date().timeIntervalSince1970) [\(getpid())] app \(text)\n"
        let file = open("/private/tmp/wooloo-probe.log", O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard file >= 0 else { return }
        _ = line.withCString { write(file, $0, strlen($0)) }
        close(file)
    }

    @MainActor static func begin() {
        say("starts, arguments: \(CommandLine.arguments)")
        say("variables: \(ProcessInfo.processInfo.environment.keys.filter { $0.hasPrefix("XC") || $0.hasPrefix("WOOLOO") || $0.hasPrefix("DYLD") }.sorted())")
        let center = NotificationCenter.default
        for (name, text) in [(NSApplication.didFinishLaunchingNotification, "did finish launching"), (NSApplication.didBecomeActiveNotification, "becomes active"),
                             (NSWindow.didBecomeKeyNotification, "a window is key"), (NSWindow.didChangeOcclusionStateNotification, "a window is shown or covered")] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { _ in say(text) })
        }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, activity in
            let now = Date()
            if activity == .afterWaiting { woke = now; return }
            let busy = now.timeIntervalSince(woke)
            if busy > 0.3 { say("main run loop was busy for \(Int(busy * 1000)) ms") }
            woke = now
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
}

struct WoolooCommandContext {
    let availability: WoolooCommandAvailability
    let showsSidebar: Bool
    let showsFilesSidebar: Bool
    let perform: (String) -> Void
}

private struct WoolooCommandsKey: FocusedValueKey {
    typealias Value = WoolooCommandContext
}

extension FocusedValues {
    var woolooCommands: WoolooCommandContext? {
        get { self[WoolooCommandsKey.self] }
        set { self[WoolooCommandsKey.self] = newValue }
    }
}

/// Menu bar commands; each item dispatches a shortcut action to the focused window. Titles,
/// shortcuts and when they apply come from `WoolooCommandItem`, shared with the command palette.
private struct WoolooCommands: Commands {
    @FocusedValue(\.woolooCommands) private var context
    /// App-wide, so the checkmark does not depend on the focused window.
    @AppStorage(EditorLineWrapping.storageKey) private var wrapsLines = false

    var body: some Commands {
        // A result builder takes at most ten children: the app's first menu groups are one `Group`.
        Group {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: .shared)
                Button("Third-Party Notices") {
                    if let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "txt") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }

            CommandGroup(replacing: .appSettings) {
                item("settings")
                item("reload_config", title: "Reload Herdr Config")
                item("switch_session")
                item("setup_herdr")
                item("remote_access")
            }

            CommandGroup(after: .newItem) {
                item("new_workspace")
                item("new_tab")
                item("new_untitled_file")
            }

            // Command-P goes to a file, as in Zed and VS Code, rather than printing.
            CommandGroup(replacing: .printItem) {
                item("quick_open")
                item("go_to_symbol")
                item("go_to_workspace_symbol")
                item(EditorCommand.goToLine.rawValue)
                item(EditorCommand.goBack.rawValue)
                item(EditorCommand.goForward.rawValue)
            }

            // Command-W closes the tab in the main panel rather than the window.
            CommandGroup(replacing: .saveItem) {
                item("close_current_tab")
                Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
            }
        }

        CommandGroup(after: .textEditing) {
            Divider()
            // The open file's Find, as in other Mac editors; the terminal's is in the Pane menu.
            Menu("Find") {
                item(EditorCommand.find.rawValue)
                item(EditorCommand.findAndReplace.rawValue)
                item(EditorCommand.findNext.rawValue)
                item(EditorCommand.findPrevious.rawValue)
            }
            item("project_search")
            item("project_replace")
            Divider()
            item(EditorCommand.undoSelection.rawValue)
            item(EditorCommand.redoSelection.rawValue)
            // A result builder takes at most ten children: the text commands are one `Group`.
            Group {
                Divider()
                item(EditorCommand.toggleLineComment.rawValue)
                item(EditorCommand.indentLines.rawValue)
                item(EditorCommand.outdentLines.rawValue)
                // The file's changes (#481): read the change the caret is in, or put its old lines back.
                Divider()
                item(EditorCommand.showChange.rawValue)
                item(EditorCommand.revertChange.rawValue)
            }
        }

        CommandGroup(after: .sidebar) {
            item("command_palette")
            Divider()
            item("toggle_sidebar", title: context?.showsSidebar == false ? "Show Sidebar" : "Hide Sidebar")
            item("toggle_files_sidebar",
                 title: context?.showsFilesSidebar == false ? "Show Files and Changes" : "Hide Files and Changes")
            item("refresh_files")
            Divider()
            toggle("toggle_wrap_lines", title: "Wrap Lines", isOn: wrapsLines)
            Group {
                item(EditorCommand.toggleOutline.rawValue)
                item(EditorCommand.toggleBlame.rawValue)
            }
            Divider()
        }

        CommandMenu("Space") {
            item("rename_workspace")
            item("close_workspace")
            Divider()
            item("move_workspace_up")
            item("move_workspace_down")
            Divider()
            item("manage_crew")
            item("crew_board")
            item("bring_crew_up")
            Divider()
            item("previous_tab")
            item("next_tab")
            item("rename_tab")
            item("close_tab")
        }

        // Every command of the review surface is listed from the start and stays unavailable until a review
        // view is shown and says it applies; the keyed ones only while its diff table has the keyboard.
        CommandMenu("Review") {
            ForEach(ReviewCommand.Group.allCases, id: \.self) { group in
                if group != .opening { Divider() }
                ForEach(ReviewCommand.commands(in: group), id: \.self) { command in
                    item(command.rawValue)
                }
            }
        }

        CommandMenu("Pane") {
            item("next_waiting_agent")
            item("next_finished_agent")
            Divider()
            item("split_vertical")
            item("split_horizontal")
            item("zoom")
            Divider()
            item("focus_pane_left")
            item("focus_pane_right")
            item("focus_pane_up")
            item("focus_pane_down")
            Divider()
            item("find_in_terminal")
            Divider()
            item("close_pane")
        }

        CommandGroup(before: .help) {
            item("help")
            item("editor_help")
            Divider()
        }
    }

    /// A setting shown with a checkmark when on, under a menu title like the sidebars' ("Toggle …"
    /// in the palette); choosing it runs the action, which turns it over.
    private func toggle(_ action: String, title: String, isOn: Bool) -> some View {
        let command = WoolooCommandItem.named(action)
        return Toggle(title, isOn: Binding(get: { isOn }, set: { _ in context?.perform(action) }))
            .keyboardShortcut(command?.shortcut)
            .disabled(context.map { command?.isAvailable($0.availability) != true } ?? true)
    }

    private func item(_ action: String, title: String? = nil) -> some View {
        let command = WoolooCommandItem.named(action)
        var shown = command?.title ?? action
        if let given = context?.availability.titles[action] { shown = given }
        if let title { shown = title }
        return Button(shown) { context?.perform(action) }
            .keyboardShortcut(command?.shortcut)
            .disabled(context.map { command?.isAvailable($0.availability) != true } ?? true)
    }
}

/// Works without a window, so it observes the updater rather than the focused window's context.
private struct CheckForUpdatesButton: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Button(WoolooCommandItem.named("check_for_updates")?.title ?? "Check for Updates…") {
            updater.checkForUpdates()
        }
        .disabled(!updater.canCheckForUpdates)
    }
}
