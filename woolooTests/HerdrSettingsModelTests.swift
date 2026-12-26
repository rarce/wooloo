import AppKit
import XCTest
@testable import wooloo

/// The settings form: what its fields write to config.toml, saving and reloading, and previews.
@MainActor
final class HerdrSettingsModelTests: XCTestCase {
    private static let initial = """
        # My Herdr config
        [terminal]
        default_shell = "/bin/zsh" # login shell

        [ui.sound]
        enabled = false
        path = "sounds/all.mp3"

        [ui.sound.agents]
        droid = "on"

        [ui.toast]
        delivery = "herdr"

        [keys]
        prefix = "ctrl+a"
        new_tab = ["prefix+c", "prefix+t"]

        [server]
        headless_cols = 100

        """

    private var config: TemporaryHerdrConfig!
    private var model: HerdrSettingsModel!
    private var played: [NSSound] = []
    private var restoreCandidates: (() -> Void)?

    override func setUp() async throws {
        config = try TemporaryHerdrConfig(Self.initial)
        model = HerdrSettingsModel(destination: HerdrSettingsDestination(socketPath: socket, session: "work"))
        model.effects.play = { [unowned self] in played.append($0) }
        model.load()
    }

    override func tearDown() async throws {
        restoreCandidates?()
        config.restore()
    }

    private var fileText: String { (try? String(contentsOfFile: config.path, encoding: .utf8)) ?? "" }

    /// Replaces Herdr with a script whose `config check` rejects configs containing "invalid".
    private func useFakeHerdr(checkSeconds: Double = 0) throws {
        let script = config.directory + "/bin/herdr"
        try FileManager.default.createDirectory(atPath: config.directory + "/bin", withIntermediateDirectories: true)
        try """
            #!/bin/sh
            [ "$1 $2" = "config check" ] || exit 2
            sleep \(checkSeconds)
            if grep -q invalid "$HERDR_CONFIG_PATH"; then
                touch '\(config.directory)/saw-invalid'
                echo "error: invalid key on line 1" >&2
                exit 1
            fi
            """.write(toFile: script, atomically: true, encoding: .utf8)
        chmod(script, 0o755)
        let saved = WorkspaceFiles.herdrCandidates
        WorkspaceFiles.herdrCandidates = [config.directory + "/missing/herdr", script]
        restoreCandidates = { WorkspaceFiles.herdrCandidates = saved }
    }

    private var socket: String { config.directory + "/herdr.sock" }

    /// Saves and waits; returns how many times the saved callback ran.
    private func save() async -> Int {
        var saved = 0
        await model.save(onSaved: { saved += 1 }).value
        return saved
    }

    // MARK: Fields

    func testLoadReadsTheFileWithoutChanges() {
        XCTAssertEqual(model.original, Self.initial)
        XCTAssertEqual(model.document.text, Self.initial)
        XCTAssertFalse(model.hasChanges)
        XCTAssertNil(model.message)
    }

    /// Fields write back what they show when a view refreshes; that must not edit the file,
    /// whether the key is set or absent and showing its default.
    func testSettingEveryFieldToItsShownValueWritesNothing() {
        let strings: [(String, String, String)] = [
            ("terminal", "default_shell", ""), ("terminal", "shell_mode", "auto"), ("terminal", "new_cwd", "follow"),
            ("keys", "prefix", "ctrl+b"), ("worktrees", "directory", "~/.herdr/worktrees"),
            ("ui.toast", "delivery", HerdrNotificationSettings.defaultDelivery.rawValue),
            ("ui.toast.herdr", "position", "bottom-right"), ("theme", "name", WoolooTheme.fallbackID),
        ]
        for (section, key, fallback) in strings {
            model.setString(model.string(section, key, default: fallback), section, key, default: fallback)
        }
        for key in ["path", "done_path", "request_path"] {
            model.setOptionalString(model.string("ui.sound", key, default: ""), "ui.sound", key)
        }
        for (section, key) in [("theme", "light_name"), ("theme", "dark_name")] {
            model.setOptionalString(model.string(section, key, default: ""), section, key)
        }
        for (section, key, fallback) in [("ui.sound", "enabled", true), ("theme", "auto_switch", false)] {
            model.setBool(model.bool(section, key, default: fallback), section, key, default: fallback)
        }
        for (section, key, fallback) in [("ui.toast", "delay_seconds", 1), ("server", "headless_cols", 120),
                                         ("server", "headless_rows", 40)] {
            model.setInteger(model.integer(section, key, default: fallback), section, key, default: fallback)
        }
        for agent in HerdrNotificationSettings.knownAgents {
            model.setAgentSound(model.agentSound(agent), agent)
        }
        for definition in HerdrShortcutDefinition.supported {
            model.setShortcutBindings(model.shortcutBindings(definition), definition)
        }
        XCTAssertEqual(model.document.text, Self.initial)
        XCTAssertFalse(model.hasChanges)
    }

    func testStringsAreWrittenKeepingComments() {
        XCTAssertEqual(model.string("terminal", "default_shell", default: ""), "/bin/zsh")
        model.setString("fish", "terminal", "default_shell", default: "")
        XCTAssertTrue(model.document.text.contains("default_shell = \"fish\" # login shell\n"))
        model.setString("login", "terminal", "shell_mode", default: "auto")
        XCTAssertEqual(model.string("terminal", "shell_mode", default: "auto"), "login")
        XCTAssertTrue(model.document.text.hasPrefix("# My Herdr config\n"))
        XCTAssertTrue(model.hasChanges)
    }

    /// Writing the default of an absent key is no change, but a different value then back is kept.
    func testStringEqualToAnAbsentDefaultIsNotWritten() {
        model.setString("follow", "terminal", "new_cwd", default: "follow")
        XCTAssertFalse(model.hasChanges)
        model.setString("home", "terminal", "new_cwd", default: "follow")
        model.setString("follow", "terminal", "new_cwd", default: "follow")
        XCTAssertTrue(model.document.text.contains("new_cwd = \"follow\""))
    }

    /// An emptied optional field removes its key, so Herdr uses its own default.
    func testEmptyOptionalStringRemovesTheKey() {
        model.setOptionalString("sounds/done.mp3", "ui.sound", "done_path")
        XCTAssertTrue(model.document.text.contains("done_path = \"sounds/done.mp3\""))
        model.setOptionalString("", "ui.sound", "path")
        model.setOptionalString("", "ui.sound", "done_path")
        XCTAssertFalse(model.document.text.contains("path ="))
        XCTAssertEqual(model.string("ui.sound", "path", default: ""), "")
        XCTAssertTrue(model.document.text.contains("[ui.sound]\nenabled = false\n"))

        model.setOptionalString("", "theme", "light_name")
        XCTAssertFalse(model.document.text.contains("[theme]"), "Removing an absent key adds nothing")
    }

    func testIntegersAreWrittenUnlessUnchanged() {
        XCTAssertEqual(model.integer("server", "headless_cols", default: 120), 100)
        model.setInteger(120, "server", "headless_cols", default: 120)
        XCTAssertTrue(model.document.text.contains("headless_cols = 120\n"))
        model.setInteger(40, "server", "headless_rows", default: 40)
        XCTAssertFalse(model.document.text.contains("headless_rows"))
        model.setInteger(50, "server", "headless_rows", default: 40)
        XCTAssertTrue(model.document.text.contains("headless_rows = 50"))
        model.setInteger(3, "ui.toast", "delay_seconds", default: 1)
        XCTAssertEqual(model.integer("ui.toast", "delay_seconds", default: 1), 3)
    }

    /// Booleans are compared with what is shown: the file's value, or the default when absent.
    func testBoolsAreWrittenAgainstTheirDefault() {
        XCTAssertFalse(model.bool("ui.sound", "enabled", default: true))
        model.setBool(false, "ui.sound", "enabled", default: true)
        XCTAssertFalse(model.hasChanges)
        model.setBool(true, "ui.sound", "enabled", default: true)
        XCTAssertTrue(model.document.text.contains("enabled = true"), "Back to the default is written, not removed")

        model.setBool(false, "theme", "auto_switch", default: false)
        XCTAssertFalse(model.document.text.contains("auto_switch"))
        model.setBool(true, "theme", "auto_switch", default: false)
        XCTAssertTrue(model.document.text.hasSuffix("[theme]\nauto_switch = true\n"))
    }

    /// "Default" removes a per-agent override; "on" and "off" are written.
    func testAgentSoundDefaultRemovesTheOverride() {
        XCTAssertEqual(model.agentSound("droid"), "on")
        XCTAssertEqual(model.agentSound("claude"), "default")
        model.setAgentSound("off", "claude")
        XCTAssertEqual(model.agentSound("claude"), "off")
        model.setAgentSound("default", "droid")
        XCTAssertFalse(model.document.text.contains("droid"))
        XCTAssertTrue(model.document.text.contains("claude = \"off\"\n"))
        XCTAssertEqual(HerdrConfigDocument(text: model.document.text).string(section: "ui.sound.agents", key: "claude", default: ""), "off")
    }

    func testShortcutBindingsAreSplitOnCommas() throws {
        let newTab = try XCTUnwrap(HerdrShortcutDefinition.supported.first { $0.key == "new_tab" })
        let help = try XCTUnwrap(HerdrShortcutDefinition.supported.first { $0.key == "help" })
        XCTAssertEqual(model.shortcutBindings(newTab), "prefix+c, prefix+t")
        XCTAssertEqual(model.shortcutBindings(help), "prefix+?")
        model.setShortcutBindings("prefix+c", newTab)
        XCTAssertTrue(model.document.text.contains("new_tab = \"prefix+c\"\n"))
        model.setShortcutBindings(" prefix+h ,ctrl+h", help)
        XCTAssertTrue(model.document.text.contains("help = [\"prefix+h\",\"ctrl+h\"]"))
        XCTAssertEqual(model.shortcutBindings(help), "prefix+h, ctrl+h")
    }

    func testLoadDiscardsEditsAndReportsReadErrors() throws {
        model.setString("fish", "terminal", "default_shell", default: "")
        model.message = "old"
        model.load()
        XCTAssertFalse(model.hasChanges)
        XCTAssertNil(model.message)

        try FileManager.default.removeItem(atPath: config.path)
        try FileManager.default.createDirectory(atPath: config.path, withIntermediateDirectories: true)
        model.load()
        XCTAssertNotNil(model.message, "A config.toml that cannot be read is reported")
        XCTAssertEqual(model.original, Self.initial, "The last loaded file is kept")
    }

    // MARK: Saving

