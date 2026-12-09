import Foundation

/// A meter of the HOST section that opens a flame graph of what it measures.
enum HostMetric: String, CaseIterable, Identifiable, Sendable {
    case cpu, memory, disk, gpu

    var id: String { rawValue }

    /// The meter's own label.
    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "MEM"
        case .disk: return "DISK"
        case .gpu: return "GPU"
        }
    }

    var accessibilityAction: String { "Show \(title) details" }

    /// Reads `value` in the metric's unit: a share of one core or GPU, or bytes.
    func format(_ value: Double) -> String {
        switch self {
        case .cpu: return value < 10 ? String(format: "%.1f%%", value) : String(format: "%.0f%%", value)
        case .gpu: return String(format: "%.0f%%", value)
        case .memory, .disk: return HostStats.bytesText(UInt64(max(0, value)))
        }
    }

    /// "12.3%" for a share of the whole graph; "<0.1%" for a sliver.
    static func percent(_ fraction: Double) -> String {
        fraction > 0 && fraction < 0.001 ? "<0.1%" : String(format: "%.1f%%", fraction * 100)
    }
}

/// One frame of a flame graph: a process, a folder or a GPU, and what lies under it.
/// `value` includes the children's, so `value == selfValue + children.sum`.
struct FlameNode: Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    /// What names it exactly: a pid and path, or a folder's path.
    var detail: String
    var value: Double
    var selfValue: Double
    var children: [FlameNode]
    /// Stands for the frames too small to draw, folded together.
    var isOther = false

    init(id: String, name: String, detail: String = "", value: Double, selfValue: Double? = nil,
         children: [FlameNode] = [], isOther: Bool = false) {
        self.id = id
        self.name = name
        self.detail = detail
        self.value = value
        self.selfValue = selfValue ?? value - children.reduce(0) { $0 + $1.value }
        self.children = children
        self.isOther = isOther
    }

    /// Largest first, then by name, so a layout does not shuffle between readings.
    static func order(_ nodes: [FlameNode]) -> [FlameNode] {
        nodes.sorted { ($0.value, $1.name, $1.id) > ($1.value, $0.name, $0.id) }
    }

    /// The node `path` leads to, as the ids of the children to follow from here, and the part of
    /// the path that exists; a zoom survives a reading that lacks its frame by going up.
    func resolve(_ path: [String]) -> (nodes: [FlameNode], path: [String]) {
        var chain = [self]
        var valid: [String] = []
        for id in path {
            guard let next = chain[chain.count - 1].children.first(where: { $0.id == id && !$0.isOther }) else { break }
            chain.append(next)
            valid.append(id)
        }
        return (chain, valid)
    }
}

/// One drawn frame: where it sits, from 0 to 1 of the width of the graph's root.
struct FlameFrame: Equatable, Identifiable {
    let id: String
    let depth: Int
    let x: Double
    let width: Double
    let name: String
    let detail: String
    let value: Double
    /// Its share of the whole graph, not of the zoomed root.
    let fractionOfTotal: Double
    let isOther: Bool
    /// The ids from the zoomed root's child down to this frame, to zoom into it.
    let path: [String]
    let hasChildren: Bool

    var canZoom: Bool { hasChildren && !isOther }
}

