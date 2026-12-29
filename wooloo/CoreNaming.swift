import Foundation

// How the Herdr app names automatic Spaces and unnamed tabs, so both show the same names on one
// core. Ported to Swift and changed for wooloo from herdr-app (Apache-2.0, Vendor/HerdrApp/LICENSE) at
// https://github.com/herdrdev/herdr-app/tree/97a21d50a1d0a2aaab85bc3d80c6612352cf8e45:
// `folder_name` and `space_name` (src/model.rs), `programs.rs` with defaults/programs.json, the
// tabs mod's `label` (defaults/mods/tabs/main.js) and `shown_title` (src/terminal.rs).

/// The home folder and Git checkouts of the machine a core runs on.
struct CoreFolders: Sendable {
    /// Nil while unknown.
    var home: @Sendable () -> String?
    /// The top of the checkout holding a folder; nil outside one, or while unknown.
    var top: @Sendable (String) -> String?
    /// Counts the answers that arrived late, so names are drawn again.
    var version: @Sendable () -> Int = { 0 }
    /// Whether a folder is there; nil while unknown, as on an SSH machine, where the core is
    /// left to refuse it.
    var exists: @Sendable (String) -> Bool? = { _ in nil }

    static let local = CoreFolders(home: { NSHomeDirectory() },
                                   top: { CoreFolders.checkoutTop(of: $0, home: NSHomeDirectory()) },
                                   exists: { path in
                                       var isFolder: ObjCBool = false
                                       return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
                                           && isFolder.boolValue
                                   })

    /// Asks an SSH machine in the background; a folder is named after itself until it answers.
    static func remote(_ machine: HerdrMachineProfile) -> CoreFolders {
        let folders = RemoteCoreFolders(machine)
        return CoreFolders(home: { folders.home }, top: { folders.top(of: $0) }, version: { folders.version })
    }

    /// The nearest folder with a `.git`, a directory or a worktree's file. The app does not ask
    /// Git about the home folder itself.
    static func checkoutTop(of folder: String, home: String) -> String? {
        guard folder != home else { return nil }
        var path = folder
        while !FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git")) {
            let parent = (path as NSString).deletingLastPathComponent
            guard !parent.isEmpty, parent != path else { return nil }
            path = parent
        }
        return path
    }
}

private final class RemoteCoreFolders: @unchecked Sendable {
    private static let freshness: TimeInterval = 60
    /// A folder nothing has asked about for this long is forgotten.
    private static let forgetAfter: TimeInterval = 300
    private let machine: HerdrMachineProfile
    private let lock = NSLock()
    private var homeFolder: String?
    private var answers: [String: (top: String?, at: Date, used: Date)] = [:]
    private var asking: Set<String> = []
    private var arrivals = 0

    init(_ machine: HerdrMachineProfile) { self.machine = machine }

    var home: String? { lock.withLock { homeFolder } }
    var version: Int { lock.withLock { arrivals } }

    func top(of folder: String) -> String? {
        let (top, ask) = lock.withLock { () -> (String?, Bool) in
            answers[folder]?.used = Date()
            let answer = answers[folder]
            let stale = answer.map { Date().timeIntervalSince($0.at) > Self.freshness } ?? true
            return (answer?.top, stale && asking.insert(folder).inserted)
        }
        if ask { Task.detached { await self.fetch(folder) } }
        return top
    }

    private func fetch(_ folder: String) async {
        let machine = self.machine
        let quoted = WorkspaceFiles.quote(folder)
        let script = "printf '%s\\n' \"$HOME\"; [ \(quoted) = \"$HOME\" ] "
            + "|| git -C \(quoted) rev-parse --show-toplevel 2>/dev/null; true"
        let output = try? await WorkspaceFiles.blocking(on: machine) {
            try WorkspaceFiles.remoteOutput(machine, script: script, label: "git rev-parse")
        }
        let lines = output.map { String(decoding: $0, as: UTF8.self).split(separator: "\n").map(String.init) }
        lock.withLock {
            asking.remove(folder)
            // A command that failed keeps what was known, and is asked again later.
            let now = Date()
            // Pruned as an answer arrives, after the redraw that asked has used its folders.
            defer { answers = answers.filter { now.timeIntervalSince($0.value.used) < Self.forgetAfter } }
            guard let lines else {
                answers[folder] = (answers[folder]?.top, now, now)
                return
            }
            let home = lines.first
            let top = lines.dropFirst().first
            if let home, home != homeFolder { homeFolder = home; arrivals += 1 }
            if top != answers[folder]?.top { arrivals += 1 }
            answers[folder] = (top, now, now)
        }
    }
}