    func testSaveWritesReloadsAndReportsSuccess() async throws {
        try useFakeHerdr()
        let server = try FakeHerdrServer(path: socket) { method, _ in
            method == "server.reload_config" ? ["result": ["status": "applied"]] : ["error": ["message": "unexpected"]]
        }
        defer { server.stop() }
        model.setInteger(80, "server", "headless_rows", default: 40)
        let edited = model.document.text

        var saved = 0
        let task = model.save(onSaved: { saved += 1 })
        XCTAssertTrue(model.isSaving)
        XCTAssertEqual(model.message, "Validating with Herdr…")
        XCTAssertFalse(model.messageIsSuccess)
        await task.value

        XCTAssertEqual(saved, 1)
        XCTAssertFalse(model.isSaving)
        XCTAssertEqual(model.message, "Saved and reloaded the selected Herdr session.")
        XCTAssertTrue(model.messageIsSuccess)
        XCTAssertEqual(model.original, edited)
        XCTAssertFalse(model.hasChanges)
        XCTAssertEqual(fileText, edited)
        XCTAssertEqual(server.requests.map(\.method), ["server.reload_config"])
    }

    /// A session that cannot reload does not undo the save; it is still reported as saved.
    func testSaveWithoutASessionReportsTheReloadFailure() async throws {
        try useFakeHerdr()
        model.setBool(true, "ui.sound", "enabled", default: true)
        let edited = model.document.text

        let saved = await save()
        XCTAssertEqual(saved, 1)
        XCTAssertTrue(model.message?.hasPrefix("Saved config.toml, but work could not reload: ") == true,
                      model.message ?? "")
        XCTAssertFalse(model.messageIsSuccess)
        XCTAssertTrue(model.canRetryReload)
        XCTAssertEqual(fileText, edited)
        XCTAssertFalse(model.hasChanges)
    }

    func testSaveRefusesAFileChangedOnDisk() async throws {
        try useFakeHerdr()
        try config.write("[ui.sound]\nenabled = true\n")
        model.setInteger(80, "server", "headless_rows", default: 40)

        let saved = await save()
        XCTAssertEqual(saved, 0)
        XCTAssertFalse(model.isSaving)
        XCTAssertEqual(model.message, HerdrConfigError.changedOnDisk.localizedDescription)
        XCTAssertFalse(model.messageIsSuccess)
        XCTAssertEqual(fileText, "[ui.sound]\nenabled = true\n", "The other change is kept")
        XCTAssertEqual(model.original, Self.initial)
        XCTAssertTrue(model.hasChanges, "The edits stay to copy or discard")
    }

    func testSaveRefusesAConfigHerdrRejects() async throws {
        try useFakeHerdr()
        model.setString("invalid", "terminal", "shell_mode", default: "auto")

        let saved = await save()
        XCTAssertEqual(saved, 0)
        XCTAssertEqual(model.message, "error: invalid key on line 1")
        XCTAssertEqual(fileText, Self.initial)
        XCTAssertTrue(model.hasChanges)
    }

    func testSaveWithoutHerdrCannotValidate() async throws {
        try useFakeHerdr()
        WorkspaceFiles.herdrCandidates = [config.directory + "/missing/herdr"]
        model.setInteger(80, "server", "headless_rows", default: 40)

        let saved = await save()
        XCTAssertEqual(saved, 0)
        XCTAssertEqual(model.message, HerdrConfigError.herdrUnavailable.localizedDescription)
        XCTAssertEqual(fileText, Self.initial)
    }

    func testLocalSaveUpdatesThemeAndShortcutStoresInEveryWindowWithoutReloadingServer() async throws {
        try useFakeHerdr()
        let server = try FakeHerdrServer(path: socket) { _, _ in ["result": ["status": "applied"]] }
        defer { server.stop() }
        let firstTheme = ThemeStore()
        let secondTheme = ThemeStore()
        let firstKeys = HerdrShortcutStore()
        let secondKeys = HerdrShortcutStore()
        model.setString("rose-pine", "theme", "name", default: WoolooTheme.fallbackID)
        model.setString("ctrl+z", "keys", "prefix", default: HerdrShortcutMap.defaultPrefix)
        await model.save(reload: false).value
        XCTAssertEqual(firstTheme.theme.id, "rose-pine")
        XCTAssertEqual(secondTheme.theme.id, "rose-pine")
        XCTAssertEqual(firstKeys.map.prefixLabel, "ctrl+z")
        XCTAssertEqual(secondKeys.map.prefixLabel, "ctrl+z")
        XCTAssertEqual(model.outcome, .saved)
        XCTAssertEqual(server.requests.count, 0)
    }

    /// From a herdr-core window the Herdr pages edit Herdr TUI's file, with no session to reload: a save is complete once
    /// written, so closing Settings with it does not stop at a failed reload (#585).
    func testSavingFromAHerdrCoreWindowReloadsNothingAndIsComplete() async throws {
        try useFakeHerdr()
        let scope = HerdrSettingsScope(isCoreSession: true, session: "default")
        XCTAssertFalse(scope.reloads)
        let core = HerdrSettingsModel(destination: HerdrSettingsDestination(socketPath: "", session: "default"))
        core.load()
        core.setString("login", "terminal", "shell_mode", default: "auto")
        await core.save(reload: scope.reloads).value
        XCTAssertEqual(core.outcome, .saved)
        XCTAssertTrue(core.savedAndApplied)
        XCTAssertTrue(core.messageIsSuccess)
        XCTAssertFalse(core.canRetryReload)
        XCTAssertEqual(core.message, "Saved config.toml.")
    }

    func testTheHerdrPagesSayWhatTheyEditAndWhenItApplies() {
        let tui = HerdrSettingsScope(host: nil, session: "work")
        XCTAssertEqual(tui.group, "Herdr session · this Mac")
        XCTAssertEqual(tui.header(wholeFile: false), "Herdr on this Mac · session work · Save & Reload to apply")
        XCTAssertEqual(HerdrSettingsScope(host: "Dev", session: "work").group, "Herdr · Dev")

        let core = HerdrSettingsScope(isCoreSession: true, session: "work")
        XCTAssertEqual(core.group, "Herdr TUI · this Mac")
        XCTAssertEqual(core.saveTitle, "Save")
        for whole in [false, true] {
            let text = ([core.header(wholeFile: whole)] + core.explanation(wholeFile: whole)).joined(separator: " ")
            XCTAssertFalse(text.contains("session work") || text.contains("Save & Reload"), text)
            XCTAssertTrue(text.contains("not used by herdr-core"), text)
        }
        // Only the whole file has settings that wooloo itself applies.
        XCTAssertFalse(core.explanation(wholeFile: false).contains { $0.contains("wooloo reads") })
        XCTAssertTrue(core.explanation(wholeFile: true).contains { $0.contains("wooloo reads") })
    }

    /// With no Herdr TUI on this Mac the file is wooloo's own: nothing may say that a Herdr reads it or applies it (#585).
    func testTheHerdrPagesSayWhenTheFileIsWooloosOwn() throws {
        let candidates = WorkspaceFiles.herdrCandidates
        let keys = ["HERDR_CONFIG_PATH", "XDG_CONFIG_HOME", "WOOLOO_RUNTIME_ROOT"]
        let environment = keys.map { ProcessInfo.processInfo.environment[$0] }
        defer {
            WorkspaceFiles.herdrCandidates = candidates
            for (key, value) in zip(keys, environment) {
                if let value { setenv(key, value, 1) } else { unsetenv(key) }
            }
        }
        // Nothing is written: the folder does not exist.
        let root = "/private/tmp/wooloo-tests/" + UUID().uuidString
        unsetenv("HERDR_CONFIG_PATH")
        setenv("XDG_CONFIG_HOME", root + "/config", 1)
        setenv("WOOLOO_RUNTIME_ROOT", root + "/support", 1)
        WorkspaceFiles.herdrCandidates = [root + "/herdr"]
        let own = HerdrSettingsDestination(socketPath: "", session: "work")
        for core in [false, true] {
            let scope = HerdrSettingsScope(own, isCoreSession: core)
            XCTAssertTrue(scope.isWoolooFile)
            XCTAssertFalse(scope.reloads)
            XCTAssertEqual(scope.group, "wooloo’s file · this Mac")
            XCTAssertEqual(scope.header(wholeFile: false), "wooloo’s own file on this Mac · no effect without Herdr TUI")
            XCTAssertEqual(scope.header(wholeFile: true), "wooloo’s own file on this Mac · wooloo applies its part on Save")
            for whole in [false, true] {
                let text = scope.explanation(wholeFile: whole).joined(separator: " ")
                XCTAssertTrue(text.contains("No Herdr reads it"), text)
                XCTAssertFalse(text.contains("Herdr TUI reads") || text.contains("reloads"), text)
            }
        }
        XCTAssertFalse(HerdrSettingsScope.localExplanation(at: own.localURL).contains("Herdr configuration"))

        // A machine's file is Herdr's, whatever this Mac has.
        let machine = HerdrMachineProfile(id: "dev", label: "Dev", target: "dev", session: "work", enabled: true)
        XCTAssertEqual(HerdrSettingsScope(HerdrSettingsDestination(machine: machine, session: "work"), isCoreSession: false),
                       HerdrSettingsScope(host: "Dev", session: "work"))
        // So is this Mac's once a Herdr TUI is installed.
        WorkspaceFiles.herdrCandidates = ["/bin/sh"]
        let herdr = HerdrSettingsDestination(socketPath: "", session: "work")
        XCTAssertEqual(HerdrSettingsScope(herdr, isCoreSession: true), HerdrSettingsScope(isCoreSession: true, session: "work"))
        XCTAssertTrue(HerdrSettingsScope.localExplanation(at: herdr.localURL).contains("Herdr configuration"))
    }

    // MARK: Saving as changes are made

    private func autosaving() -> HerdrSettingsModel {
        let local = HerdrSettingsModel(destination: HerdrSettingsDestination(session: "work"), appliesOnChange: true)
        local.load()
        return local
    }

    func testThisMacChangesSaveAsTheyAreMadeAndHostChangesWait() async throws {
        try useFakeHerdr()
        let local = autosaving()
        var saved = 0
        local.effects.saved = { saved += 1 }
        local.setBool(true, "ui.sound", "enabled", default: true)
        local.commit()
        XCTAssertTrue(local.canEditConfig, "Fields stay editable while a change saves")
        await local.flush()
        XCTAssertEqual(saved, 1)
        XCTAssertTrue(fileText.contains("enabled = true"))
        XCTAssertFalse(local.hasChanges)
        XCTAssertNil(local.message)

        let written = fileText
        model.setInteger(80, "server", "headless_rows", default: 40)
        model.commit()
        XCTAssertFalse(model.isSaving)
        XCTAssertEqual(model.footerState, .unsaved)
        XCTAssertEqual(fileText, written)
    }