enum FlameLayout {
    /// Frames of `root` and the levels below it, root first and each level left to right, widths
    /// in proportion to value. A frame's children are laid side by side from its left edge, so
    /// their widths and the part of its own value (`selfValue`, left empty at the end) sum to
    /// its width. Children under `foldBelow` of the root, and everything past `maxDepth`
    /// levels, are not drawn separately: the first are folded into one "other" frame.
    /// `total` is the whole graph's value when `root` is a zoomed part of it.
    static func frames(for root: FlameNode, total: Double? = nil, maxDepth: Int = 14,
                       foldBelow: Double = 0.005) -> [FlameFrame] {
        guard root.value > 0 else { return [] }
        let total = max(total ?? root.value, root.value)
        let threshold = root.value * foldBelow
        var frames: [FlameFrame] = []
        var queue: [(node: FlameNode, depth: Int, x: Double, width: Double, path: [String])] = [(root, 0, 0, 1, [])]
        var index = 0
        while index < queue.count {
            let (node, depth, x, width, path) = queue[index]
            index += 1
            frames.append(FlameFrame(id: node.id, depth: depth, x: x, width: width, name: node.name, detail: node.detail,
                                     value: node.value, fractionOfTotal: node.value / total, isOther: node.isOther,
                                     path: path, hasChildren: !node.children.isEmpty))
            guard depth < maxDepth, node.value > 0, !node.isOther else { continue }
            var cursor = x
            for child in folded(node.children, below: threshold, parent: node.id) {
                let childWidth = width * child.value / node.value
                queue.append((child, depth + 1, cursor, childWidth, child.isOther ? path : path + [child.id]))
                cursor += childWidth
            }
        }
        return frames
    }

    /// `children` without those under `threshold`, which become one "other" node at the end.
    static func folded(_ children: [FlameNode], below threshold: Double, parent: String) -> [FlameNode] {
        let ordered = FlameNode.order(children)
        let small = ordered.filter { $0.value < threshold }
        guard !small.isEmpty else { return ordered }
        let other = FlameNode(id: parent + "/other", name: "other (\(small.count))",
                              detail: small.count == 1 ? "1 smaller item" : "\(small.count) smaller items",
                              value: small.reduce(0) { $0 + $1.value }, selfValue: 0,
                              children: small, isOther: true)
        return ordered.filter { $0.value >= threshold } + [other]
    }

    /// The frame under a point at `x` (0...1 across the graph) in row `depth`.
    static func frame(atX x: Double, depth: Int, in frames: [FlameFrame]) -> FlameFrame? {
        frames.first { $0.depth == depth && x >= $0.x && x < $0.x + $0.width }
    }
}

/// A row of the ranked list under a flame graph.
struct FlameEntry: Equatable, Identifiable {
    let id: String
    let name: String
    let detail: String
    let value: Double
    let fractionOfTotal: Double
}

extension FlameNode {
    /// The `count` frames at or under this one holding the most on their own (`selfValue`),
    /// largest first. Not by inclusive value, which would rank every parent above its children.
    func top(_ count: Int, total: Double? = nil) -> [FlameEntry] {
        let total = max(total ?? value, 1e-9)
        var found: [FlameEntry] = []
        var stack = [self]
        while let node = stack.popLast() {
            if node.selfValue > 0 {
                found.append(FlameEntry(id: node.id, name: node.name, detail: node.detail, value: node.selfValue,
                                        fractionOfTotal: node.selfValue / total))
            }
            stack.append(contentsOf: node.children)
        }
        found.sort { ($0.value, $1.name, $1.id) > ($1.value, $0.name, $0.id) }
        return Array(found.prefix(count))
    }
}

// MARK: Processes

/// A process of a host and what it uses on its own, not counting its children.
struct HostProcess: Equatable, Sendable {
    var pid: Int
    var ppid: Int
    var name: String
    var path: String?
    /// Share of one core, so 100 is a busy core and a host of eight cores can reach 800.
    var cpu: Double
    var rss: UInt64
    /// Share of a GPU's multiprocessors, from `nvidia-smi pmon`.
    var gpu: Double = 0
}

struct HostProcessReading: Equatable, Sendable {
    var processes: [HostProcess]
    /// pid → GPU use, when the host reported per-process GPU usage; nil when it cannot.
    var gpuUsage: [Int: Double]?
    /// Names `nvidia-smi` gave to GPU processes, for those the process list lacks.
    var gpuNames: [Int: String] = [:]
}