/// What a terminal runs, named as the app names it.
struct CoreProgram: Equatable {
    let key: String
    let name: String
    /// Only a program that reports itself is an agent.
    var isAgent = false

    /// From the agent's own report, else the foreground command, else the one it started with.
    init(_ terminal: CoreTerminal) {
        let running = terminal.foreground?.argv ?? []
        self = Self.resolve(app: terminal.status?.app, argv: running.isEmpty ? terminal.argv : running)
    }

    private init(key: String, name: String, isAgent: Bool = false) {
        self.key = key
        self.name = name
        self.isAgent = isAgent
    }

    static func resolve(app: String?, argv: [String]) -> CoreProgram {
        if let app, !app.isEmpty {
            guard let key = find(app) else { return CoreProgram(key: "agent", name: app, isAgent: true) }
            return CoreProgram(key: key, name: names[key] ?? key, isAgent: true)
        }
        // The app starts commands in a shell: `zsh -ic '"$@"; exec "$0" -i' zsh <cmd>…`, or fish's form.
        if argv.count > 4, shells.contains(base(argv[0])), argv[1].hasPrefix("-"), argv[1].hasSuffix("c"),
           argv[2].contains("\"$@\"") || argv[2] == "command $argv[2..]; exec $argv[1] -i"
            || argv[2] == "command $argv[2..]; exec $argv[1] -li" {
            return resolve(app: nil, argv: Array(argv.dropFirst(4)))
        }
        guard let first = argv.first.map(base) else { return CoreProgram(key: "shell", name: "Shell") }
        // `node …/vite.js dev`, `npx vite`, `uv run pytest`: the program they run, when it's known.
        if interpreters.contains(first) {
            for argument in argv.dropFirst() where !argument.hasPrefix("-") {
                let file = base(argument)
                let stem = [".js", ".mjs", ".cjs", ".ts", ".py", ".rb"].first(where: { file.hasSuffix($0) })
                    .map { String(file.dropLast($0.count)) } ?? file
                if let key = find(stem), !interpreters.contains(key) {
                    return CoreProgram(key: key, name: names[key] ?? key)
                }
            }
        }
        if let key = find(first) { return CoreProgram(key: key, name: names[key] ?? key) }
        return CoreProgram(key: shells.contains(first) ? "shell" : "program", name: first)
    }

    private static func find(_ name: String) -> String? {
        let lower = name.lowercased()
        // Cursor's command is `agent`, which the generic `agent` entry gives way to.
        if lower != "agent", names[lower] != nil { return lower }
        return aliases[lower]
    }

    private static func base(_ path: String) -> String {
        let last = path.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" }).last
        var name = (last ?? Substring(path)).drop { $0 == "-" }
        if name.lowercased().hasSuffix(".exe") { name = name.dropLast(4) }
        return String(name)
    }