    func testARefusedValueStaysInItsFieldWithoutBlockingOtherChanges() async throws {
        try useFakeHerdr()
        let local = autosaving()
        local.setString("invalid", "ui.toast", "delivery", default: "system")
        local.commit()
        await local.flush()
        XCTAssertEqual(local.string("ui.toast", "delivery", default: ""), "invalid")
        XCTAssertEqual(local.rejection(at: ["ui.toast.delivery"])?.issue.summary, "error: invalid key on line 1")
        XCTAssertEqual(fileText, Self.initial)

        local.setBool(true, "ui.sound", "enabled", default: true)
        local.commit()
        await local.flush()
        XCTAssertTrue(fileText.contains("enabled = true"))
        XCTAssertTrue(fileText.contains("delivery = \"herdr\""), "The refused value is not written")
        XCTAssertTrue(local.hasChanges)
        XCTAssertNotNil(local.rejection(at: ["ui.toast.delivery"]))

        local.setString("off", "ui.toast", "delivery", default: "system")
        XCTAssertTrue(local.rejections.isEmpty, "Changing the field clears its error")
        local.commit()
        await local.flush()
        XCTAssertTrue(fileText.contains("delivery = \"off\""))
        XCTAssertFalse(local.hasChanges)
    }

    func testAValueCorrectedWhileItSavesIsSaved() async throws {
        try useFakeHerdr()
        let local = autosaving()
        local.setString("invalid", "ui.toast", "delivery", default: "system")
        local.commit()
        XCTAssertTrue(local.isSaving)
        local.setString("off", "ui.toast", "delivery", default: "system")
        local.commit()
        await local.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: config.directory + "/saw-invalid"),
                      "The first value was being checked")
        XCTAssertTrue(fileText.contains("delivery = \"off\""))
        XCTAssertTrue(local.rejections.isEmpty)
    }

    func testAControlWrittenAsAnInlineTableIsLeftToAdvancedTOML() async throws {
        try useFakeHerdr()
        let text = "[ui]\nsound = { enabled = false }\n"
        try config.write(text)
        let local = autosaving()
        local.setBool(true, "ui.sound", "enabled", default: true)
        local.commit()
        await local.flush()
        XCTAssertFalse(local.bool("ui.sound", "enabled", default: true))
        XCTAssertFalse(local.hasChanges)
        XCTAssertEqual(fileText, text)
        let rejection = try XCTUnwrap(local.rejection(at: ["ui.sound.enabled"]))
        XCTAssertTrue(rejection.issue.isUneditable)
        XCTAssertTrue(rejection.issue.summary.contains("Advanced TOML"), rejection.issue.summary)
        XCTAssertEqual(rejection.issue.line, 2)
    }

    func testReapplyingIsRefusedWhenTheKeyCanNoLongerBeEdited() {
        model.setBool(true, "ui.sound", "enabled", default: false)
        XCTAssertEqual(model.replayBlocker(onto: "[ui]\nsound = { enabled = false }\n"),
                       .uneditableKey("ui.sound.enabled"))
    }

    // MARK: Symlinked config

    func testSavingKeepsASymlinkedConfigALink() throws {
        try useFakeHerdr()
        let files = FileManager.default
        let dotfiles = config.directory + "/dotfiles"
        let target = dotfiles + "/herdr.toml"
        try files.createDirectory(atPath: dotfiles, withIntermediateDirectories: true)
        try Self.initial.write(toFile: target, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target)
        try files.removeItem(atPath: config.path)
        try files.createSymbolicLink(atPath: config.path, withDestinationPath: "dotfiles/herdr.toml")
        let url = URL(fileURLWithPath: config.path)

        try HerdrConfigFile.save("[ui]\n", original: Self.initial, at: url)
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: config.path), "dotfiles/herdr.toml")
        XCTAssertEqual(try String(contentsOfFile: target, encoding: .utf8), "[ui]\n")
        XCTAssertEqual(try files.attributesOfItem(atPath: target)[.posixPermissions] as? Int, 0o640)

        try "[theme]\n".write(toFile: target, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try HerdrConfigFile.save("[keys]\n", original: "[ui]\n", at: url))
        XCTAssertEqual(try String(contentsOfFile: target, encoding: .utf8), "[theme]\n")

        try files.removeItem(atPath: target)
        XCTAssertThrowsError(try HerdrConfigFile.save("[keys]\n", original: "", at: url))
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: config.path), "dotfiles/herdr.toml")
        XCTAssertFalse(files.fileExists(atPath: target))
    }

    // MARK: The field being typed in

    func testAnotherControlsCommitLeavesTheFieldBeingTypedIn() async throws {
        try useFakeHerdr()
        let local = autosaving()
        local.editingPath = "ui.sound.path"
        local.setOptionalString("sounds/d", "ui.sound", "path")
        local.setBool(true, "ui.sound", "enabled", default: true)
        local.commit()
        await local.flush()
        XCTAssertTrue(fileText.contains("enabled = true"))
        XCTAssertTrue(fileText.contains("sounds/all.mp3"), "The half-typed path is not written")
        XCTAssertEqual(local.string("ui.sound", "path", default: ""), "sounds/d")

        local.editingPath = nil
        local.commit()
        await local.flush()
        XCTAssertTrue(fileText.contains("path = \"sounds/d\""))
    }

    func testReturnSavesTheFieldButNotWhatIsTypedAfterIt() async throws {
        try useFakeHerdr()
        let local = autosaving()
        local.editingPath = "ui.sound.path"
        local.setOptionalString("sounds/a.mp3", "ui.sound", "path")
        local.submit("ui.sound.path")
        await local.flush()
        XCTAssertTrue(fileText.contains("path = \"sounds/a.mp3\""))

        local.setOptionalString("sounds/b", "ui.sound", "path")
        local.commit()
        await local.flush()
        XCTAssertTrue(fileText.contains("path = \"sounds/a.mp3\""))
    }

    // MARK: Reloading after a change saved as it was made

    func testASavedChangeOnThisMacOffersToReloadHerdr() async throws {
        try useFakeHerdr()
        let server = try FakeHerdrServer(path: socket) { _, _ in
            ["result": ["status": "failed", "diagnostics": ["rejected"]]]
        }
        defer { server.stop() }
        let local = HerdrSettingsModel(destination: HerdrSettingsDestination(socketPath: socket, session: "work"),
                                       appliesOnChange: true)
        local.load()
        XCTAssertFalse(local.awaitsReload)
        XCTAssertFalse(local.canRetryReload)

        local.setBool(true, "ui.sound", "enabled", default: true)
        await local.flush()
        XCTAssertTrue(local.awaitsReload)
        XCTAssertTrue(local.canRetryReload)
        XCTAssertNil(local.message)
        XCTAssertEqual(server.requests.count, 0, "Saving alone never reloads")

        await local.retryReload().value
        XCTAssertFalse(local.awaitsReload)
        XCTAssertEqual(local.outcome, .reloadFailed)
        XCTAssertTrue(local.canRetryReload)
        XCTAssertFalse(local.messageIsSuccess)

        server.setResponder { _, _ in ["result": ["status": "applied"]] }
        await local.retryReload().value
        XCTAssertEqual(local.outcome, .reloaded)
        XCTAssertEqual(local.message, "Saved and reloaded the selected Herdr session.")
        XCTAssertTrue(local.messageIsSuccess)
        XCTAssertFalse(local.canRetryReload)

        local.setBool(false, "ui.sound", "enabled", default: true)
        await local.flush()
        XCTAssertTrue(local.awaitsReload)
        local.noteReloaded()
        XCTAssertFalse(local.canRetryReload, "Another page's save reloaded Herdr")
    }

    func testAChangeMadeWhileHerdrReloadsIsSavedAfterwards() async throws {
        try useFakeHerdr()
        let server = try FakeHerdrServer(path: socket) { _, _ in ["result": ["status": "applied"]] }
        defer { server.stop() }
        let local = HerdrSettingsModel(destination: HerdrSettingsDestination(socketPath: socket, session: "work"),
                                       appliesOnChange: true)
        local.load()
        local.setBool(true, "ui.sound", "enabled", default: true)
        await local.flush()

        let reload = local.retryReload()
        local.setBool(false, "ui.sound", "enabled", default: true)
        local.commit()
        await reload.value
        XCTAssertNotEqual(local.lastSave, reload, "The change made meanwhile saves next")
        await local.flush()
        XCTAssertTrue(fileText.contains("enabled = false"))
        XCTAssertTrue(local.awaitsReload)
    }

    func testWithoutASessionThereIsNothingToReload() async throws {
        try useFakeHerdr()
        let local = autosaving()
        local.setBool(true, "ui.sound", "enabled", default: true)
        await local.flush()
        XCTAssertFalse(local.awaitsReload)
        XCTAssertFalse(local.canRetryReload)
    }

    // MARK: Controls

    func testNumberSettingsAcceptOnlyTheirRange() {
        let delay = HerdrNumberSetting.toastDelay
        XCTAssertEqual(delay.path, "ui.toast.delay_seconds")
        XCTAssertEqual(delay.requirement, "Enter a whole number from 0 to 3600.")
        XCTAssertEqual(delay.value(of: "0"), 0)
        XCTAssertEqual(delay.value(of: " 3600 "), 3600)
        for text in ["", "-1", "3601", "1.5", "ten"] { XCTAssertNil(delay.value(of: text), text) }
        let columns = HerdrNumberSetting.headlessColumns
        XCTAssertNil(columns.value(of: "0"))
        XCTAssertEqual(columns.value(of: "65535"), 65535)
        XCTAssertNil(columns.value(of: "65536"))
        XCTAssertEqual(delay.stepped(3600, by: 1), 3600)
        XCTAssertEqual(delay.stepped(0, by: -1), 0)
        XCTAssertEqual(columns.stepped(120, by: 1), 121)
        XCTAssertEqual(columns.stepped(0, by: -1), 1, "A value outside the range steps to its nearest end")
        XCTAssertEqual(columns.stepped(70000, by: 1), 65535)
    }

    /// The ranges, and the keys the recorder writes, are what the bundled Herdr accepts.
    func testBundledHerdrAcceptsTheRangesAndRecordedKeys() throws {
        let executable = HerdrRuntimePaths.bundledExecutable.path
        let candidates = WorkspaceFiles.herdrCandidates
        WorkspaceFiles.herdrCandidates = [executable]
        restoreCandidates = { WorkspaceFiles.herdrCandidates = candidates }
        let url = URL(fileURLWithPath: config.path)
        let save = { (text: String) in
            try HerdrConfigFile.save(text, original: try HerdrConfigFile.read(at: url), at: url)
        }
        for setting in [HerdrNumberSetting.headlessColumns, .headlessRows, .toastDelay] {
            let range = setting.range
            for value in [range.lowerBound - 1, range.lowerBound, range.upperBound, range.upperBound + 1] {
                let text = "[\(setting.section)]\n\(setting.key) = \(value)\n"
                if range.contains(value) { XCTAssertNoThrow(try save(text), text) }
                else { XCTAssertThrowsError(try save(text), text) }
            }
        }
        for keys in ["prefix+?", "ctrl+?", "prefix+shift+n", "prefix+shift+space", "prefix+backspace",
                     "prefix+minus", "prefix+quote", "cmd+ctrl+alt+shift+left"] {
            XCTAssertNoThrow(try save("[keys]\nzoom = \"\(keys)\"\n"), keys)
        }
        XCTAssertNoThrow(try save("[keys]\nswitch_tab = \"cmd+ctrl+1..9\"\n"))
    }

    func testResetRemovesTheKeySoItsDefaultApplies() throws {
        let newTab = try XCTUnwrap(HerdrShortcutDefinition.supported.first { $0.key == "new_tab" })
        XCTAssertEqual(model.shortcutBindings(newTab), "prefix+c, prefix+t")
        model.reset("keys", "new_tab")
        XCTAssertEqual(model.shortcutBindings(newTab), "prefix+c")
        XCTAssertFalse(model.document.text.contains("new_tab"))
        XCTAssertTrue(model.document.text.contains("prefix = \"ctrl+a\""))
        let edited = model.document.text
        model.reset("keys", "zoom")
        XCTAssertEqual(model.document.text, edited, "Nothing to remove")
    }

    func testShortcutProblemsCountThisAppsOwnShortcut() {
        XCTAssertEqual(model.shortcutProblems(previousContext: "prefix+backspace"), [:])
        let problems = model.shortcutProblems(previousContext: "prefix+t")
        XCTAssertEqual(problems["new_tab"], "Same keys as Back to Previous Context.")
        XCTAssertEqual(problems["previous_context"], "Same keys as New Tab.")
    }

    func testTheShortcutTableListsEveryActionOnceAndSearches() throws {
        let listed = HerdrShortcutGroup.allCases.flatMap { $0.definitions.map(\.key) }
        XCTAssertEqual(listed.sorted(),
                       (HerdrShortcutDefinition.supported + [.previousContext]).map(\.key).sorted())
        let zoom = try XCTUnwrap(HerdrShortcutDefinition.supported.first { $0.key == "zoom" })
        let matches = { (query: String) in
            HerdrShortcutGroup.matches(query, zoom, bindings: "prefix+z", prefix: "cmd+ctrl+b")
        }
        for query in ["", " pane ", "ZOOM", "prefix+z", "⌃⌘B Z"] { XCTAssertTrue(matches(query), query) }
        XCTAssertFalse(matches("split"))
    }

    func testNewPaneDirectoryIsAWordOrAFolder() {
        XCTAssertEqual(HerdrNewPaneDirectory("follow"), .follow)
        XCTAssertEqual(HerdrNewPaneDirectory("home"), .home)
        XCTAssertEqual(HerdrNewPaneDirectory("current"), .current)
        for path in ["folder", "~/Projects", ""] { XCTAssertEqual(HerdrNewPaneDirectory(path), .folder, path) }
    }

    func testAFolderNamedLikeAHerdrWordIsWrittenAsAPath() {
        for word in ["follow", "home", "current"] {
            XCTAssertEqual(HerdrNewPaneDirectory.value(forFolder: word), "./" + word)
        }
        for path in ["folder", "~/Projects", "./home", "home/code"] {
            XCTAssertEqual(HerdrNewPaneDirectory.value(forFolder: path), path)
        }
        XCTAssertEqual(HerdrNewPaneDirectory.value(forFolder: ""), "follow")
    }

    func testFollowingMacOSMarksTheThemeOfEachAppearance() {
        let followed = { (dark: Bool, name: String, light: String, darkName: String) in
            ThemeSettingsView.followedID(dark: dark, name: name, lightName: light, darkName: darkName)
        }
        XCTAssertEqual(followed(true, "rose-pine", "", ""), "rose-pine")
        XCTAssertEqual(followed(false, "rose-pine", "", ""), "rose-pine-dawn")
        XCTAssertEqual(followed(true, "rose-pine", "catppuccin-latte", "catppuccin"), "catppuccin")
        XCTAssertEqual(followed(false, "rose-pine", "catppuccin-latte", "catppuccin"), "catppuccin-latte")
    }

    func testAnAppearanceFollowingMacOSNamesTheThemeItResolvesTo() {
        func label(_ dark: Bool, _ name: String, _ light: String = "", _ darkName: String = "") -> String {
            ThemeSettingsView.automaticLabel(dark: dark, name: name, lightName: light, darkName: darkName)
        }
        let rosePine = WoolooTheme.named("rose-pine")!.name
        let dawn = WoolooTheme.named("rose-pine-dawn")!.name
        XCTAssertEqual(label(true, "rose-pine"), "Automatic (\(rosePine))")
        XCTAssertEqual(label(false, "rose-pine"), "Automatic (\(dawn))", "its light sibling")
        XCTAssertEqual(label(false, "rose-pine", "catppuccin-latte"), "Automatic (\(WoolooTheme.named("catppuccin-latte")!.name))")
    }

    func testAChosenSoundIsWrittenRelativeToConfigTomlWhenInsideItsFolder() {
        let configPath = "/Users/me/.config/herdr/config.toml"
        XCTAssertEqual(HerdrChosenPath.sound("/Users/me/.config/herdr/sounds/done.mp3", configPath: configPath),
                       "sounds/done.mp3")
        XCTAssertEqual(HerdrChosenPath.sound("/Users/me/.config/herdr/done.mp3", configPath: configPath), "done.mp3")
        XCTAssertEqual(HerdrChosenPath.sound("/Users/me/Music/done.mp3", configPath: configPath), "/Users/me/Music/done.mp3",
                       "outside the folder stays absolute")
        XCTAssertEqual(HerdrChosenPath.sound("/Users/me/.config/herdr-other/a.mp3", configPath: configPath),
                       "/Users/me/.config/herdr-other/a.mp3", "a sibling folder with the same prefix is outside")
        XCTAssertEqual(HerdrChosenPath.sound("/a.mp3", configPath: ""), "/a.mp3", "no config path: as chosen")
    }

    func testAChosenSoundInThePrivateTmpAliasIsStillRelative() throws {
        let sounds = URL(fileURLWithPath: config.directory).appendingPathComponent("sounds")
        try FileManager.default.createDirectory(at: sounds, withIntermediateDirectories: true)
        let sound = sounds.appendingPathComponent("done.mp3")
        try Data().write(to: sound)
        XCTAssertEqual(HerdrChosenPath.sound(sound.path, configPath: config.path), "sounds/done.mp3")
    }

    func testTheFileStateSaysReadingReadyOrWhyNot() async throws {
        XCTAssertEqual(model.fileState, .ready, "setUp loaded the file")
        // A folder where the file should be cannot be read.
        let unreadable = HerdrSettingsModel(destination: HerdrSettingsDestination(
            socketPath: socket, session: "work", localURL: URL(fileURLWithPath: config.directory)))
        XCTAssertEqual(unreadable.fileState, .reading, "before it is read")
        unreadable.load()
        guard case .failed(let reason) = unreadable.fileState else { return XCTFail("\(unreadable.fileState)") }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertEqual(unreadable.message, reason)
        XCTAssertFalse(unreadable.canEditConfig)
    }

    func testOnlyFilePagesNeedTheFileAndUnsavedEditsAreFileWide() {
        typealias Category = HerdrSettingsView.Category
        XCTAssertEqual(Set(Category.allCases.filter(\.needsFile)),
                       Set(Category.allCases).subtracting([.core, .remoteAccess]))
        // The Herdr group's dot follows the host model's edits, which are the whole file's.
        XCTAssertFalse(model.hasChanges)
        model.setString("/bin/fish", "terminal", "default_shell", default: "")
        XCTAssertTrue(model.hasChanges)
    }

    func testTheRecordButtonStartsAndStopsRecordingAndAnnouncesIt() {
        let recorder = HerdrShortcutRecorder()
        var announced: [String] = []
        recorder.announce = { announced.append($0) }
        let recording = HerdrShortcutRecording(action: "new_tab", prefix: "ctrl+a")
        XCTAssertFalse(recorder.isRecording("keys.new_tab"))
        recorder.toggle("keys.new_tab", recording: recording, recorded: { _ in })
        XCTAssertTrue(recorder.isRecording("keys.new_tab"))
        XCTAssertFalse(recorder.isRecording("keys.close_tab"))
        XCTAssertEqual(announced, ["Recording. Press the keys. Esc cancels."])
        // Another field's button moves the recording there.
        recorder.toggle("keys.close_tab", recording: recording, recorded: { _ in })
        XCTAssertTrue(recorder.isRecording("keys.close_tab"))
        XCTAssertFalse(recorder.isRecording("keys.new_tab"))
        // The same button again stops it.
        recorder.toggle("keys.close_tab", recording: recording, recorded: { _ in })
        XCTAssertNil(recorder.target)
        XCTAssertFalse(recorder.isRecording("keys.close_tab"))
        recorder.stop()
    }

    // MARK: Concurrent saves and leftovers

    /// This Mac and Herdr host pages can write one file at once.
    func testConcurrentSavesToOneFileLoseNeitherChange() async throws {
        try useFakeHerdr(checkSeconds: 0.3)
        let url = URL(fileURLWithPath: config.path)
        let original = Self.initial
        async let first = WorkspaceFiles.blocking(on: nil) {
            Result { try HerdrConfigFile.save(original + "# first\n", original: original, at: url) }
        }
        async let second = WorkspaceFiles.blocking(on: nil) {
            Result { try HerdrConfigFile.save(original + "# second\n", original: original, at: url) }
        }
        let results = await [first, second]
        let failures = results.compactMap { result -> Error? in
            if case .failure(let error) = result { return error }
            return nil
        }
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(failures.first?.localizedDescription, HerdrConfigError.changedOnDisk.localizedDescription)
        XCTAssertTrue([original + "# first\n", original + "# second\n"].contains(fileText))
    }

    func testOnlyOldCheckCopiesAreRemoved() throws {
        let files = FileManager.default
        let stale = ".config.toml.check-\(UUID().uuidString)"
        let recent = ".config.toml.check-\(UUID().uuidString)"
        let other = ".config.toml.check-notes"
        for name in [stale, recent, other] {
            try Data().write(to: URL(fileURLWithPath: config.directory + "/" + name))
        }
        for name in [stale, other] {
            try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)],
                                    ofItemAtPath: config.directory + "/" + name)
        }
        HerdrConfigFile.removeStaleCheckCopies(beside: URL(fileURLWithPath: config.path))
        let remaining = Set(try files.contentsOfDirectory(atPath: config.directory))
        XCTAssertFalse(remaining.contains(stale))
        XCTAssertTrue(remaining.isSuperset(of: [recent, other, "config.toml"]))
    }

    func testADanglingLinkIsAFailureToSaveNotARefusal() async throws {
        try useFakeHerdr()
        try FileManager.default.removeItem(atPath: config.path)
        try FileManager.default.createSymbolicLink(atPath: config.path, withDestinationPath: "gone/herdr.toml")
        let local = autosaving()
        local.setBool(true, "ui.sound", "enabled", default: false)
        local.commit()
        await local.flush()
        let rejection = try XCTUnwrap(local.rejections.first)
        XCTAssertFalse(rejection.issue.isRejection, "Herdr was never asked")
        XCTAssertNil(rejection.field)
        XCTAssertEqual(rejection.issue.summary, HerdrConfigError.danglingLink.localizedDescription)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: config.path), "gone/herdr.toml")
    }

    func testAnotherModelsSaveIsPickedUp() async throws {
        let local = autosaving()
        try config.write(Self.initial + "[theme]\nname = \"nord\"\n")
        await local.refresh().value
        XCTAssertEqual(local.string("theme", "name", default: ""), "nord")
        XCTAssertFalse(local.hasChanges)
    }

    // MARK: Conflicts

    func testReapplyingPutsGuidedChangesOnTheNewerFile() async throws {
        try useFakeHerdr()
        let local = autosaving()
        let theirs = Self.initial + "[theme]\nname = \"nord\"\n"
        try config.write(theirs)
        local.setBool(true, "ui.sound", "enabled", default: true)
        local.commit()
        await local.flush()
        XCTAssertEqual(local.conflict?.theirs, theirs)
        XCTAssertEqual(local.conflict?.title, "config.toml changed outside wooloo")
        XCTAssertEqual(fileText, theirs)
        XCTAssertTrue(local.rejections.isEmpty)

        XCTAssertNil(local.reapply())
        await local.flush()
        XCTAssertNil(local.conflict)
        XCTAssertTrue(fileText.contains("name = \"nord\""))
        XCTAssertTrue(fileText.contains("enabled = true"))
        XCTAssertFalse(local.hasChanges)
    }

    func testReapplyingIsRefusedWhenTheSameKeyOrTheTextChanged() async throws {
        try useFakeHerdr()
        let local = autosaving()
        let theirs = Self.initial.replacingOccurrences(of: "delivery = \"herdr\"", with: "delivery = \"off\"")
        try config.write(theirs)
        local.setString("system", "ui.toast", "delivery", default: "system")
        local.commit()
        await local.flush()
        XCTAssertEqual(local.reapply(), .changedKey("ui.toast.delivery"))
        XCTAssertNotNil(local.conflict)
        XCTAssertEqual(fileText, theirs)
        XCTAssertNil(local.replayBlocker(onto: Self.initial.replacingOccurrences(of: "\"herdr\"", with: "\"system\"")),
                     "The same value written by someone else is no conflict")

        model.document.text += "# mine\n"
        XCTAssertEqual(model.replayBlocker(onto: theirs), .editedText)
    }

    func testAConflictWithWooloosOwnSaveIsNotCalledAnOutsideEdit() async throws {
        try useFakeHerdr()
        model.setInteger(80, "server", "headless_rows", default: 40)
        let local = autosaving()
        local.setBool(true, "ui.sound", "enabled", default: true)
        local.commit()
        await local.flush()
        await model.save(reload: false).value
        XCTAssertEqual(model.conflict?.title, "config.toml changed since you started editing")
    }

    func testOverwritingWritesThisVersion() async throws {
        try useFakeHerdr()
        model.setInteger(80, "server", "headless_rows", default: 40)
        let mine = model.document.text
        try config.write("[ui.sound]\nenabled = true\n")
        await model.save(reload: false).value
        XCTAssertNotNil(model.conflict)
        XCTAssertFalse(model.canSave)

        model.overwrite(reload: false)
        await model.lastSave?.value
        XCTAssertNil(model.conflict)
        XCTAssertEqual(fileText, mine)
    }

    // MARK: Leaving and the footer

    func testClosingAsksOnlyWhenSomethingWouldBeLost() {
        XCTAssertTrue(HerdrSettingsDiscard.asksOnClose(hostHasChanges: true, localHasChanges: false))
        XCTAssertTrue(HerdrSettingsDiscard.asksOnClose(hostHasChanges: false, localHasChanges: true))
        XCTAssertFalse(HerdrSettingsDiscard.asksOnClose(hostHasChanges: false, localHasChanges: false))
    }

    func testOnlyASaveOrAnAuthorizationHoldsSettingsOpen() {
        XCTAssertFalse(HerdrSettingsClosing.isHeld(saving: false, authorizing: false),
                       "Reading the host's file, however slowly, never holds Done, Esc or Quit")
        XCTAssertTrue(HerdrSettingsClosing.isHeld(saving: true, authorizing: false))
        XCTAssertTrue(HerdrSettingsClosing.isHeld(saving: false, authorizing: true))
    }

    func testClosingOffersToSaveOnlyEditsThatCanBeWritten() {
        XCTAssertFalse(model.canSave)
        XCTAssertFalse(HerdrSettingsDiscard.offersSave(hostCanSave: model.canSave))
        model.setInteger(80, "server", "headless_rows", default: 40)
        XCTAssertTrue(model.canSave)
        XCTAssertTrue(HerdrSettingsDiscard.offersSave(hostCanSave: model.canSave))
    }

    private func refusal(_ key: String, refused: Bool = true) -> HerdrSettingsRejection {
        let output = refused ? "config: issues found\n\(key) is not valid" : "Could not write the file"
        return HerdrSettingsRejection(edits: [key],
                                      issue: HerdrConfigIssue(output: output, text: "", isRejection: refused))
    }

    func testARefusalKeepsItsNoteOnItsOwnPageOnly() {
        typealias Category = HerdrSettingsView.Category
        let shortcut = [refusal("keys.new_tab")]
        XCTAssertEqual(Category.shortcuts.topRefusals(shortcut).notes, [], "It shows at the field")
        XCTAssertEqual(Category.shortcuts.topRefusals(shortcut).pointers, [])
        for page in [Category.appearance, .notifications] {
            let top = page.topRefusals(shortcut)
            XCTAssertEqual(top.notes, [], "\(page) shows no banner for a Shortcuts refusal")
            XCTAssertEqual(top.pointers, [.init(page: .shortcuts, count: 1)])
            XCTAssertEqual(top.pointers.first?.text, "1 change on Shortcuts wasn’t saved")
        }
        XCTAssertEqual(Category.core.topRefusals(shortcut).notes, [])
        XCTAssertEqual(Category.core.topRefusals(shortcut).pointers, [], "herdr-core settings are not in the file")
    }

    func testAHostRefusalPointsFromTheOtherHostPages() {
        typealias Category = HerdrSettingsView.Category
        let worktree = [refusal("worktrees.directory"), refusal("worktrees.directory")]
        XCTAssertEqual(Category.terminal.topRefusals(worktree).pointers, [.init(page: .worktrees, count: 2)])
        XCTAssertEqual(Category.terminal.topRefusals(worktree).pointers.first?.text, "2 changes on Worktrees weren’t saved")
        XCTAssertEqual(Category.worktrees.topRefusals(worktree).pointers, [])
        XCTAssertEqual(Category.advanced.topRefusals(worktree).notes, worktree,
                       "The editor shows the whole refusal, with its line")
    }

    func testAThemeRefusalBelongsToAppearance() {
        typealias Category = HerdrSettingsView.Category
        XCTAssertEqual(Category.owner(of: "theme.name"), .appearance)
        XCTAssertEqual(Category.owner(of: "keys.prefix"), .shortcuts)
        XCTAssertNil(Category.owner(of: "ui.confirm_close"))
        let theme = [refusal("theme.name")]
        XCTAssertEqual(Category.appearance.topRefusals(theme).notes, theme, "Its cards have no field to outline")
        XCTAssertEqual(Category.shortcuts.topRefusals(theme).notes, [])
        XCTAssertEqual(Category.shortcuts.topRefusals(theme).pointers, [.init(page: .appearance, count: 1)])
    }

    func testAFailedSaveOnCloseIsShownOnAHostPage() {
        typealias Category = HerdrSettingsView.Category
        func page(_ rejections: [HerdrSettingsRejection], last: Category? = nil) -> Category {
            Category.pageAfterFailedCloseSave(rejections: rejections, lastHostPage: last)
        }
        // A refused host key: the page that has its field.
        XCTAssertEqual(page([refusal("worktrees.directory")], last: .server), .worktrees)
        XCTAssertEqual(page([refusal("terminal.new_cwd")]), .terminal)
        XCTAssertEqual(page([refusal("server.headless_cols")]), .server)
        // A key no host page has a field for: the editor, which shows the whole refusal.
        XCTAssertEqual(page([refusal("keys.new_tab")], last: .server), .advanced)
        XCTAssertEqual(page([refusal("theme.name")]), .advanced)
        XCTAssertEqual(page([refusal("ui.confirm_close")]), .advanced)
        // No refusal (a conflict, a failed reload) or one without a field: where the sheet last was.
        XCTAssertEqual(page([], last: .server), .server)
        XCTAssertEqual(page([], last: .advanced), .advanced)
        XCTAssertEqual(page([]), .terminal)
        XCTAssertEqual(page([refusal("", refused: false)], last: .worktrees), .worktrees)
        // The first refusal that names a key decides.
        XCTAssertEqual(page([refusal("", refused: false), refusal("server.headless_rows")]), .server)
    }

    func testARefusalNoPageOwnsStaysAsAFullNote() {
        typealias Category = HerdrSettingsView.Category
        let unowned = [refusal("ui.confirm_close"), refusal("", refused: false)]
        XCTAssertEqual(Category.shortcuts.topRefusals(unowned).notes, unowned)
        XCTAssertEqual(Category.terminal.topRefusals(unowned).notes, unowned)
        XCTAssertEqual(Category.core.topRefusals(unowned).notes, [])
        // A key of the other group was refused by the other model, so this model cannot open its page.
        let foreign = [refusal("terminal.new_cwd")]
        XCTAssertEqual(Category.appearance.topRefusals(foreign).notes, foreign)
        XCTAssertEqual(Category.appearance.topRefusals(foreign).pointers, [])
    }

    func testAnUneditableKeyOnAnSSHWindowNamesTheLocalFile() async throws {
        try useFakeHerdr()
        let text = "[ui]\nsound = { enabled = false }\n"
        try config.write(text)
        let local = HerdrSettingsModel(destination: HerdrSettingsDestination(session: "work"), appliesOnChange: true,
                                       advancedEditsThisFile: false)
        local.load()
        local.setBool(true, "ui.sound", "enabled", default: true)
        local.commit()
        await local.flush()
        let issue = try XCTUnwrap(local.rejection(at: ["ui.sound.enabled"])).issue
        XCTAssertTrue(issue.isUneditable)
        XCTAssertEqual(issue.editFile, local.configPath)
        XCTAssertFalse(issue.summary.contains("Advanced TOML"), issue.summary)
        XCTAssertTrue(issue.summary.contains((local.configPath as NSString).abbreviatingWithTildeInPath), issue.summary)
        XCTAssertEqual(fileText, text, "Nothing was written")
    }

    func testTheTildeNamesTheUsersConfigFile() {
        let path = NSHomeDirectory() + "/.config/herdr/config.toml"
        let issue = HerdrConfigIssue(uneditable: "ui.sound.enabled", line: 2, editedIn: path)
        XCTAssertEqual(issue.summary,
                       "ui.sound.enabled is written as an inline table or dotted keys. Edit it in ~/.config/herdr/config.toml.")
        XCTAssertNil(HerdrConfigIssue(uneditable: "ui.sound.enabled", line: 2).editFile)
    }

    func testFooterSaysWhetherChangesAreSaved() {
        XCTAssertEqual(model.footerState.title, "All changes saved")
        model.setInteger(80, "server", "headless_rows", default: 40)
        XCTAssertEqual(model.footerState.title, "Unsaved changes")
        model.document.text = Self.initial
        XCTAssertEqual(model.footerState, .saved)
        XCTAssertEqual(HerdrSettingsModel().footerState.title, "Configuration unavailable")
    }

    func testABusyHerdrHostFileHoldsBackOnlyTheSidebarPagesThatEditIt() {
        typealias Category = HerdrSettingsView.Category
        let available = { (hostBusy: Bool, authorizing: Bool) -> [Category] in
            Category.allCases.filter {
                $0.isAvailable(on: .remoteAccess, hostBusy: hostBusy, authorizing: authorizing)
            }
        }
        XCTAssertEqual(available(false, false), Category.allCases)
        XCTAssertEqual(available(true, false), [.shortcuts, .notifications, .appearance, .core, .remoteAccess])
        XCTAssertEqual(available(false, true), [.remoteAccess], "Leaving would abandon the authorization")
    }

    func testRefusalsShowAtTheFieldOnlyOnPagesThatHaveIt() {
        typealias Category = HerdrSettingsView.Category
        XCTAssertTrue(Category.shortcuts.shows("keys.new_tab"))
        XCTAssertTrue(Category.notifications.shows("ui.sound.agents.claude"))
        XCTAssertFalse(Category.appearance.shows("theme.dark_name"), "A refused theme shows at the page's top")
        XCTAssertFalse(Category.terminal.shows("keys.new_tab"))
        XCTAssertFalse(Category.advanced.shows("terminal.shell_mode"))
    }

    // MARK: Validation

    func testRelativeSoundPathsValidateBesideTheConfigAndLeaveNoCopy() async throws {
        let executable = HerdrRuntimePaths.bundledExecutable.path
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable), "The app must bundle Herdr for these tests")
        let candidates = WorkspaceFiles.herdrCandidates
        WorkspaceFiles.herdrCandidates = [executable]
        restoreCandidates = { WorkspaceFiles.herdrCandidates = candidates }
        try FileManager.default.createDirectory(atPath: config.directory + "/sounds", withIntermediateDirectories: true)
        try Data("sound fixture".utf8).write(to: URL(fileURLWithPath: config.directory + "/sounds/done.mp3"))
        try config.write("")
        model.load()

        model.setOptionalString("sounds/done.mp3", "ui.sound", "done_path")
        await model.save(reload: false).value
        XCTAssertEqual(model.outcome, .saved, model.message ?? "")
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: config.directory)), ["config.toml", "sounds"])

        model.setOptionalString("sounds/missing.mp3", "ui.sound", "done_path")
        await model.save(reload: false).value
        XCTAssertNotNil(model.rejection(at: ["ui.sound.done_path"]), model.message ?? "")
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: config.directory)), ["config.toml", "sounds"])
    }

    /// Before the first save there may be no folder to put the check's copy in.
    func testValidationWorksBeforeTheConfigFolderExists() throws {
        try useFakeHerdr()
        let url = URL(fileURLWithPath: config.directory + "/new/config.toml")
        try HerdrConfigFile.save("[ui]\n", original: "", at: url)
        XCTAssertEqual(try HerdrConfigFile.read(at: url), "[ui]\n")
    }

    // MARK: Sound preview

    /// The general file previews alone; done and request preview with their override applied,
    /// relative to config.toml's folder.
    func testPreviewPicksTheFieldsSound() {
        let all = HerdrConfigFile.url.deletingLastPathComponent().appendingPathComponent("sounds/all.mp3")
        XCTAssertEqual(HerdrConfigFile.url.resolvingSymlinksInPath(), URL(fileURLWithPath: config.path).resolvingSymlinksInPath())
        model.setOptionalString("/tmp/done.mp3", "ui.sound", "done_path")

        XCTAssertEqual(model.soundPreview(key: "path", kind: .done).url, all)
        XCTAssertEqual(model.soundPreview(key: "path", kind: .done).systemName, "Glass")
        XCTAssertEqual(model.soundPreview(key: "done_path", kind: .done).url, URL(fileURLWithPath: "/tmp/done.mp3"))
        XCTAssertEqual(model.soundPreview(key: "request_path", kind: .request).url, all,
                       "No request override falls back to the general file")
        XCTAssertEqual(model.soundPreview(key: "request_path", kind: .request).systemName, "Ping")

        model.setOptionalString("", "ui.sound", "path")
        XCTAssertEqual(model.soundPreview(key: "path", kind: .done), HerdrSoundPreview(url: nil, systemName: "Glass"))
        XCTAssertEqual(model.soundPreview(key: "request_path", kind: .request),
                       HerdrSoundPreview(url: nil, systemName: "Ping"))
    }

    /// A readable file is played; a missing one, or none, plays the system sound.
    func testPlayPreviewPlaysTheFileOrTheSystemSound() throws {
        let sounds = config.directory + "/sounds"
        try FileManager.default.createDirectory(atPath: sounds, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/System/Library/Sounds/Tink.aiff", toPath: sounds + "/tink.aiff")
        model.setOptionalString("sounds/tink.aiff", "ui.sound", "done_path")

        model.playPreview(key: "done_path", kind: .done)
        XCTAssertEqual(played.count, 1)
        XCTAssertNil(played.last?.name, "A file sound has no system name")

        model.playPreview(key: "path", kind: .done)
        XCTAssertEqual(played.count, 2)
        XCTAssertEqual(played.last?.name, "Glass", "sounds/all.mp3 does not exist")

        model.setOptionalString("", "ui.sound", "path")
        model.playPreview(key: "request_path", kind: .request)
        XCTAssertEqual(played.last?.name, "Ping")
        XCTAssertNil(HerdrSoundPreview(url: nil, systemName: "no-such-sound").sound(),
                     "Nothing is played without a sound")
    }
}