enum HostProcessList {
    /// Prints what the parser reads: on Linux two snapshots of every `/proc/<pid>/stat`, half a
    /// second apart, since `ps`'s %cpu there is an average over the process's life; on macOS
    /// `ps`. With `includeGPU`, NVIDIA's per-process usage too. Each snapshot line is cut down on
    /// the host to `<A|B> pid ppid utime stime rss comm`: the name comes last, taken between the
    /// first "(" and the last ")" of the line, so spaces and parentheses in it do no harm.
    static func script(includeGPU: Bool) -> String {
        """
        LC_ALL=C; export LC_ALL
        if [ -r /proc/stat ]; then
          snap() {
            cat /proc/[0-9]*/stat 2>/dev/null | awk -v tag="$1" '{
              o = index($0, "("); c = 0
              for (k = length($0); k > o; k--) if (substr($0, k, 1) == ")") { c = k; break }
              if (o == 0 || c == 0) next
              if (split(substr($0, c + 2), f, " ") < 22) next
              print tag, substr($0, 1, o - 2), f[2], f[12], f[13], f[22], substr($0, o + 1, c - o - 1)
            }'
          }
          echo "kind=linux"
          echo "clk=$(getconf CLK_TCK)"
          echo "page=$(getconf PAGESIZE)"
          echo "t0=$(cut -d ' ' -f 1 /proc/uptime)"
          snap A
          sleep 0.5
          echo "t1=$(cut -d ' ' -f 1 /proc/uptime)"
          snap B
        else
          echo "kind=darwin"
          ps -A -o pid=,ppid=,pcpu=,rss=,comm= | sed 's/^/P /'
        fi
        """ + (includeGPU ? """

        if command -v nvidia-smi >/dev/null 2>&1; then
          echo "gpu=pmon"
          nvidia-smi pmon -c 1 -s u 2>/dev/null | sed 's/^/G /'
        fi
        """ : "") + "\nexit 0\n"
    }

    private struct StatEntry {
        var pid: Int
        var ppid: Int
        var name: String
        var ticks: UInt64
        var rssPages: UInt64
    }

    /// One snapshot line the script printed: `pid ppid utime stime rss name`, the name last and
    /// with whatever spaces it holds.
    private static func parseStat(_ line: Substring) -> StatEntry? {
        let fields = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
        guard fields.count >= 5, let pid = Int(fields[0]), let ppid = Int(fields[1]), let user = UInt64(fields[2]),
              let system = UInt64(fields[3]), let rss = Int64(fields[4]) else { return nil }
        let name = fields.count > 5 ? String(fields[5]) : ""
        return StatEntry(pid: pid, ppid: ppid, name: name.isEmpty ? "pid \(pid)" : name,
                         ticks: user + system, rssPages: UInt64(max(0, rss)))
    }

    /// One line of `ps -o pid=,ppid=,pcpu=,rss=,comm=`; the command comes last, with its spaces.
    private static func psLine(_ line: Substring) -> HostProcess? {
        let fields = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
        guard fields.count == 5, let pid = Int(fields[0]), let ppid = Int(fields[1]), let cpu = Double(fields[2]),
              cpu.isFinite, let rss = UInt64(fields[3]) else { return nil }
        let command = fields[4].trimmingCharacters(in: .whitespaces)
        let name = (command as NSString).lastPathComponent
        return HostProcess(pid: pid, ppid: ppid, name: name.isEmpty ? command : name,
                           path: command.hasPrefix("/") ? command : nil, cpu: max(0, cpu), rss: rss * 1024)
    }

    /// `nvidia-smi pmon` rows: `gpu pid type sm mem enc dec … command`, with `#` for headings
    /// and `-` for what a process does not use. A process on several GPUs counts for the sum.
    static func parseGPUProcesses(_ lines: [Substring]) -> (usage: [Int: Double], names: [Int: String]) {
        var usage: [Int: Double] = [:]
        var names: [Int: String] = [:]
        for line in lines where !line.hasPrefix("#") {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 5, let pid = Int(fields[1]) else { continue }
            usage[pid, default: 0] += Double(fields[3]).map { min(100, max(0, $0)) } ?? 0
            if let command = fields.last { names[pid] = String(command) }
        }
        return (usage, names)
    }