    private static let shells: Set<String> = [
        "zsh", "bash", "fish", "sh", "dash", "nu", "pwsh", "powershell", "cmd", "elvish", "xonsh", "tcsh",
        "csh", "ksh", "ion",
    ]
    private static let interpreters: Set<String> = [
        "node", "bun", "bunx", "deno", "python", "python3", "npx", "pnpm", "yarn", "uv", "uvx", "ruby",
        "bundle", "env", "sudo", "nice", "time", "watch", "nodemon",
    ]
    private static let names: [String: String] = [
        "claude": "Claude Code", "codex": "Codex", "pi": "Pi", "pig": "PiG", "opencode": "OpenCode",
        "cursor": "Cursor", "copilot": "Copilot", "amp": "Amp", "grok": "Grok", "dsh-tui": "DeepSeek Harness",
        "goose": "goose", "antigravity": "Antigravity", "kimi": "Kimi", "kiro": "Kiro", "hermes": "Hermes",
        "mastracode": "Mastra Code", "qoder": "Qoder", "muse": "Muse", "crush": "Crush",
        "command-code": "Command Code", "prime-agent": "Prime", "gemini": "Gemini", "ollama": "Ollama",
        "omp": "oh-my-pi", "agent": "Agent", "shell": "Shell", "program": "Program", "vim": "Vim",
        "nvim": "Neovim", "hx": "Helix", "emacs": "Emacs", "nano": "nano", "less": "Pager",
        "lazygit": "Git Changes", "git": "Git", "gh": "GitHub", "glab": "GitLab", "htop": "Activity",
        "ssh": "SSH", "tmux": "tmux", "rg": "Search", "curl": "curl", "ffmpeg": "FFmpeg", "make": "Make",
        "cmake": "CMake", "jupyter": "Jupyter", "node": "Node", "bun": "Bun", "deno": "Deno",
        "python": "Python", "uv": "uv", "poetry": "Poetry", "ruby": "Ruby", "go": "Go", "cargo": "Cargo",
        "java": "Java", "gradle": "Gradle", "mvn": "Maven", "dotnet": ".NET", "php": "PHP",
        "composer": "Composer", "iex": "Elixir", "erl": "Erlang", "ghci": "Haskell", "ocaml": "OCaml",
        "zig": "Zig", "swift": "Swift", "kotlin": "Kotlin", "scala": "Scala", "lua": "Lua", "perl": "Perl",
        "r": "R", "julia": "Julia", "dart": "Dart", "flutter": "Flutter", "tsc": "TypeScript", "npm": "npm",
        "pnpm": "pnpm", "yarn": "Yarn", "vite": "Vite", "next": "Next.js", "astro": "Astro", "nuxt": "Nuxt",
        "turbo": "Turborepo", "webpack": "webpack", "esbuild": "esbuild", "vitest": "Vitest", "jest": "Jest",
        "pytest": "pytest", "eslint": "ESLint", "prettier": "Prettier", "biome": "Biome", "ruff": "Ruff",
        "expo": "Expo", "tauri": "Tauri", "electron": "Electron", "prisma": "Prisma", "supabase": "Supabase",
        "django-admin": "Django", "flask": "Flask", "fastapi": "FastAPI", "psql": "PostgreSQL",
        "mysql": "MySQL", "sqlite3": "SQLite", "redis-cli": "Redis", "mongosh": "MongoDB", "docker": "Docker",
        "podman": "Podman", "kubectl": "Kubernetes", "helm": "Helm", "terraform": "Terraform",
        "ansible": "Ansible", "gcloud": "Google Cloud", "vercel": "Vercel", "netlify": "Netlify",
        "wrangler": "Cloudflare", "fly": "Fly.io", "caddy": "Caddy", "nginx": "nginx", "nix": "Nix",
        "brew": "Homebrew", "apt": "apt", "dnf": "dnf", "pacman": "pacman",
    ]
    private static let aliases: [String: String] = [
        "claude-code": "claude", "agent": "cursor", "cursor-agent": "cursor", "github-copilot": "copilot",
        "grok-build": "grok", "agy": "antigravity", "kimi-code": "kimi", "kimicodecli": "kimi",
        "kiro-cli": "kiro", "qodercli": "qoder", "oh-my-pi": "omp", "vi": "vim", "view": "vim", "helix": "hx",
        "more": "less", "man": "less", "bat": "less", "gitui": "lazygit", "tig": "lazygit", "btop": "htop",
        "top": "htop", "btm": "htop", "glances": "htop", "mosh": "ssh", "et": "ssh", "zellij": "tmux",
        "screen": "tmux", "grep": "rg", "fzf": "rg", "fd": "rg", "find": "rg", "wget": "curl", "http": "curl",
        "httpie": "curl", "xh": "curl", "just": "make", "ninja": "make", "bunx": "bun", "python3": "python",
        "ipython": "python", "pip": "python", "pip3": "python", "uvx": "uv", "irb": "ruby", "bundle": "ruby",
        "gem": "ruby", "rails": "ruby", "rustc": "cargo", "rustup": "cargo", "javac": "java", "jshell": "java",
        "gradlew": "gradle", "mvnw": "mvn", "artisan": "php", "elixir": "iex", "mix": "iex", "ghc": "ghci",
        "stack": "ghci", "cabal": "ghci", "utop": "ocaml", "dune": "ocaml", "opam": "ocaml",
        "kotlinc": "kotlin", "sbt": "scala", "luajit": "lua", "rscript": "r", "tsx": "tsc", "ts-node": "tsc",
        "npx": "npm", "nuxi": "nuxt", "postgres": "psql", "mariadb": "mysql", "sqlite": "sqlite3",
        "redis-server": "redis-cli", "mongo": "mongosh", "docker-compose": "docker", "lazydocker": "docker",
        "k9s": "kubectl", "minikube": "kubectl", "kind": "kubectl", "tofu": "terraform",
        "ansible-playbook": "ansible", "flyctl": "fly", "nix-shell": "nix", "nixos-rebuild": "nix",
        "apt-get": "apt", "dpkg": "apt", "rpm-ostree": "dnf", "yay": "pacman", "paru": "pacman",
    ]
}

