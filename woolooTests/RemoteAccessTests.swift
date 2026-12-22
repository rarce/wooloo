import AppKit
import ApplicationServices
import SwiftUI
import XCTest
@testable import wooloo

@MainActor
final class RemoteAccessTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var token: String?

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("wooloo-remote-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "RemoteAccessTests-\(UUID().uuidString)")
        token = nil
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: cloudflared's output

    func testReadsTheQuickTunnelHostnameFromTheBanner() {
        let line = "2026-10-07T14:09:27Z INF |  https://wanna-cricket-jay-losing.trycloudflare.com                                 |"
        XCTAssertEqual(RemoteAccessTunnelLog.quickHostname(in: line), "wanna-cricket-jay-losing.trycloudflare.com")
        XCTAssertNil(RemoteAccessTunnelLog.quickHostname(in: "2026-10-07T14:09:27Z INF Requesting new quick Tunnel on trycloudflare.com..."))
        XCTAssertNil(RemoteAccessTunnelLog.quickHostname(in: #"failed to request quick Tunnel: Post "https://api.trycloudflare.com/tunnel""#))
        XCTAssertNil(RemoteAccessTunnelLog.quickHostname(in: "https://login.trycloudflare.com/.well-known/jwks.json"))
        XCTAssertNil(RemoteAccessTunnelLog.quickHostname(in: "2026-10-07T14:09:27Z INF https://api.trycloudflare.com"))
    }

    func testRecognizesRegisteredConnectionsAndErrors() {
        XCTAssertTrue(RemoteAccessTunnelLog.isConnected(
            "2026-10-07T14:09:29Z INF Registered tunnel connection connIndex=0 connection=54fc event=0 location=scl04 protocol=quic"))
        XCTAssertEqual(RemoteAccessTunnelLog.error(in: "2026-10-07T14:09:29Z ERR failed to request quick Tunnel: 429 Too Many Requests"),
                       "failed to request quick Tunnel: 429 Too Many Requests")
        XCTAssertNil(RemoteAccessTunnelLog.error(in: "2026-10-07T14:09:29Z INF Starting tunnel"))
    }

    // MARK: Links

    func testHerdroidLinkCarriesTheConnectionAndEscapesFingerprints() throws {
        let url = try XCTUnwrap(RemoteAccessLink.herdroid(
            hostname: "a-b.trycloudflare.com", user: "me", session: "default", label: "Ada's Mac",
            herdrPath: "/Users/me/.local/bin/herdr", fingerprints: ["SHA256:ab+c/d", "SHA256:xyz"]))
        XCTAssertTrue(url.absoluteString.hasPrefix("herdroid://add-host?transport=cloudflare&host=a-b.trycloudflare.com"))
        XCTAssertTrue(url.absoluteString.contains("fp=SHA256:ab%2Bc/d&fp=SHA256:xyz"), url.absoluteString)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "label" }?.value, "Ada's Mac")
        XCTAssertEqual(items.first { $0.name == "herdr" }?.value, "/Users/me/.local/bin/herdr")
        XCTAssertEqual(items.filter { $0.name == "fp" }.map(\.value), ["SHA256:ab+c/d", "SHA256:xyz"])
    }

    func testNormalizesPastedHostnames() {
        XCTAssertEqual(RemoteAccessLink.normalizedHostname(" https://SSH.example.com/path \n"), "ssh.example.com")
        XCTAssertEqual(RemoteAccessLink.normalizedHostname("https://user@SSH.example.com:8443/path?a=1#frag"), "ssh.example.com")
        XCTAssertEqual(RemoteAccessLink.normalizedHostname("ssh.example.com"), "ssh.example.com")
    }

    func testDirectSSHCommandStripsIPv6Brackets() {
        XCTAssertEqual(RemoteAccessLink.directSSHCommand(hostname: "[2001:db8::1]", user: "me", port: 2222),
                       "ssh -p 2222 'me@2001:db8::1'")
        XCTAssertEqual(RemoteAccessLink.directSSHCommand(hostname: "server.example.test", user: "me", port: 22),
                       "ssh -p 22 'me@server.example.test'")
    }

    func testQRImageDecodesAcrossRepeatedCalls() throws {
        let firstURL = try XCTUnwrap(RemoteAccessLink.herdroid(
            hostname: "a-b.trycloudflare.com", user: "me", session: "default", label: "Mac",
            herdrPath: "/usr/local/bin/herdr", fingerprints: ["SHA256:ab+c/d"]))
        let secondURL = try XCTUnwrap(RemoteAccessLink.herdroid(
            hostname: "c-d.trycloudflare.com", user: "me", session: "work", label: "Mac",
            herdrPath: "/usr/local/bin/herdr", fingerprints: ["SHA256:xyz"]))
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        for url in [firstURL, firstURL, secondURL] {
            let image = try XCTUnwrap(RemoteAccessLink.qrImage(for: url))
            let feature = try XCTUnwrap(detector.features(in: CIImage(cgImage: image)).first as? CIQRCodeFeature)
            XCTAssertEqual(feature.messageString, url.absoluteString)
        }
    }

    func testFingerprintsMatchOpenSSH() throws {
        // `ssh-keygen -lf` prints SHA256:lfPaKzZw8nfzEEUg5v3/z//Ygs88PEFWZsjdzwAM2MI for this key.
        let line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPL0n3RNg08SCe1ezkGWADmJUd0dqkjBMG/0hF2rKRlT test\n"
        try line.write(to: directory.appendingPathComponent("ssh_host_ed25519_key.pub"), atomically: true, encoding: .utf8)
        try "not a key".write(to: directory.appendingPathComponent("ssh_host_rsa_key.pub"), atomically: true, encoding: .utf8)
        XCTAssertEqual(RemoteAccessHostKeys.fingerprints(in: directory),
                       ["SHA256:lfPaKzZw8nfzEEUg5v3/z//Ygs88PEFWZsjdzwAM2MI"])
    }

    func testNamedTunnelTokenStaysOffTheCommandLine() {
        let named = RemoteAccessModel.command(mode: .named, token: "secret-token")
        XCTAssertFalse(named.arguments.contains("secret-token"))
        XCTAssertEqual(named.environment["TUNNEL_TOKEN"], "secret-token")
        XCTAssertEqual(named.arguments.last, "run")
        XCTAssertEqual(RemoteAccessModel.command(mode: .quick, token: nil).arguments.suffix(2), ["--url", "ssh://localhost:22"])
    }

    // MARK: The tunnel process

    func testQuickTunnelRunsOnceCloudflareRegistersItAndStops() async throws {
        let model = makeModel(script: """
            echo "2026-10-07T14:09:27Z INF |  https://fake-host.trycloudflare.com  |" >&2
            echo "2026-10-07T14:09:28Z INF Registered tunnel connection connIndex=0" >&2
            exec sleep 30
            """)
        model.start()
        XCTAssertEqual(model.state, .checking, "sshd is checked before anything is published")
        try await waitFor { model.state == .running(hostname: "fake-host.trycloudflare.com") }
        XCTAssertFalse(model.startedWithoutVerifiedKeys)
        XCTAssertEqual(model.sshCheck, keysOnly)
        model.stop()
        XCTAssertEqual(model.state, .stopped)
        XCTAssertFalse(model.isActive)
    }

    func testAnExitedTunnelReportsCloudflaredsLastError() async throws {
        let model = makeModel(script: """
            echo "2026-10-07T14:09:27Z ERR failed to request quick Tunnel: 429 Too Many Requests" >&2
            exit 1
            """)
        model.start()
        try await waitFor { model.state == .failed("failed to request quick Tunnel: 429 Too Many Requests") }
    }

    func testAnExitedTunnelReportsALastErrorWithoutANewline() async throws {
        let model = makeModel(script: """
            printf '2026-10-07T14:09:27Z ERR failed to request quick Tunnel: 429 Too Many Requests' >&2
            exit 1
            """)
        model.start()
        try await waitFor { model.state == .failed("failed to request quick Tunnel: 429 Too Many Requests") }
    }

    func testAnExitedTunnelReportsItsErrorWhileAChildKeepsItsOutputOpen() async throws {
        let model = makeModel(script: """
            sleep 30 &
            echo "2026-10-07T14:09:27Z ERR failed to request quick Tunnel: 429 Too Many Requests" >&2
            exit 1
            """)
        model.start()
        try await waitFor { model.state == .failed("failed to request quick Tunnel: 429 Too Many Requests") }
    }

    func testNamedTunnelPassesItsTokenAndReportsItsHostname() async throws {
        let model = makeModel(script: """
            [ "$TUNNEL_TOKEN" = "token-123" ] || exit 3
            echo "2026-10-07T14:09:28Z INF Registered tunnel connection connIndex=0" >&2
            exec sleep 30
            """)
        model.mode = .named
        model.start()
        XCTAssertEqual(model.state, .failed("Paste the tunnel token from Cloudflare first."))
        model.setToken("  token-123\n")
        XCTAssertEqual(token, "token-123")
        model.hostname = "https://ssh.example.com/"
        model.start()
        try await waitFor { model.state == .running(hostname: "ssh.example.com") }
        model.stop()
        model.setToken("")
        XCTAssertNil(token)
        XCTAssertFalse(model.hasToken)
    }

    func testSettingsPersistInDefaults() {
        let model = makeModel(script: "exit 0")
        model.mode = .named
        model.hostname = "ssh.example.com"
        model.startsAtLaunch = true
        let reloaded = makeModel(script: "exit 0")
        XCTAssertEqual(reloaded.mode, .named)
        XCTAssertEqual(reloaded.hostname, "ssh.example.com")
        XCTAssertTrue(reloaded.startsAtLaunch)
    }

    func testMissingCloudflaredExplainsHowToInstallIt() {
        let model = RemoteAccessModel(defaults: defaults, tokens: memoryTokens, executable: { nil })
        model.start()
        guard case .failed(let message) = model.state else { return XCTFail("\(model.state)") }
        XCTAssertTrue(message.contains("brew install cloudflared"))
    }

    /// A real quick tunnel through Cloudflare to this Mac's SSH; set WOOLOO_CLOUDFLARE_TUNNEL_TEST=1 to run it.
    func testRealQuickTunnelReachesThisMacsSSH() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["WOOLOO_CLOUDFLARE_TUNNEL_TEST"] == "1")
        try XCTSkipUnless(RemoteAccessSystem.cloudflared() != nil && RemoteAccessSystem.acceptsSSH())
        let model = RemoteAccessModel(defaults: defaults, tokens: memoryTokens)
        model.start()
        defer { model.stop() }
        try await waitFor({ model.state != .checking }, timeout: 30)
        // Running this test is the developer's confirmation for a server that accepts passwords.
        if case .needsConfirmation = model.state { model.startDespiteCheck() }
        try await waitFor({ if case .running = model.state { true } else { false } }, timeout: 120)
        guard case .running(let hostname) = model.state else { return XCTFail("\(model.state)") }
        // A client speaks SSH inside binary WebSocket messages, as `cloudflared access ssh` and the Android app do.
        var banner = ""
        for _ in 0..<5 where banner.isEmpty {
            let socket = URLSession.shared.webSocketTask(with: URL(string: "wss://\(hostname)/")!)
            socket.resume()
            if case .data(let data) = try? await socket.receive() { banner = String(decoding: data, as: UTF8.self) }
            socket.cancel()
            if banner.isEmpty { try await Task.sleep(for: .seconds(1)) }
        }
        XCTAssertTrue(banner.hasPrefix("SSH-2.0-"), banner)
    }

    // MARK: Checking sshd before publishing it

    func testSSHCheckReadsTheMethodsSSHDOffers() {
        XCTAssertEqual(RemoteAccessSSHProbe.result(user: "me", failure: "me@127.0.0.1: Permission denied (publickey)."),
                       .keysOnly(user: "me", methods: ["publickey"]))
        XCTAssertEqual(RemoteAccessSSHProbe.result(
            user: "me", failure: "Warning: something\nme@127.0.0.1: Permission denied (publickey,password,keyboard-interactive)."),
            .acceptsPasswords(user: "me", methods: ["publickey", "password", "keyboard-interactive"]))
        XCTAssertEqual(RemoteAccessSSHProbe.result(user: "me", failure: "me@127.0.0.1: Permission denied (keyboard-interactive)."),
                       .acceptsPasswords(user: "me", methods: ["keyboard-interactive"]))
        XCTAssertEqual(RemoteAccessSSHProbe.result(user: "me", failure: nil), .acceptsNoCredential(user: "me"))
        XCTAssertEqual(RemoteAccessSSHProbe.result(user: "me", failure: "ssh: connect to host 127.0.0.1 port 22: Connection refused"),
                       .unknown(reason: "ssh: connect to host 127.0.0.1 port 22: Connection refused"))
        XCTAssertEqual(RemoteAccessSSHProbe.result(user: "me", failure: "me@127.0.0.1: Permission denied ()."),
                       .unknown(reason: "sshd listed no sign-in methods"))
        XCTAssertTrue(RemoteAccessSSHCheck.keysOnly(user: "me", methods: ["publickey"]).isVerifiedKeysOnly)
        XCTAssertFalse(RemoteAccessSSHCheck.unknown(reason: "x").isVerifiedKeysOnly)
        XCTAssertTrue(RemoteAccessSSHCheck.acceptsNoCredential(user: "me").refusesStart)
    }

    /// The probe offers no credential and touches no user configuration or known_hosts file.
    func testSSHProbeSendsNoCredential() {
        let arguments = RemoteAccessSSHProbe.arguments(user: "me")
        let options = stride(from: 0, to: arguments.count - 1, by: 1)
            .filter { arguments[$0] == "-o" }.map { arguments[$0 + 1] }
        for option in ["BatchMode=yes", "PreferredAuthentications=none", "PubkeyAuthentication=no",
                       "IdentityAgent=none", "NumberOfPasswordPrompts=0", "UserKnownHostsFile=/dev/null"] {
            XCTAssertTrue(options.contains(option), option)
        }
        XCTAssertEqual(Array(arguments.prefix(2)), ["-F", "/dev/null"])
        XCTAssertEqual(Array(arguments.suffix(2)), ["me@127.0.0.1", "true"])
    }

    /// The probe runs `ssh` and reads its refusal; a missing `ssh` is reported, not guessed.
    func testSSHProbeRunsSSH() throws {
        let ssh = directory.appendingPathComponent("ssh")
        try "#!/bin/sh\necho \"me@127.0.0.1: Permission denied (publickey,password).\" >&2\nexit 255\n"
            .write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        XCTAssertEqual(RemoteAccessSSHProbe.check(user: "me", ssh: ssh.path),
                       .acceptsPasswords(user: "me", methods: ["publickey", "password"]))
        guard case .unknown = RemoteAccessSSHProbe.check(user: "me", ssh: directory.appendingPathComponent("none").path)
        else { return XCTFail("A missing ssh is unknown") }
    }

    /// sshd accepting passwords publishes nothing until the user confirms; Cancel leaves it off,
    /// and a tunnel started on the user's word says so.
    func testPasswordsWaitForConfirmation() async throws {
        let marker = directory.appendingPathComponent("ran")
        let passwords = RemoteAccessSSHCheck.acceptsPasswords(user: "me", methods: ["publickey", "password"])
        let model = makeModel(script: markedTunnel(marker), check: { passwords })
        model.start()
        try await waitFor { model.state == .needsConfirmation(passwords) }
        XCTAssertFalse(model.isActive)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "Nothing runs before confirming")

        model.cancelStart()
        XCTAssertEqual(model.state, .stopped)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))

        model.start()
        try await waitFor { model.state == .needsConfirmation(passwords) }
        model.startDespiteCheck()
        try await waitFor { model.state == .running(hostname: "fake-host.trycloudflare.com") }
        XCTAssertTrue(model.startedWithoutVerifiedKeys, "Confirmed, not verified")
        model.stop()
        XCTAssertFalse(model.startedWithoutVerifiedKeys)
    }

    /// A check that could not learn the methods asks too.
    func testAnUnknownCheckAsksBeforePublishing() async throws {
        let marker = directory.appendingPathComponent("ran")
        let unknown = RemoteAccessSSHCheck.unknown(reason: "timed out")
        let model = makeModel(script: markedTunnel(marker), check: { unknown })
        model.start()
        try await waitFor { model.state == .needsConfirmation(unknown) }
        XCTAssertTrue(unknown.summary.contains("cannot tell whether it accepts passwords"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        model.cancelStart()
    }

    /// sshd letting anyone in is never published, even on the user's word.
    func testAServerWithoutCredentialsIsNeverPublished() async throws {
        let marker = directory.appendingPathComponent("ran")
        let open = RemoteAccessSSHCheck.acceptsNoCredential(user: "me")
        let model = makeModel(script: markedTunnel(marker), check: { open })
        model.start()
        try await waitFor { model.state == .failed(open.summary) }
        model.startDespiteCheck()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(model.state, .failed(open.summary))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    /// Starting as wooloo opens needs a key-only check: nobody is there to confirm.
    func testStartAtLaunchNeedsKeyOnlySSH() async throws {
        let marker = directory.appendingPathComponent("ran")
        let passwords = makeModel(script: markedTunnel(marker),
                                  check: { .acceptsPasswords(user: "me", methods: ["password"]) })
        passwords.startAtLaunch()
        try await waitFor { if case .failed = passwords.state { true } else { false } }
        guard case .failed(let message) = passwords.state else { return XCTFail("\(passwords.state)") }
        XCTAssertTrue(message.hasPrefix("Not started when wooloo opened"), message)
        XCTAssertFalse(message.contains("Open Settings"), "The message is shown in Settings")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))

        let keys = makeModel(script: markedTunnel(marker))
        keys.startAtLaunch()
        try await waitFor { keys.state == .running(hostname: "fake-host.trycloudflare.com") }
        keys.stop()
    }

    /// Stopping while sshd is being checked publishes nothing.
    func testStoppingDuringTheCheckPublishesNothing() async throws {
        let marker = directory.appendingPathComponent("ran")
        let model = makeModel(script: markedTunnel(marker), check: {
            Thread.sleep(forTimeInterval: 0.3)
            return .keysOnly(user: "me", methods: ["publickey"])
        })
        model.start()
        XCTAssertTrue(model.isActive)
        model.stop()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(model.state, .stopped)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    /// Every account allowed to use SSH is checked: one accepting passwords or unchecked
    /// keeps the server from counting as key-only.
    func testTheChecksOfEveryAccountCombine() {
        let me = RemoteAccessSSHCheck.keysOnly(user: "me", methods: ["publickey"])
        let other = RemoteAccessSSHCheck.keysOnly(user: "other", methods: ["publickey", "hostbased"])
        let passwords = RemoteAccessSSHCheck.acceptsPasswords(user: "guest", methods: ["password"])
        XCTAssertEqual(RemoteAccessSSHCheck.combined([me, other]),
                       .keysOnly(user: "me, other", methods: ["publickey", "hostbased"]))
        XCTAssertEqual(RemoteAccessSSHCheck.combined([me, passwords, .unknown(reason: "x")]), passwords)
        XCTAssertEqual(RemoteAccessSSHCheck.combined([me, .unknown(reason: "x")]), .unknown(reason: "x"))
        XCTAssertEqual(RemoteAccessSSHCheck.combined([passwords, .acceptsNoCredential(user: "open")]),
                       .acceptsNoCredential(user: "open"))
        XCTAssertEqual(RemoteAccessSSHCheck.combined([]), .unknown(reason: "no account to check"))
    }

    /// People's accounts only, and only those Remote Login allows when it limits access.
    func testTheAccountsAllowedToUseSSH() throws {
        XCTAssertEqual(RemoteAccessSSHAccounts.localUsers("_www 70\nroot 0\nnobody -2\nme 501\n_hidden 600\nother 502\n"),
                       ["me", "other"])
        func tool(_ name: String, _ body: String) throws -> String {
            let url = directory.appendingPathComponent(name)
            try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url.path
        }
        let users = "printf 'root 0\\nme 501\\nother 502\\nguest 503\\n'"
        let groups = "printf 'admin\\ncom.apple.access_ssh\\nstaff\\n'"
        let open = try tool("dscl-open", "[ \"$3\" = /Users ] && \(users) && exit 0; printf 'admin\\n'")
        let limited = try tool("dscl-limited", "[ \"$3\" = /Users ] && \(users) && exit 0; \(groups)")
        let broken = try tool("dscl-broken", "[ \"$3\" = /Users ] && \(users) && exit 0; exit 1")
        let members = try tool("dseditgroup", """
            case "$4" in other|me) echo "yes $4 is a member of $5" ;; guest) echo "no $4 is NOT a member of $5"; exit 67 ;;
            *) echo "Unable to find the user record"; exit 64 ;; esac
            """)
        let nobody = try tool("dseditgroup-none", "echo \"no $4 is NOT a member of $5\"; exit 67")
        let failing = try tool("dseditgroup-failing", "exit 64")
        XCTAssertEqual(RemoteAccessSSHAccounts.allowed(current: "me", dscl: open, dseditgroup: nobody),
                       ["me", "other", "guest"], "Without the group every account is allowed")
        XCTAssertEqual(RemoteAccessSSHAccounts.allowed(current: "me", dscl: limited, dseditgroup: members), ["me", "other"])
        XCTAssertEqual(RemoteAccessSSHAccounts.allowed(current: "admin", dscl: limited, dseditgroup: members),
                       ["admin", "me", "other"], "An account whose membership is not known is checked")
        XCTAssertEqual(RemoteAccessSSHAccounts.allowed(current: "me", dscl: limited, dseditgroup: failing),
                       ["me", "other", "guest"], "Membership checks that fail check every account")
        XCTAssertEqual(RemoteAccessSSHAccounts.allowed(current: "me", dscl: limited, dseditgroup: nobody), ["me"],
                       "The signed-in account is checked when no account is allowed")
        XCTAssertNil(RemoteAccessSSHAccounts.allowed(current: "me", dscl: broken, dseditgroup: members))
        XCTAssertEqual(RemoteAccessSSHProbe.checkAccounts(ssh: "/usr/bin/false", accounts: { nil }),
                       .unknown(reason: "the accounts allowed to use SSH could not be listed"),
                       "Accounts that cannot be listed are not checked through the signed-in one alone")
    }

    /// A key-only server changed to accept passwords stops the tunnel nobody confirmed for it;
    /// one the user confirmed keeps running.
    func testARecheckFindingPasswordsStopsAnUnconfirmedTunnel() async throws {
        let passwords = RemoteAccessSSHCheck.acceptsPasswords(user: "me", methods: ["password"])
        let found = Locked(keysOnly)
        let model = makeModel(script: markedTunnel(directory.appendingPathComponent("ran")),
                              check: { found.value }, recheckInterval: .milliseconds(100))
        model.start()
        try await waitFor { model.state == .running(hostname: "fake-host.trycloudflare.com") }
        found.value = passwords
        try await waitFor { model.state == .failed("Stopped: \(passwords.summary)") }
        XCTAssertEqual(model.sshCheck, passwords)

        // A recheck that cannot verify the server keeps the tunnel, no longer shown as verified.
        found.value = keysOnly
        model.start()
        try await waitFor { model.state == .running(hostname: "fake-host.trycloudflare.com") }
        XCTAssertFalse(model.runsWithoutVerifiedKeys)
        found.value = .unknown(reason: "timed out")
        try await waitFor { model.sshCheck == .unknown(reason: "timed out") }
        XCTAssertEqual(model.state, .running(hostname: "fake-host.trycloudflare.com"))
        XCTAssertTrue(model.runsWithoutVerifiedKeys)
        model.stop()
        found.value = passwords

        model.start()
        try await waitFor { model.state == .needsConfirmation(passwords) }
        model.startDespiteCheck()
        try await waitFor { model.state == .running(hostname: "fake-host.trycloudflare.com") }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(model.state, .running(hostname: "fake-host.trycloudflare.com"), "The user confirmed passwords")
        found.value = .acceptsNoCredential(user: "me")
        try await waitFor { if case .failed = model.state { true } else { false } }
    }

    /// The Remote Access status view's Start, Cancel, Start Anyway and Stop buttons drive the
    /// confirmation flow end to end.
    func testConfirmationViewButtonsCancelAndStartAnyway() async throws {
        let marker = directory.appendingPathComponent("ran-ui")
        let passwords = RemoteAccessSSHCheck.acceptsPasswords(user: "me", methods: ["password"])
        let model = makeModel(script: markedTunnel(marker), check: { passwords })
        defer { model.stop() }

        let host = NSHostingView(rootView: RemoteAccessStatusView(model: model)
            .environment(\.woolooTheme, WoolooTheme.named(WoolooTheme.fallbackID)!)
            .environment(\.woolooTypography, WoolooTypography())
            .frame(width: 480, height: 180))
        host.frame = NSRect(x: 0, y: 0, width: 480, height: 180)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "RemoteAccessConfirmTest-\(UUID().uuidString)"
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        let axWindow = try await AXTestHelper.waitForWindow(titled: window.title)
        let startButton = try await AXTestHelper.waitForButton(titled: "Start", in: axWindow)
        XCTAssertEqual(AXUIElementPerformAction(startButton, kAXPressAction as CFString), .success)
        try await waitFor { model.state == .needsConfirmation(passwords) }

        let cancelButton = try await AXTestHelper.waitForButton(titled: "Cancel", in: axWindow)
        _ = try await AXTestHelper.waitForButton(titled: "Start Anyway", in: axWindow)
        XCTAssertNil(AXTestHelper.findButton(titled: "Start", in: axWindow), "Start should be hidden while confirming")
        let confirmationTexts = AXTestHelper.texts(in: axWindow)
        XCTAssertTrue(confirmationTexts.contains { $0.contains("wooloo does not change sshd's sign-in methods") },
                      "Expected confirmation warning, got: \(confirmationTexts)")

        XCTAssertEqual(AXUIElementPerformAction(cancelButton, kAXPressAction as CFString), .success)
        try await waitFor { model.state == .stopped }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "Cancel must not launch cloudflared")

        let startAgain = try await AXTestHelper.waitForButton(titled: "Start", in: axWindow)
        XCTAssertEqual(AXUIElementPerformAction(startAgain, kAXPressAction as CFString), .success)
        try await waitFor { model.state == .needsConfirmation(passwords) }

        let startAnyway = try await AXTestHelper.waitForButton(titled: "Start Anyway", in: axWindow)
        XCTAssertEqual(AXUIElementPerformAction(startAnyway, kAXPressAction as CFString), .success)
        try await waitFor { model.state == .running(hostname: "fake-host.trycloudflare.com") }
        XCTAssertTrue(model.runsWithoutVerifiedKeys)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))

        let stopButton = try await AXTestHelper.waitForButton(titled: "Stop", in: axWindow)
        let runningTexts = AXTestHelper.texts(in: axWindow)
        XCTAssertTrue(runningTexts.contains { $0.contains("without verified key-only SSH") },
                      "Expected unverified warning in status, got: \(runningTexts)")

        XCTAssertEqual(AXUIElementPerformAction(stopButton, kAXPressAction as CFString), .success)
        try await waitFor { model.state == .stopped }
    }

    func testStartingDetailShowsRetryErrorWhileCloudflaredRetries() async throws {
        let model = makeModel(script: """
            echo "2026-10-07T14:09:27Z ERR failed to request quick Tunnel: 429 Too Many Requests" >&2
            exec sleep 30
            """)
        defer { model.stop() }
        model.start()
        try await waitFor {
            model.state == .starting
                && model.startingDetail == "cloudflared reported: failed to request quick Tunnel: 429 Too Many Requests"
        }
    }

    private static let registered = """
        echo "2026-10-07T14:09:27Z INF |  https://fake-host.trycloudflare.com  |" >&2
        echo "2026-10-07T14:09:28Z INF Registered tunnel connection connIndex=0" >&2
        """

    /// Show QR Now does not wait for the DNS, but it goes on asking, and says so until Cloudflare answers.
    func testShowQuickTunnelNowGoesOnAskingUntilTheAddressIsPublished() async throws {
        let polls = Locked(0), published = Locked(false)
        let model = makeModel(script: Self.registered + "\nexec sleep 30", isPublished: { _ in
            polls.withLock { $0 += 1 }
            return published.value
        }, dnsWaitLimit: .seconds(30), dnsPollInterval: .milliseconds(40))
        defer { model.stop() }
        model.start()
        try await waitFor { model.canShowQuickTunnelNow && polls.value >= 1 }
        XCTAssertTrue(model.startingDetail?.contains("fake-host.trycloudflare.com") == true)
        XCTAssertFalse(model.isAddressUnpublished)

        model.showQuickTunnelNow()
        XCTAssertEqual(model.state, .running(hostname: "fake-host.trycloudflare.com"))
        XCTAssertFalse(model.canShowQuickTunnelNow)
        XCTAssertNil(model.startingDetail)
        XCTAssertTrue(model.isAddressUnpublished)
        let asked = polls.value
        try await waitFor { polls.value >= asked + 2 }
        XCTAssertTrue(model.isAddressUnpublished)

        published.withLock { $0 = true }
        try await waitFor { !model.isAddressUnpublished }
        XCTAssertEqual(model.state, .running(hostname: "fake-host.trycloudflare.com"))
        let answered = polls.value
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(polls.value, answered, "It has its answer")
    }

    /// The same when the wait runs out.
    func testTheAddressIsStillAskedForAfterTheWait() async throws {
        let published = Locked(false)
        let model = makeModel(script: Self.registered + "\nexec sleep 30", isPublished: { _ in published.value },
                              dnsWaitLimit: .milliseconds(100), dnsPollInterval: .milliseconds(20))
        defer { model.stop() }
        model.start()
        try await waitFor { model.runningHostname != nil }
        XCTAssertTrue(model.isAddressUnpublished)
        published.withLock { $0 = true }
        try await waitFor { !model.isAddressUnpublished }
        XCTAssertEqual(model.state, .running(hostname: "fake-host.trycloudflare.com"))
    }

    /// A stop, an exit of cloudflared and a new start end the asking of a tunnel that is shown already; an answer that comes later writes
    /// nothing.
    func testAShownTunnelsQuestionEndsWithIt() async throws {
        // A late "no" writes only once the wait is over, so there it is short.
        for (ending, late) in [("stop", true), ("exit", true), ("exit", false), ("new start", true)] {
            let marker = directory.appendingPathComponent("exit-\(UUID().uuidString)")
            let polls = Locked(0), answers = DispatchSemaphore(value: 0)
            let model = makeModel(script: Self.registered + "\nwhile [ ! -e '\(marker.path)' ]; do sleep 0.05; done", isPublished: { _ in
                // The first answer is "no", at once; the second question hangs until the test lets it answer.
                if polls.withLock({ $0 += 1; return $0 }) == 2 { answers.wait(); return late }
                return false
            }, dnsWaitLimit: late ? .seconds(30) : .seconds(1), dnsPollInterval: .milliseconds(20))
            defer { model.stop() }
            model.start()
            try await waitFor { model.canShowQuickTunnelNow && polls.value == 2 }
            model.showQuickTunnelNow()
            XCTAssertTrue(model.isAddressUnpublished)
            switch ending {
            case "exit":
                try Data().write(to: marker)
                try await waitFor { if case .failed = model.state { true } else { false } }
            case "new start":
                model.stop()
                model.start()
                try await waitFor { model.canShowQuickTunnelNow }
            default: model.stop()
            }
            XCTAssertFalse(model.isAddressUnpublished, ending)
            let state = model.state
            if !late { try await Task.sleep(for: .milliseconds(1100)) }
            answers.signal()
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(model.state, state, ending)
            XCTAssertFalse(model.isAddressUnpublished, "\(ending), late \(late ? "yes" : "no")")
            if ending != "new start" { XCTAssertEqual(polls.value, 2, ending) }
        }
    }

    /// The zone's nameserver is looked up once, and again after a question to it failed. An address it does not know yet is no failure.
    func testAFailedNameserverIsForgotten() {
        struct NoAnswer: Error {}
        let zone = "\(UUID().uuidString.lowercased()).example"
        var asked: [String] = [], servers = ["ns1.\(zone).", "ns2.\(zone)."]
        func ask(_ answer: Result<String, Error>) -> Bool {
            RemoteAccessSystem.isPublished("host.\(zone)") { arguments in
                asked.append(arguments[0])
                if arguments[0] == "NS" { return Data("\(servers.removeFirst())\n".utf8) }
                return Data(try answer.get().utf8)
            }
        }
        XCTAssertFalse(ask(.success("")))
        XCTAssertFalse(ask(.success("")))
        XCTAssertEqual(asked, ["NS", "@ns1.\(zone).", "@ns1.\(zone)."])
        asked = []
        XCTAssertFalse(ask(.failure(NoAnswer())))
        XCTAssertTrue(ask(.success("104.16.0.1\n")))
        XCTAssertEqual(asked, ["@ns1.\(zone).", "NS", "@ns2.\(zone)."])
        servers = ["ns3.\(zone)."]
        XCTAssertFalse(ask(.success(";; connection timed out; no servers could be reached\n")), "dig's remark is no address")
        XCTAssertTrue(ask(.success("104.16.0.1\n")))
        XCTAssertEqual(asked.suffix(2), ["NS", "@ns3.\(zone)."])
    }

    func testStopCancelsInFlightDNSWait() async throws {
        let polls = Locked(0)
        let model = makeModel(script: """
            echo "2026-10-07T14:09:27Z INF |  https://fake-host.trycloudflare.com  |" >&2
            echo "2026-10-07T14:09:28Z INF Registered tunnel connection connIndex=0" >&2
            exec sleep 30
            """, isPublished: { _ in
                polls.withLock { $0 += 1 }
                return false
            }, dnsWaitLimit: .seconds(30), dnsPollInterval: .milliseconds(40))
        model.start()
        try await waitFor { model.canShowQuickTunnelNow && polls.value >= 1 }
        model.stop()
        XCTAssertEqual(model.state, .stopped)
        XCTAssertFalse(model.canShowQuickTunnelNow)
        XCTAssertNil(model.startingDetail)
        try await Task.sleep(for: .milliseconds(80))
        let countAfterStop = polls.value
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(polls.value, countAfterStop)
    }

    func testDNSWaitRespectsWallClockDeadlineWhenIsPublishedIsSlow() async throws {
        let polls = Locked(0)
        let model = makeModel(script: """
            echo "2026-10-07T14:09:27Z INF |  https://fake-host.trycloudflare.com  |" >&2
            echo "2026-10-07T14:09:28Z INF Registered tunnel connection connIndex=0" >&2
            exec sleep 30
            """, isPublished: { _ in
                polls.withLock { $0 += 1 }
                Thread.sleep(forTimeInterval: 0.12)
                return false
            }, dnsWaitLimit: .milliseconds(250), dnsPollInterval: .milliseconds(50))
        defer { model.stop() }
        let start = ContinuousClock.now
        model.start()
        try await waitFor({ model.state == .running(hostname: "fake-host.trycloudflare.com") }, timeout: 3)
        let elapsed = ContinuousClock.now - start
        XCTAssertLessThan(elapsed, .seconds(1.5))
        XCTAssertLessThanOrEqual(polls.value, 4)
    }

    // MARK: Helpers

    private var memoryTokens: RemoteAccessTokenStore {
        RemoteAccessTokenStore(load: { [unowned self] in token }, save: { [unowned self] in token = $0 })
    }

    private let keysOnly = RemoteAccessSSHCheck.keysOnly(user: "me", methods: ["publickey"])

    /// A fake `cloudflared` running `script`, and an SSH check answering `check`.
    private func makeModel(script: String,
                           check: @escaping @Sendable () -> RemoteAccessSSHCheck = {
                               .keysOnly(user: "me", methods: ["publickey"])
                           },
                           isPublished: @escaping @Sendable (String) -> Bool = { _ in true },
                           recheckInterval: Duration = .seconds(300),
                           dnsWaitLimit: Duration = .seconds(45),
                           dnsPollInterval: Duration = .seconds(2)) -> RemoteAccessModel {
        let url = directory.appendingPathComponent("cloudflared-\(UUID().uuidString)")
        try? ("#!/bin/sh\n" + script + "\n").write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return RemoteAccessModel(defaults: defaults, tokens: memoryTokens, executable: { url.path },
                                 isPublished: isPublished, checkSSHSignIn: check,
                                 recheckInterval: recheckInterval, dnsWaitLimit: dnsWaitLimit,
                                 dnsPollInterval: dnsPollInterval)
    }

    /// A fake `cloudflared` that leaves `marker` behind once it runs, then registers a quick tunnel.
    private func markedTunnel(_ marker: URL) -> String {
        """
        touch '\(marker.path)'
        echo "2026-10-07T14:09:27Z INF |  https://fake-host.trycloudflare.com  |" >&2
        echo "2026-10-07T14:09:28Z INF Registered tunnel connection connIndex=0" >&2
        exec sleep 30
        """
    }

    private func waitFor(_ condition: @escaping @MainActor () -> Bool, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("Timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