    static func parse(_ output: String) -> HostProcessReading? {
        var kind: String?
        var clock = 100.0
        var pageSize: UInt64 = 4096
        var start: Double?, end: Double?
        var before: [Int: StatEntry] = [:]
        var after: [StatEntry] = []
        var listed: [HostProcess] = []
        var pmon: [Substring] = []
        var reportsGPU = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("A "), let entry = parseStat(line.dropFirst(2)) { before[entry.pid] = entry; continue }
            if line.hasPrefix("B "), let entry = parseStat(line.dropFirst(2)) { after.append(entry); continue }
            if line.hasPrefix("P "), let process = psLine(line.dropFirst(2)) { listed.append(process); continue }
            if line.hasPrefix("G ") { pmon.append(line.dropFirst(2)); continue }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            switch line[..<equals] {
            case "kind": kind = value
            case "clk": clock = Double(value).flatMap { $0 > 0 ? $0 : nil } ?? clock
            case "page": pageSize = UInt64(value).flatMap { $0 > 0 ? $0 : nil } ?? pageSize
            case "t0": start = Double(value)
            case "t1": end = Double(value)
            case "gpu": reportsGPU = value == "pmon"
            default: break
            }
        }
        switch kind {
        case "linux":
            guard !after.isEmpty else { return nil }
            let elapsed = start.flatMap { start in end.map { $0 - start } }.flatMap { $0 > 0.01 ? $0 : nil } ?? 0.5
            listed = after.map { entry in
                // A process new in the second snapshot has used all its time within the interval.
                let used = before[entry.pid].map { entry.ticks >= $0.ticks ? entry.ticks - $0.ticks : 0 } ?? entry.ticks
                return HostProcess(pid: entry.pid, ppid: entry.ppid, name: entry.name, path: nil,
                                   cpu: Double(used) / clock / elapsed * 100, rss: entry.rssPages * pageSize)
            }
        case "darwin":
            guard !listed.isEmpty else { return nil }
        default:
            return nil
        }
        var reading = HostProcessReading(processes: listed, gpuUsage: nil)
        if reportsGPU {
            let gpu = parseGPUProcesses(pmon)
            reading.gpuUsage = gpu.usage
            reading.gpuNames = gpu.names
            for index in reading.processes.indices {
                reading.processes[index].gpu = gpu.usage[reading.processes[index].pid] ?? 0
            }
        }
        return reading
    }

    /// The process tree: each process under its parent, with its own `value` and everything
    /// below it counted in its width. A process whose parent is not listed, or is itself, is a
    /// child of the root; so is one of a ring of processes that name each other as parent, the
    /// one with the lowest pid. Frames worth nothing are left out.
    static func tree(_ processes: [HostProcess], rootName: String, rootDetail: String,
                     value: (HostProcess) -> Double) -> FlameNode {
        let count = processes.count
        var index: [Int: Int] = [:]
        for (position, process) in processes.enumerated() where index[process.pid] == nil { index[process.pid] = position }
        var candidates = [[Int]](repeating: [], count: count)
        var roots: [Int] = []
        for (position, process) in processes.enumerated() {
            if let parent = index[process.ppid], parent != position { candidates[parent].append(position) }
            else { roots.append(position) }
        }
        // Depth first from each root, then from what no root reaches: rings.
        var visited = [Bool](repeating: false, count: count)
        var order: [Int] = []
        var children = [[Int]](repeating: [], count: count)
        func walk(from start: Int) {
            visited[start] = true
            var stack = [start]
            while let current = stack.popLast() {
                order.append(current)
                for child in candidates[current] where !visited[child] {
                    visited[child] = true
                    children[current].append(child)
                    stack.append(child)
                }
            }
        }
        for root in roots where !visited[root] { walk(from: root) }
        let leftover = (0..<count).filter { !visited[$0] }.sorted { processes[$0].pid < processes[$1].pid }
        var ringRoots = roots
        for start in leftover where !visited[start] {
            ringRoots.append(start)
            walk(from: start)
        }
        // Parents after their children, so each is built from finished frames.
        var built = [FlameNode?](repeating: nil, count: count)
        for position in order.reversed() {
            let process = processes[position]
            let own = max(0, value(process))
            let below = FlameNode.order(children[position].compactMap { built[$0] })
            let inclusive = own + below.reduce(0) { $0 + $1.value }
            guard inclusive > 0 else { continue }
            var id = "pid:\(process.pid)"
            if index[process.pid] != position { id += "#\(position)" }
            built[position] = FlameNode(id: id, name: process.name,
                                        detail: "pid \(process.pid)" + (process.path.map { " · " + $0 } ?? ""),
                                        value: inclusive, selfValue: own, children: below)
        }
        let top = FlameNode.order(ringRoots.compactMap { built[$0] })
        return FlameNode(id: "root", name: rootName, detail: rootDetail, value: top.reduce(0) { $0 + $1.value },
                         selfValue: 0, children: top)
    }
}