enum CoreNaming {
    /// A folder's name: `~` for home or no folder, and a root as it is.
    static func folderName(_ full: String, home: String?) -> String {
        func trimmed(_ path: String) -> Substring {
            var path = Substring(path)
            while path.last == "/" || path.last == "\\" { path = path.dropLast() }
            return path
        }
        let path = trimmed(full)
        if full.isEmpty || home.map(trimmed) == path { return "~" }
        if path.isEmpty { return String(full.prefix(1)) }
        return String(path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? path)
    }

    /// An automatic Space's name: the checkout holding its first terminal, else that terminal's
    /// folder, else the Space's.
    static func spaceName(first: CoreTerminal?, folder: String?, folders: CoreFolders) -> String {
        // Another machine's terminal (`box/t7`): its folders are not this machine's to read.
        let elsewhere = first?.address.contains("/") == true
        let directory = first.map(\.currentDirectory).flatMap { $0.hasPrefix("/") ? $0 : nil }
        let top = directory.map { elsewhere ? $0 : folders.top($0) ?? $0 }
        return folderName(top ?? folder ?? "", home: elsewhere ? nil : folders.home())
    }

    /// A tab's label, as the app's tab bar shows it: its name, else the program; and for an agent
    /// its title, when that says more than the program's name does.
    static func tabLabel(name: String?, terminals: [CoreTerminal]) -> String {
        guard let lead = terminals.first(where: { CoreProgram($0).isAgent }) ?? terminals.first else {
            return name ?? "Terminal"
        }
        let program = CoreProgram(lead)
        let base = name ?? program.name
        guard program.isAgent, name == nil || name == program.name else { return base }
        return topic(of: lead) ?? base
    }

    /// What an agent's terminal title says of its work; nil when it only names the program or its folder.
    static func topic(of terminal: CoreTerminal) -> String? {
        topic(of: terminal.title, program: CoreProgram(terminal), address: terminal.address)
    }

    static func topic(of title: String?, program: CoreProgram, address: String? = nil) -> String? {
        let title = shownTitle(title ?? "")
        let live = title
            .replacingOccurrences(of: "^[^\\p{L}\\p{N}\\p{Ps}\\p{Pi}]+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "^\\[ [!.] \\] ", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isPath = title.replacingOccurrences(of: "^[^\\p{L}\\p{N}~/]+", with: "", options: .regularExpression)
            .range(of: "^[~/]|^[A-Za-z]:\\\\", options: .regularExpression) != nil
        let telling = !live.isEmpty && live != address && live != program.name && !isPath
            && !live.contains("@") && live.lowercased() != program.key
        return telling ? live : nil
    }

    /// A title without the frame an agent spins at its start.
    static func shownTitle(_ title: String) -> String {
        func braille(_ scalar: Unicode.Scalar) -> Bool { (0x2800...0x28ff).contains(scalar.value) }
        func spinner(_ scalar: Unicode.Scalar) -> Bool {
            braille(scalar) || [0xb7, 0x2722, 0x2733, 0x2736, 0x273b, 0x273d].contains(scalar.value)
                || (0x25d0...0x25d3).contains(scalar.value)
        }
        let scalars = title.unicodeScalars
        let rest = scalars.drop { spinner($0) || $0.properties.isWhitespace }
        let lead = scalars[scalars.startIndex..<rest.startIndex]
        if !rest.isEmpty, lead.contains(where: spinner), lead.last?.properties.isWhitespace == true {
            return String(rest)
        }
        let words = title.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard words.count >= 2, !words[0].isEmpty, words[0].unicodeScalars.count <= 3,
              !words[0].unicodeScalars.allSatisfy(braille),
              !words[1].isEmpty, words[1].unicodeScalars.allSatisfy(braille) else { return title }
        let tail = words.count == 3 ? words[2].drop(while: { $0.isWhitespace }) : ""
        return tail.isEmpty ? String(words[0]) : "\(words[0]) \(tail)"
    }
}