/// Herdr's `config check` messages, as 0.9 prints them.
final class HerdrConfigIssueTests: XCTestCase {
    func testAParseErrorNamesTheKeyOnItsLine() {
        let issue = HerdrConfigIssue(output: """
            config: issues found
            config parse error: TOML parse error at line 2, column 14
              |
            2 | shell_mode = "bogus"
              |              ^^^^^^^
            unknown variant `bogus`, expected one of `auto`, `login`, `non_login`
            ; using defaults
            """, text: "[terminal]\nshell_mode = \"bogus\"\n")
        XCTAssertTrue(issue.isRejection)
        XCTAssertEqual(issue.line, 2)
        XCTAssertEqual(issue.paths, ["terminal.shell_mode"])
        XCTAssertEqual(issue.summary, "terminal.shell_mode: unknown variant `bogus`, expected one of `auto`, `login`, `non_login`")
        XCTAssertTrue(issue.details.contains("^^^^^^^"), "The raw output is kept")
    }

    func testAParseErrorWithoutAKeyNamesTheLine() {
        let issue = HerdrConfigIssue(output: """
            config: issues found
            config parse error: TOML parse error at line 3, column 1
              |
            3 | [ui]
              | ^
            invalid table header
            duplicate key `ui` in document root
            ; using defaults
            """, text: "[ui]\na = 1\n[ui]\n")
        XCTAssertEqual(issue.line, 3)
        XCTAssertEqual(issue.paths, [])
        XCTAssertEqual(issue.summary, "Line 3: invalid table header, duplicate key `ui` in document root")
    }