// MARK: Disk

enum HostDiskUsage {
    /// How long `du` runs before the script stops it, well under the 60 s the caller allows.
    static let measuringLimit = 45

    /// Measures a folder with `du -k -x -d 3`, which GNU and BSD `du` both take, then keeps the
    /// 4,000 largest entries, so the output stays small. macOS has no `timeout`, so a watcher in
    /// the script stops `du` after `limit` seconds, and is itself stopped, `sleep` and all, when
    /// `du` ends first; `rc=` tells the parser how it ended (143 for
    /// a `du` stopped by the watcher). The watcher's output goes to /dev/null, or its `sleep`
    /// would hold the caller's pipe open. The temporary file and both helpers are cleaned up on
    /// every way out, including when the script itself is told to stop.
    static func script(directory: String?, limit: Int = measuringLimit) -> String {
        let folder = directory.map(WorkspaceFiles.quote) ?? "\"$HOME\""
        return """
            LC_ALL=C; export LC_ALL
            d=\(folder)
            f=$(mktemp "${TMPDIR:-/tmp}/wooloo-du.XXXXXX") || exit 1
            p=""; w=""
            cleanup() {
              [ -n "$w" ] && kill $w >/dev/null 2>&1
              [ -n "$p" ] && kill $p >/dev/null 2>&1
              rm -f "$f"
            }
            trap cleanup EXIT
            trap 'exit 143' TERM INT HUP
            du -k -x -d 3 -- "$d" >"$f" 2>/dev/null &
            p=$!
            ( trap 'kill $s 2>/dev/null; exit 0' TERM; sleep \(limit) & s=$!; wait $s && kill $p ) >/dev/null 2>&1 &
            w=$!
            wait $p
            rc=$?
            kill $w >/dev/null 2>&1; w=""; p=""
            sort -rn "$f" | head -n 4000
            echo "rc=$rc"
            exit 0
            """
    }

    /// The folder's tree, each folder with its size in bytes, and whether `du` was cut short.
    static func parse(_ output: String) -> (root: FlameNode, isPartial: Bool)? {
        var entries: [(path: String, bytes: Double)] = []
        var partial = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            // 143 is `du` ended by the script's watcher; 124 and 137 by a `timeout` or a kill.
            if line.hasPrefix("rc=") { partial = ["rc=124", "rc=137", "rc=143"].contains(line); continue }
            guard let tab = line.firstIndex(of: "\t"), let kilobytes = Double(line[..<tab]), kilobytes >= 0 else { continue }
            // BSD `du` prints "dir//sub" for a folder given as "dir/".
            var path = String(line[line.index(after: tab)...])
            while path.contains("//") { path = path.replacingOccurrences(of: "//", with: "/") }
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            entries.append((path, kilobytes * 1024))
        }
        guard let rootPath = entries.map(\.path).min(by: { ($0.count, $0) < ($1.count, $1) }) else { return nil }
        let known = Set(entries.map(\.path))
        func depth(_ path: String) -> Int { path.reduce(0) { $0 + ($1 == "/" ? 1 : 0) } }
        var kids: [String: [FlameNode]] = [:]
        var root: FlameNode?
        // Deepest first, so a folder is built once its subfolders are.
        for entry in entries.sorted(by: { (depth($0.path), $0.path) > (depth($1.path), $1.path) })
        where entry.path == rootPath || entry.path.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") {
            let below = FlameNode.order(kids[entry.path] ?? [])
            let sum = below.reduce(0) { $0 + $1.value }
            let value = max(entry.bytes, sum)
            let name = entry.path == rootPath ? ((rootPath as NSString).lastPathComponent.isEmpty ? "/" : (rootPath as NSString).lastPathComponent)
                                              : (entry.path as NSString).lastPathComponent
            let node = FlameNode(id: entry.path, name: name, detail: entry.path, value: value,
                                 selfValue: value - sum, children: below)
            if entry.path == rootPath { root = node; continue }
            // A folder whose parent was cut from the list goes under the nearest one that is there.
            var parent = (entry.path as NSString).deletingLastPathComponent
            while !known.contains(parent), parent.count > 1, parent != "/" { parent = (parent as NSString).deletingLastPathComponent }
            if known.contains(parent) { kids[parent, default: []].append(node) }
        }
        return root.map { ($0, partial) }
    }
}

