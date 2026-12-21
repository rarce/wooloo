import Foundation

/// Installs herdr-core on a remote host or on this Mac, only when the user asks
/// (docs/proposals/herdr-core-backend.md, §8 and decision D3). Core releases have no signature
/// independent of the release server, so the SHA-256 of each build is pinned here, from the
/// release's manifest, and checked on the host before anything is installed. An existing core is never replaced: Core's own updater
/// (`hc update`) or the official app own it from then on.
enum HerdrCoreInstall {
    static let version = "0.1.23"

    struct Build: Equatable, Sendable {
        let url: String
        let sha256: String
    }

    /// `releases.herdr.dev/core/0.1.23/manifest.json`, by `uname` target.
    static let builds: [String: Build] = [
        "linux-x86_64": Build(url: "https://releases.herdr.dev/core/0.1.23/herdr-core-linux-x86_64.tar.gz",
                              sha256: "c2779a183d8dae5183e08a3492b7fcb24e95d5da26386428365a884a9c02066d"),
        "linux-aarch64": Build(url: "https://releases.herdr.dev/core/0.1.23/herdr-core-linux-aarch64.tar.gz",
                               sha256: "7ea2d4a3ed1d5b8b93331f72666aabf6e219dc73c1791a84ab4ff4a6ef93483d"),
        "macos-x86_64": Build(url: "https://releases.herdr.dev/core/0.1.23/herdr-core-macos-x86_64.tar.gz",
                              sha256: "e0fb56a1ed6209bfff082ad78344e2b5847fbe3122db55df355d5bbb4c2a8e33"),
        "macos-aarch64": Build(url: "https://releases.herdr.dev/core/0.1.23/herdr-core-macos-aarch64.tar.gz",
                               sha256: "42627cb9328d181b80aaa82f64e4f404fd7df12f9f8c723269d7208d5ea76d09"),
    ]

    /// The code signature herdr.dev/core's installer requires of `Herdr Core.app` on a Mac.
    static let macRequirement =
        #"=identifier "dev.herdr.core" and anchor apple generic and certificate leaf[subject.OU] = "2W9652Q7QR""#

    static let presentMarker = "wooloo-core-present"
    static let installedMarker = "wooloo-core-installed"

    enum Outcome: Equatable, Sendable {
        /// A core was already there; nothing was changed.
        case present(String)
        case installed(String)
    }