    func testOtherIssuesNameKeysAndFindTheirLine() {
        let bindings = HerdrConfigIssue(output: "config: issues found\nprefix+c: kept keys.new_tab, disabled keys.close_tab",
                                        text: "[keys]\nnew_tab = \"prefix+c\"\nclose_tab = \"prefix+c\"\n")
        XCTAssertEqual(bindings.paths, ["keys.new_tab", "keys.close_tab"])
        XCTAssertEqual(bindings.line, 2)
        XCTAssertEqual(HerdrSettingsRejection(edits: ["keys.close_tab"], issue: bindings).field, "keys.close_tab",
                       "The changed key is the one to point at")

        // Over SSH, other messages can come first.
        let sound = HerdrConfigIssue(output: """
            SSH warning
            config: issues found
            missing sound file: ui.sound.path = sounds/a.mp3 resolves to /tmp/x/sounds/a.mp3; using default sound
            """, text: "[ui.sound]\npath = \"sounds/a.mp3\"\n")
        XCTAssertTrue(sound.isRejection)
        XCTAssertEqual(sound.paths, ["ui.sound.path"])
        XCTAssertEqual(sound.summary, "missing sound file: ui.sound.path = sounds/a.mp3")
        XCTAssertEqual(sound.line, 2)
    }

    func testAFailureThatIsNotARefusalPointsAtNoField() {
        let issue = HerdrConfigIssue(output: "Permission denied", text: "")
        XCTAssertFalse(issue.isRejection)
        XCTAssertEqual(issue.summary, "Permission denied")
        XCTAssertNil(HerdrSettingsRejection(edits: ["theme.name"], issue: issue).field)
    }