// MARK: Reading

/// Where a flame graph reads from: the machine the meter measures.
struct HostDetailTarget: Equatable {
    var machine: HerdrMachineProfile?
    /// The Space's folder, for DISK; nil is the home folder.
    var directory: String?
    var hostname: String
    var gpus: [GPUUsage]

    var hasNVIDIA: Bool { gpus.contains { $0.id.hasPrefix("nvidia-") } }

    /// The folder's own name, which DISK is titled with so it is not taken for the whole volume.
    var folderName: String {
        guard let directory else { return "Home" }
        let name = (directory as NSString).lastPathComponent
        return name.isEmpty ? directory : name
    }
}

struct HostDetailReading: Equatable, Sendable {
    var root: FlameNode
    /// Why the graph is what it is, such as what the host cannot report.
    var note: String?
}

enum HostDetailProbe {
    static let noGPUProcessesNote = "Per-process GPU usage isn't available on this host."

    /// Runs a script on this Mac or over SSH; tests replace it.
    static var execute: (_ machine: HerdrMachineProfile?, _ script: String, _ timeout: TimeInterval, _ limit: Int) throws -> Data = {
        machine, script, timeout, limit in
        if let machine { return try WorkspaceFiles.ssh(machine, script, limit: limit, timeout: timeout, label: "host-detail") }
        return try WorkspaceFiles.run("/bin/sh", ["-c", script], limit: limit, timeout: timeout, label: "host-detail")
    }

    /// One frame per GPU, for hosts that cannot say which process uses one.
    static func gpuLevel(_ target: HostDetailTarget) -> HostDetailReading {
        let names = target.gpus.count
        let children = target.gpus.enumerated().map { index, gpu in
            FlameNode(id: "gpu:" + gpu.id, name: names > 1 ? "GPU\(index) \(gpu.name)" : gpu.name, detail: gpu.name,
                      value: gpu.fraction * 100)
        }
        let root = FlameNode(id: "root", name: target.hostname, detail: "GPUs", value: children.reduce(0) { $0 + $1.value },
                             selfValue: 0, children: FlameNode.order(children))
        return HostDetailReading(root: root, note: noGPUProcessesNote)
    }