    /// The script run on the host with `/bin/sh`. It looks for a core where the connection does,
    /// and stops if one is there. Otherwise it downloads the pinned build for the host's
    /// platform with curl or wget and checks its hash. It installs `~/.local/bin/herdr-core`,
    /// and `hc` beside it unless some `hc` already exists (some window managers ship one). On a
    /// Mac it installs the signed `Herdr Core.app` from the archive as the official installer
    /// does, so launchd starts the core, and refuses an archive whose app is not signed by Herdr.
    static var script: String {
        let cases = builds.keys.sorted().map { target -> String in
            let build = builds[target]!
            return "    \(target)) url=\(WorkspaceFiles.quote(build.url)); want=\(build.sha256) ;;"
        }.joined(separator: "\n")
        let discovery = HerdrRemoteBridge.coreDiscoveryScript
            .replacingOccurrences(of: """
                if [ -z "$h" ]; then
                    printf '%s\\n' 'herdr-core (hc) is not installed on this host' >&2
                    exit 127
                fi
                """, with: "")
        return """
        set -u
        \(discovery)
        if [ -n "$h" ]; then
            printf '%s %s\\n' \(presentMarker) "$h"
            exit 0
        fi
        fail() { printf 'herdr-core install: %s\\n' "$*" >&2; exit 1; }
        case "$(uname -s)" in
            Linux) os=linux ;;
            Darwin) os=macos ;;
            *) fail "herdr-core runs on Linux and macOS only" ;;
        esac
        case "$(uname -m)" in
            x86_64 | amd64) arch=x86_64 ;;
            arm64 | aarch64) arch=aarch64 ;;
            *) fail "no herdr-core build for $(uname -m)" ;;
        esac
        case "$os-$arch" in
        \(cases)
            *) fail "no herdr-core build for $os-$arch" ;;
        esac
        command -v tar >/dev/null 2>&1 || fail "needs tar"
        tmp=$(mktemp -d) || fail "cannot create a temporary directory"
        trap 'rm -rf "$tmp"' EXIT
        # The download ends well before wooloo's own timeout, which stops only this shell.
        if command -v curl >/dev/null 2>&1; then
            curl -fsSL --connect-timeout 15 --max-time 150 "$url" -o "$tmp/hc.tar.gz" || fail "download failed: $url"
        elif command -v wget >/dev/null 2>&1; then
            wget -q --timeout=30 --tries=1 -O "$tmp/hc.tar.gz" "$url" || fail "download failed: $url"
        else
            fail "needs curl or wget"
        fi
        if command -v sha256sum >/dev/null 2>&1; then got=$(sha256sum "$tmp/hc.tar.gz" | cut -d' ' -f1)
        elif command -v shasum >/dev/null 2>&1; then got=$(shasum -a 256 "$tmp/hc.tar.gz" | cut -d' ' -f1)
        else fail "needs sha256sum or shasum"; fi
        [ "$got" = "$want" ] || fail "the download does not match the checksum wooloo pins; nothing was installed"
        tar -xzf "$tmp/hc.tar.gz" -C "$tmp" || fail "cannot unpack the download"
        [ -f "$tmp/herdr-core" ] || fail "the archive has no herdr-core"
        bin="$HOME/.local/bin"
        mkdir -p "$bin" || fail "cannot create $bin"
        [ ! -e "$bin/herdr-core" ] || fail "$bin/herdr-core already exists; nothing was replaced"
        app="$tmp/Herdr Core.app"
        if [ "$os" = macos ] && [ "$(id -u)" != 0 ] && [ -x "$app/Contents/MacOS/herdr-core" ]; then
            /usr/bin/codesign --verify --strict -R \(WorkspaceFiles.quote(macRequirement)) "$app" \\
                || fail "the download is not a signed Herdr release; nothing was installed"
            "$app/Contents/MacOS/herdr-core" --version >/dev/null 2>&1 \\
                || fail "the downloaded herdr-core does not run on this host"
            # HC_INSTALL_DIR would move hc's links elsewhere; they go where this script looks.
            HC_INSTALL_DIR="$bin" "$app/Contents/MacOS/herdr-core" --hc-install-bundle \\
                "$app/Contents/MacOS/herdr-core" "$bin/herdr-core" >/dev/null || fail "installing Herdr Core.app failed"
            [ -x "$bin/herdr-core" ] || fail "Herdr Core.app did not install $bin/herdr-core"
        else
            cp "$tmp/herdr-core" "$bin/herdr-core.wooloo-staged" && chmod 755 "$bin/herdr-core.wooloo-staged" \\
                || fail "cannot write $bin"
            "$bin/herdr-core.wooloo-staged" --version >/dev/null 2>&1 \\
                || { rm -f "$bin/herdr-core.wooloo-staged"; fail "the downloaded herdr-core does not run on this host"; }
            mv "$bin/herdr-core.wooloo-staged" "$bin/herdr-core" || fail "cannot install $bin/herdr-core"
        fi
        if ! command -v hc >/dev/null 2>&1 && [ ! -e "$bin/hc" ]; then ln -s herdr-core "$bin/hc"; fi
        printf '%s %s\\n' \(installedMarker) "$bin/herdr-core"
        """
    }

    /// What the script reported on its last line.
    static func outcome(of output: String) -> Outcome? {
        guard let line = output.split(whereSeparator: \.isNewline).last.map(String.init) else { return nil }
        if line.hasPrefix(presentMarker + " ") { return .present(String(line.dropFirst(presentMarker.count + 1))) }
        if line.hasPrefix(installedMarker + " ") { return .installed(String(line.dropFirst(installedMarker.count + 1))) }
        return nil
    }

    /// Runs the install on this Mac; call it inside `WorkspaceFiles.blocking(on: nil)`. Tests
    /// pass `environment` to install into a temporary home.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func installLocally(environment: [String: String] = [:]) throws -> Outcome {
        let data = try WorkspaceFiles.run("/bin/sh", ["-c", script], environment: environment, limit: 64_000,
                                          timeout: 180, label: "herdr-core install")
        guard let outcome = outcome(of: String(decoding: data, as: UTF8.self)) else {
            throw WorkspaceFileError.message("The herdr-core install did not finish.")
        }
        return outcome
    }

    /// Runs the install on `machine` over wooloo's SSH; call it inside `WorkspaceFiles.blocking(on:)`.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func install(on machine: HerdrMachineProfile) throws -> Outcome {
        let data = try WorkspaceFiles.ssh(machine, "/bin/sh -c " + WorkspaceFiles.quote(script), limit: 64_000,
                                          timeout: 180, label: "herdr-core install")
        guard let outcome = outcome(of: String(decoding: data, as: UTF8.self)) else {
            throw WorkspaceFileError.message("The herdr-core install did not finish.")
        }
        return outcome
    }
}