    func testLinesInsideAnArrayBelongToItsKey() {
        let document = HerdrConfigDocument(text: "[keys]\nnew_tab = [\n  \"a\",\n]\n")
        XCTAssertEqual(document.path(atLine: 3), "keys.new_tab")
        XCTAssertNil(document.path(atLine: 1))
        XCTAssertEqual(document.line(of: "keys.new_tab"), 2)
        XCTAssertEqual(document.rawValue(section: "keys", key: "new_tab"), "[\n\"a\",\n]")
    }
}

/// Real POSIX scripts behind a fake SSH transport, with separate local and remote config files.
@MainActor
final class HerdrRemoteSettingsTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var local: TemporaryHerdrConfig!
    private var previousSSH = ""
    private let machine = HerdrMachineProfile(id: "dev", label: "Development", target: "ssh://dev@example.test:2222",
                                              session: "wooloo-ui-test", enabled: true)
    private let initial = "# remote\n[ui]\npane_gaps = true\n"
    private var configPath: String { sandbox.path("remote/config.toml") }
    private var socketPath: String { sandbox.path("session.sock") }

    override func setUp() async throws {
        sandbox = try WorkspaceGitSandbox()
        local = try TemporaryHerdrConfig("# local must stay untouched\n")
        previousSSH = WorkspaceFiles.sshExecutable
        let q = WorkspaceFiles.quote
        try sandbox.write(["bin/hostname": "#!/bin/sh\nprintf '%s\\n' dev-server\n",
                           "bin/id": "#!/bin/sh\nprintf '%s\\n' dev\n",
                           "remote/config.toml": initial, "bin/herdr": """
            #!/bin/sh
            if [ "$1" = --session ]; then
                [ "$3 $4" = 'remote-api-bridge --check' ] || exit 2
                printf 'herdr-api-bridge-v1\\n'
            elif [ "$1 $2" = 'config check' ]; then
                printf 'validate\\n' >> \(q(sandbox.path("validation.log")))
                if grep -q invalid "$HERDR_CONFIG_PATH"; then echo 'invalid config' >&2; exit 1; fi
                if [ -e \(q(sandbox.path("conflict"))) ]; then printf external > \(q(configPath)); fi
            else exit 3; fi
            """, "bin/ssh": """
            #!/bin/sh
            printf '%s\\0' "$@" >> \(q(sandbox.path("ssh.log")))
            if [ -e \(q(sandbox.path("wait-gate"))) ]; then
                : > \(q(sandbox.path("started")))
                while [ ! -e \(q(sandbox.path("open-gate"))) ]; do sleep 0.05; done
            fi
            [ ! -e \(q(sandbox.path("offline"))) ] || { echo offline >&2; exit 255; }
            for task_command; do :; done
            export HERDR_CONFIG_PATH=\(q(configPath))
            if [ -s \(q(sandbox.path("remote-path"))) ]; then
                HERDR_CONFIG_PATH=$(cat \(q(sandbox.path("remote-path"))))
                export HERDR_CONFIG_PATH
            fi
            export PATH=\(q(sandbox.path("bin"))):/usr/bin:/bin
            echo 'SSH warning' >&2
            case "$task_command" in
                *task_check_original*)
                    if [ -e \(q(sandbox.path("lose-ack"))) ] || [ -e \(q(sandbox.path("lose-and-offline"))) ]; then
                        /bin/sh -c "$task_command" >/dev/null || exit $?
                        if [ -e \(q(sandbox.path("lose-and-offline"))) ]; then : > \(q(sandbox.path("offline"))); fi
                        echo 'connection lost after save' >&2
                        exit 255
                    fi ;;
            esac
            exec /bin/sh -c "$task_command"
            """], in: ".")
        try sandbox.sh("chmod 755 bin/ssh bin/herdr bin/hostname bin/id; chmod 640 remote/config.toml")
        WorkspaceFiles.sshExecutable = sandbox.path("bin/ssh")
    }

    override func tearDown() async throws {
        WorkspaceFiles.sshExecutable = previousSSH
        local.restore()
        sandbox.tearDown()
    }

    private func loadedModel() async -> HerdrSettingsModel {
        let model = HerdrSettingsModel(destination: HerdrSettingsDestination(machine: machine, socketPath: socketPath,
                                                                            session: machine.session))
        model.load()
        XCTAssertTrue(model.isLoading)
        await model.lastLoad?.value
        XCTAssertTrue(model.hasLoaded, model.message ?? "")
        return model
    }

    private func readRemote() throws -> String { try String(contentsOfFile: configPath, encoding: .utf8) }

    func testRemoteSaveValidatesOnHostPreservesPermissionsAndReloadsCapturedSession() async throws {
        let server = try FakeHerdrServer(path: socketPath) { _, _ in ["result": ["status": "applied"]] }
        defer { server.stop() }
        let model = await loadedModel()
        XCTAssertEqual(model.configPath, configPath)
        XCTAssertEqual(model.document.text, initial)
        XCTAssertFalse(model.remoteConfig?.user.isEmpty ?? true)
        model.setBool(false, "ui", "pane_gaps", default: true)
        await model.save().value
        XCTAssertEqual(model.outcome, .reloaded)
        XCTAssertTrue(try readRemote().contains("pane_gaps = false"))
        XCTAssertEqual(try String(contentsOfFile: local.path, encoding: .utf8), "# local must stay untouched\n")
        XCTAssertEqual(server.requests.map(\.method), ["server.reload_config"])
        XCTAssertEqual(try String(contentsOfFile: sandbox.path("validation.log"), encoding: .utf8), "validate\n")
        let attributes = try FileManager.default.attributesOfItem(atPath: configPath)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        XCTAssertTrue(model.message?.hasPrefix("Saved config.toml and reloaded ") == true, model.message ?? "")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("remote")), ["config.toml"])
    }

    /// Use the bundled validator rather than the stub: Herdr checks relative sound paths
    /// against HERDR_CONFIG_PATH's parent directory, including when that path is a symlink.
    private func useBundledHerdrForValidation() throws {
        let executable = HerdrRuntimePaths.bundledExecutable.path
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable), "The app must bundle Herdr for these tests")
        try sandbox.write(["bin/herdr": """
            #!/bin/sh
            if [ "$1" = --session ]; then
                [ "$3 $4" = 'remote-api-bridge --check' ] || exit 2
                printf 'herdr-api-bridge-v1\\n'
            else
                exec \(WorkspaceFiles.quote(executable)) "$@"
            fi
            """], in: ".")
    }

    func testBundledHerdrAcceptsRelativeSoundsWhenSavingUnrelatedRemoteSettings() async throws {
        try useBundledHerdrForValidation()
        let sounds = ["path", "done_path", "request_path"]
        let text = initial + "\n[ui.sound]\n" + sounds.map { "\($0) = \"sounds/\($0).mp3\"\n" }.joined()
        try sandbox.write(["remote/config.toml": text], in: ".")
        // config check verifies file presence; these fixtures are not played.
        try sandbox.write(Dictionary(uniqueKeysWithValues: sounds.map { ("remote/sounds/\($0).mp3", "sound fixture") }), in: ".")
        let model = await loadedModel()
        model.setBool(false, "ui", "pane_gaps", default: true)
        await model.save(reload: false).value
        XCTAssertEqual(model.outcome, .saved, model.message ?? "")
        XCTAssertEqual(try readRemote(), text.replacingOccurrences(of: "pane_gaps = true", with: "pane_gaps = false"))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("remote"))), ["config.toml", "sounds"])
    }

    func testBundledHerdrResolvesRelativeSoundsBesideConfiguredSymlink() async throws {
        try useBundledHerdrForValidation()
        let text = initial + "\n[ui.sound]\npath = \"sounds/notify.mp3\"\n"
        try sandbox.write(["remote/config.toml": text, "remote/sounds/notify.mp3": "sound fixture"], in: ".")
        try sandbox.sh("mkdir dotfiles; mv remote/config.toml dotfiles/herdr.toml; ln -s ../dotfiles/herdr.toml remote/config.toml")
        let model = await loadedModel()
        model.setBool(false, "ui", "pane_gaps", default: true)
        await model.save(reload: false).value
        XCTAssertEqual(model.outcome, .saved, model.message ?? "")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: configPath), "../dotfiles/herdr.toml")
        XCTAssertTrue(try readRemote().contains("pane_gaps = false"))
        XCTAssertTrue(try readRemote().contains("path = \"sounds/notify.mp3\""))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("remote"))), ["config.toml", "sounds"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("dotfiles")), ["herdr.toml"])
    }

    func testBundledHerdrStillRejectsMissingRelativeSoundsWithoutChangingRemoteConfig() async throws {
        try useBundledHerdrForValidation()
        let text = initial + "\n[ui.sound]\npath = \"sounds/missing.mp3\"\n"
        try sandbox.write(["remote/config.toml": text], in: ".")
        let model = await loadedModel()
        model.setBool(false, "ui", "pane_gaps", default: true)
        await model.save(reload: false).value
        XCTAssertFalse(model.messageIsSuccess)
        XCTAssertTrue(model.hasChanges)
        XCTAssertTrue(model.message?.contains("missing sound file") == true, model.message ?? "")
        XCTAssertEqual(try readRemote(), text)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("remote")), ["config.toml"])
    }

    func testExternalEditDuringValidationIsKept() async throws {
        let model = await loadedModel()
        try sandbox.write(["conflict": ""], in: ".")
        model.setBool(false, "ui", "pane_gaps", default: true)
        await model.save().value
        XCTAssertEqual(try readRemote(), "external")
        XCTAssertTrue(model.hasChanges)
        XCTAssertFalse(model.messageIsSuccess)
        XCTAssertTrue(model.message?.contains("changed outside wooloo") == true, model.message ?? "")
    }

    func testClosingDuringARemoteLoadDropsTheRead() async throws {
        let model = HerdrSettingsModel(destination: HerdrSettingsDestination(machine: machine, socketPath: socketPath,
                                                                            session: machine.session))
        model.load()
        XCTAssertTrue(model.isLoading)
        XCTAssertFalse(HerdrSettingsClosing.isHeld(saving: model.isSaving, authorizing: false))
        model.cancelLoad()
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.message)
        await model.lastLoad?.value
        XCTAssertFalse(model.hasLoaded, "What the read returned is dropped")
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.message)
    }

    /// The read has started when Settings closes, and finishes afterwards: what it returns is dropped.
    func testAReadThatFinishesAfterClosingChangesNothing() async throws {
        try sandbox.write(["wait-gate": ""], in: ".")
        let model = HerdrSettingsModel(destination: HerdrSettingsDestination(machine: machine, socketPath: socketPath,
                                                                            session: machine.session))
        model.load()
        await waitUntil("the read is under way") { FileManager.default.fileExists(atPath: sandbox.path("started")) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.path("started")), "The read is under way")
        model.cancelLoad()
        try sandbox.write(["open-gate": ""], in: ".")
        await model.lastLoad?.value
        XCTAssertFalse(model.hasLoaded)
        XCTAssertEqual(model.document.text, "")
        XCTAssertNil(model.remoteConfig)
        XCTAssertEqual(model.configPath, "")
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.message)
    }

    func testCancellingWhenNothingLoadsChangesNothing() async {
        let model = await loadedModel()
        model.cancelLoad()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(model.document.text, initial)
    }

    func testSavingBeforeClosingDismissesOnlyOnceHerdrTookTheFile() async throws {
        let server = try FakeHerdrServer(path: socketPath) { _, _ in ["result": ["status": "applied"]] }
        defer { server.stop() }
        let model = await loadedModel()
        XCTAssertFalse(model.canSave)
        model.setBool(false, "ui", "pane_gaps", default: true)
        XCTAssertTrue(model.canSave, "Closing offers Save & Reload")
        XCTAssertFalse(model.savedAndApplied)
        await model.save().value
        XCTAssertEqual(model.outcome, .reloaded)
        XCTAssertTrue(model.savedAndApplied)
    }

    func testARefusedSaveBeforeClosingKeepsSettingsOpen() async throws {
        let model = await loadedModel()
        model.document.text = "invalid"
        XCTAssertTrue(model.canSave)
        await model.save().value
        XCTAssertFalse(model.savedAndApplied)
        XCTAssertTrue(model.hasChanges)
        XCTAssertFalse(model.rejections.isEmpty)
    }

    func testASaveHerdrCouldNotReloadKeepsSettingsOpenToSayWhy() async throws {
        // Nothing listens on the session socket: the file is written, and the page says it was not applied.
        let model = await loadedModel()
        model.setBool(false, "ui", "pane_gaps", default: true)
        await model.save().value
        XCTAssertTrue(try readRemote().contains("pane_gaps = false"))
        XCTAssertFalse(model.hasChanges)
        XCTAssertEqual(model.outcome, .reloadFailed)
        XCTAssertFalse(model.savedAndApplied)
    }

    func testInvalidRemoteConfigDoesNotChangeEitherFile() async throws {
        let model = await loadedModel()
        model.document.text = "invalid"
        await model.save().value
        XCTAssertEqual(try readRemote(), initial)
        XCTAssertTrue(model.hasChanges)
        XCTAssertTrue(model.message?.contains("invalid config") == true)
    }

    func testSavePreservesDotfilesSymlinkAndRejectsRetargeting() async throws {
        try sandbox.sh("mkdir dotfiles; mv remote/config.toml dotfiles/herdr.toml; ln -s ../dotfiles/herdr.toml remote/config.toml")
        let model = await loadedModel()
        model.setBool(false, "ui", "pane_gaps", default: true)
        await model.save(reload: false).value
        XCTAssertEqual(model.outcome, .saved)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: configPath), "../dotfiles/herdr.toml")
        XCTAssertTrue(try readRemote().contains("pane_gaps = false"))
        try sandbox.write(["dotfiles/other.toml": "other"], in: ".")
        try sandbox.sh("rm remote/config.toml; ln -s ../dotfiles/other.toml remote/config.toml")
        model.setBool(true, "ui", "pane_gaps", default: true)
        await model.save(reload: false).value
        XCTAssertEqual(try readRemote(), "other")
        XCTAssertTrue(model.hasChanges)
    }

    func testMissingFileIsDifferentFromAnEmptyFileCreatedOutside() async throws {
        try FileManager.default.removeItem(atPath: configPath)
        let model = await loadedModel()
        XCTAssertEqual(model.remoteConfig?.exists, false)
        try sandbox.write(["remote/config.toml": ""], in: ".")
        model.document.text = initial
        await model.save(reload: false).value
        XCTAssertEqual(try readRemote(), "")
        XCTAssertTrue(model.hasChanges)
        model.load()
        await model.lastLoad?.value
        model.document.text = initial
        await model.save(reload: false).value
        XCTAssertEqual(try readRemote(), initial)
    }

    func testMissingConfigIsCreatedPrivately() async throws {
        try sandbox.sh("rm -rf remote")
        let model = await loadedModel()
        model.document.text = initial
        await model.save(reload: false).value
        XCTAssertEqual(model.outcome, .saved)
        XCTAssertEqual(try readRemote(), initial)
        let attributes = try FileManager.default.attributesOfItem(atPath: configPath)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testMissingConfigUnderLinkedDirectoryKeepsStableIdentityAcrossSaves() async throws {
        try sandbox.sh("rm -rf remote; mkdir dotfiles; ln -s dotfiles remote")
        let model = await loadedModel()
        XCTAssertEqual(model.remoteConfig?.resolvedPath, sandbox.path("dotfiles/config.toml"))
        try sandbox.write(["lose-ack": ""], in: ".")
        model.document.text = initial
        await model.save(reload: false).value
        XCTAssertEqual(model.outcome, .saved)
        model.setBool(false, "ui", "pane_gaps", default: true)
        await model.save(reload: false).value
        XCTAssertEqual(model.outcome, .saved)
        XCTAssertTrue(try readRemote().contains("pane_gaps = false"))
    }

    func testLostAcknowledgementReconcilesSavedFile() async throws {
        let model = await loadedModel()
        try sandbox.write(["lose-ack": ""], in: ".")
        model.setBool(false, "ui", "pane_gaps", default: true)
        await model.save(reload: false).value
        XCTAssertEqual(model.outcome, .saved)
        XCTAssertFalse(model.hasChanges)
        XCTAssertEqual(try String(contentsOfFile: sandbox.path("validation.log"), encoding: .utf8), "validate\n")
    }

    func testDisconnectedSaveRequiresReloadBeforeAnotherSave() async throws {
        let model = await loadedModel()
        try sandbox.write(["offline": ""], in: ".")
        model.setBool(false, "ui", "pane_gaps", default: true)
        await model.save().value
        XCTAssertEqual(model.outcome, .uncertain)
        XCTAssertFalse(model.canEditConfig)
        XCTAssertTrue(model.hasChanges)
        XCTAssertEqual(try readRemote(), initial)
        try FileManager.default.removeItem(atPath: sandbox.path("offline"))
        model.load()
        await model.lastLoad?.value
        XCTAssertTrue(model.canEditConfig)
        XCTAssertFalse(model.hasChanges)
    }

    func testLostAcknowledgementAndOfflineReadKeepsUnknownOutcomeWithoutReload() async throws {
        let server = try FakeHerdrServer(path: socketPath) { _, _ in ["result": ["status": "applied"]] }
        defer { server.stop() }
        let model = await loadedModel()
        try sandbox.write(["lose-and-offline": ""], in: ".")
        model.setBool(false, "ui", "pane_gaps", default: true)
        let edited = model.document.text
        await model.save().value
        XCTAssertEqual(try readRemote(), edited)
        XCTAssertEqual(model.document.text, edited)
        XCTAssertEqual(model.outcome, .uncertain)
        XCTAssertFalse(model.canEditConfig)
        XCTAssertTrue(model.hasChanges)
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testChangedRemotePathIsRejectedBeforeWriting() async throws {
        let model = await loadedModel()
        let otherPath = sandbox.path("other.toml")
        try sandbox.write(["other.toml": "other", "remote-path": otherPath], in: ".")
        model.setBool(false, "ui", "pane_gaps", default: true)
        await model.save().value
        XCTAssertTrue(model.hasChanges)
        XCTAssertEqual(try readRemote(), initial)
        XCTAssertEqual(try String(contentsOfFile: otherPath, encoding: .utf8), "other")
        XCTAssertTrue(model.message?.contains("path changed") == true, model.message ?? "")
    }

    func testSelectionChangeAfterSaveCannotRedirectSessionReload() async throws {
        let first = try FakeHerdrServer(path: socketPath) { _, _ in ["result": ["status": "applied"]] }
        let other = try FakeHerdrServer(path: sandbox.path("other.sock")) { _, _ in ["result": ["status": "applied"]] }
        defer { first.stop(); other.stop() }
        var selectedSocket = socketPath
        let model = await loadedModel()
        model.setBool(false, "ui", "pane_gaps", default: true)
        await model.save(onSaved: { selectedSocket = other.path }).value
        XCTAssertEqual(selectedSocket, other.path)
        XCTAssertEqual(model.destination.socketPath, first.path)
        XCTAssertEqual(first.requests.map(\.method), ["server.reload_config"])
        XCTAssertTrue(other.requests.isEmpty)
    }

    func testFailedAndPartialReloadCanBeRetriedWithoutRewriting() async throws {
        let server = try FakeHerdrServer(path: socketPath) { _, _ in ["result": ["status": "failed", "diagnostics": ["rejected"]]] }
        defer { server.stop() }
        let model = await loadedModel()
        model.setBool(false, "ui", "pane_gaps", default: true)
        await model.save().value
        XCTAssertEqual(model.outcome, .reloadFailed)
        XCTAssertTrue(model.canRetryReload)
        XCTAssertFalse(model.messageIsSuccess)
        server.setResponder { _, _ in ["result": ["status": "partial", "diagnostics": ["restart needed"]]] }
        await model.retryReload().value
        XCTAssertEqual(model.outcome, .partial)
        XCTAssertTrue(model.canRetryReload)
        XCTAssertFalse(model.messageIsSuccess)
        server.setResponder { _, _ in ["result": ["status": "applied"]] }
        await model.retryReload().value
        XCTAssertEqual(model.outcome, .reloaded)
        XCTAssertFalse(model.canRetryReload)
        XCTAssertEqual(server.requests.count, 3)
        XCTAssertEqual(try String(contentsOfFile: sandbox.path("validation.log"), encoding: .utf8), "validate\n")
    }

    func testTwoOpenPreferenceWindowsDetectConflictingRemoteEdits() async throws {
        let first = await loadedModel()
        let second = await loadedModel()
        first.setBool(false, "ui", "pane_gaps", default: true)
        await first.save(reload: false).value
        second.document.text = "[ui]\npane_borders = \"off\"\n"
        await second.save(reload: false).value
        XCTAssertTrue(second.hasChanges)
        XCTAssertEqual(try readRemote(), first.original)
    }
}