    /// The graph for one reading of a host's processes.
    static func processGraph(_ metric: HostMetric, reading: HostProcessReading, target: HostDetailTarget) -> HostDetailReading {
        switch metric {
        case .cpu:
            return HostDetailReading(root: HostProcessList.tree(reading.processes, rootName: target.hostname, rootDetail: "CPU",
                                                                value: \.cpu), note: nil)
        case .memory:
            return HostDetailReading(root: HostProcessList.tree(reading.processes, rootName: target.hostname, rootDetail: "Resident memory",
                                                                value: { Double($0.rss) }), note: nil)
        case .gpu:
            guard let usage = reading.gpuUsage else { return gpuLevel(target) }
            // A process `nvidia-smi` sees that the list lacks, such as one in a container, stands alone.
            var processes = reading.processes
            let listed = Set(processes.map(\.pid))
            for (pid, share) in usage where !listed.contains(pid) {
                processes.append(HostProcess(pid: pid, ppid: 0, name: reading.gpuNames[pid] ?? "pid \(pid)", path: nil,
                                             cpu: 0, rss: 0, gpu: share))
            }
            let root = HostProcessList.tree(processes, rootName: target.hostname, rootDetail: "GPU", value: \.gpu)
            return HostDetailReading(root: root, note: root.children.isEmpty ? "No process is using a GPU right now." : nil)
        case .disk:
            return HostDetailReading(root: FlameNode(id: "root", name: target.hostname, value: 0), note: nil)
        }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func read(_ metric: HostMetric, target: HostDetailTarget) throws -> HostDetailReading {
        switch metric {
        case .disk:
            let data = try execute(target.machine, HostDiskUsage.script(directory: target.directory), 60, 1_000_000)
            guard let usage = HostDiskUsage.parse(String(decoding: data, as: UTF8.self)) else {
                throw WorkspaceFileError.message("Could not measure \(target.folderName)")
            }
            return HostDetailReading(root: usage.root, note: usage.isPartial ? "Measuring took too long; sizes are incomplete." : nil)
        case .gpu where !target.hasNVIDIA:
            return gpuLevel(target)
        case .cpu, .memory, .gpu:
            let data = try execute(target.machine, HostProcessList.script(includeGPU: metric == .gpu), 20, 8_000_000)
            guard let reading = HostProcessList.parse(String(decoding: data, as: UTF8.self)) else {
                throw WorkspaceFileError.message("Unreadable process list")
            }
            return processGraph(metric, reading: reading, target: target)
        }
    }
}

/// The popover's state: the graph of one metric, read off the main thread on the meter's machine.
/// CPU, MEM and GPU read again every couple of seconds while it runs; DISK reads once and again
/// when asked, since `du` can take a while.
@MainActor
final class HostDetailModel: ObservableObject {
    @Published private(set) var reading: HostDetailReading?
    @Published private(set) var error: String?
    @Published private(set) var isMeasuring = false
    /// The ids from the root down to the frame the graph is zoomed into.
    @Published private(set) var zoom: [String] = []

    let metric: HostMetric
    private(set) var target: HostDetailTarget
    private let interval: Duration
    private var task: Task<Void, Never>?
    private var generation = 0

    init(metric: HostMetric, target: HostDetailTarget, interval: Duration = .seconds(2)) {
        self.metric = metric
        self.target = target
        self.interval = interval
    }

    var isLive: Bool { metric != .disk }
    var isRunning: Bool { task != nil }

    /// What the zoom shows: the frames from the root down to the zoomed one.
    var chain: [FlameNode] { reading?.root.resolve(zoom).nodes ?? [] }
    var zoomed: FlameNode? { chain.last }

    /// Starts reading, or keeps going. A changed target (another GPU list) is taken up at once.
    /// DISK, which measures once, does not measure again for a reading it has unless `force`.
    func start(_ target: HostDetailTarget? = nil, force: Bool = false) {
        if let target, target != self.target {
            // Another folder or machine: nothing of the old graph applies.
            let moved = target.machine != self.target.machine || target.directory != self.target.directory
            self.target = target
            if moved {
                stop()
                reading = nil
                error = nil
                zoom = []
            }
            if metric == .gpu, !target.hasNVIDIA { reading = HostDetailProbe.gpuLevel(target) }
        }
        guard task == nil else { return }
        if metric == .disk, reading != nil, !force { return }
        generation += 1
        let current = generation
        if metric == .gpu, !self.target.hasNVIDIA {
            reading = HostDetailProbe.gpuLevel(self.target)
            return
        }
        let worker = BlockingWorker(label: "dev.wooloo.host-detail")
        task = Task { [weak self, interval, metric] in
            repeat {
                guard let self, self.generation == current else { return }
                await self.load(worker: worker)
                guard !Task.isCancelled, metric != .disk else { break }
                try? await Task.sleep(for: interval)
            } while !Task.isCancelled
            await self?.finish(current)
        }
    }

    func stop() {
        generation += 1
        task?.cancel()
        task = nil
        isMeasuring = false
    }

    /// Measures again: DISK's Refresh.
    func refresh() {
        stop()
        start(force: true)
    }

    private func finish(_ current: Int) {
        if generation == current { task = nil }
    }

    /// Each assignment of a published value publishes, so a sample that changes nothing assigns
    /// nothing; and only a reading that is awaited, or DISK's, shows a spinner.
    private func load(worker: BlockingWorker) async {
        let target = target, metric = metric
        let current = generation
        if (metric == .disk || reading == nil), !isMeasuring { isMeasuring = true }
        let result = await WorkspaceFiles.blocking(on: target.machine, priority: .utility, worker: worker) {
            Result { try HostDetailProbe.read(metric, target: target) }
        }
        guard generation == current, !Task.isCancelled else { return }
        if isMeasuring { isMeasuring = false }
        switch result {
        case .success(let next):
            if next != reading { reading = next }
            if error != nil { error = nil }
        case .failure(let failure):
            let message = failure.localizedDescription
            if error != message { error = message }
        }
    }

    // MARK: Zoom

    /// Zooms into a frame of the graph drawn now.
    func zoomIn(_ frame: FlameFrame) {
        guard frame.canZoom else { return }
        zoom += frame.path
    }

    /// Goes up to the frame at `depth` in the chain: 0 is the root.
    func zoomOut(to depth: Int) {
        zoom = Array(zoom.prefix(max(0, depth)))
    }

    func back() { zoomOut(to: zoom.count - 1) }
}

// MARK: Colors

enum FlameLabel {
    /// `text` cut with an ellipsis to fit `width` points set in a font of `fontSize`, judged by
    /// an average glyph width; "" when not even a letter fits.
    static func fit(_ text: String, width: Double, fontSize: Double) -> String {
        let glyph = max(1, fontSize * 0.58)
        let room = Int((width - 8) / glyph)
        guard room >= 1 else { return "" }
        if text.count <= room { return text }
        guard room >= 2 else { return "" }
        return String(text.prefix(room - 1)) + "…"
    }
}

/// Colors of flame graph frames, as RGB values the theme's palette gives.
enum FlameColors {
    /// A hue of its own for each metric, from the theme's palette.
    static func base(for metric: HostMetric, palette: WoolooTheme.HerdrPalette) -> UInt32 {
        switch metric {
        case .cpu: return palette.teal
        case .memory: return palette.mauve
        case .disk: return palette.yellow
        case .gpu: return palette.green
        }
    }

    static func mix(_ first: UInt32, _ second: UInt32, amount: Double) -> UInt32 {
        let amount = min(1, max(0, amount))
        func channel(_ shift: UInt32) -> UInt32 {
            let a = Double((first >> shift) & 0xFF), b = Double((second >> shift) & 0xFF)
            return UInt32((a + (b - a) * amount).rounded())
        }
        return channel(16) << 16 | channel(8) << 8 | channel(0)
    }

    /// A frame's fill: the metric's color, blended toward the background by an amount that
    /// depends on the frame's name, so neighbours differ and the same frame keeps its color.
    static func fill(base: UInt32, background: UInt32, key: String) -> UInt32 {
        var hash: UInt32 = 5381
        for byte in key.utf8 { hash = hash &* 33 &+ UInt32(byte) }
        return mix(base, background, amount: 0.05 + Double(hash % 40) / 100)
    }

    /// Black or white, whichever reads better on `fill`.
    static func label(on fill: UInt32) -> UInt32 {
        func linear(_ shift: UInt32) -> Double {
            let value = Double((fill >> shift) & 0xFF) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
        return luminance > 0.4 ? 0x000000 : 0xFFFFFF
    }
}
