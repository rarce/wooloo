import Combine
import XCTest
@testable import wooloo

/// The flame graphs behind the HOST meters: probe output parsers, the trees built from it, folding,
/// layout, zoom, and the popover's model with a stubbed probe.
final class HostDetailTests: XCTestCase {
    // MARK: Fixtures

    /// What macOS `ps -A -o pid=,ppid=,pcpu=,rss=,comm=` prints, after the script's "P " marks.
    private static let macOutput = """
        kind=darwin
        P     1     0   0.0  12000 /sbin/launchd
        P   100     1  12.5 204800 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome
        P   101   100   5.0 102400 /Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)
        P   200     1   1.5   8192 -zsh
        P   300     1   0.0   4096 /usr/sbin/cfprefsd
        """

    /// One snapshot line as the script prints it: `pid ppid utime stime rss name`.
    private static func stat(_ pid: Int, _ name: String, ppid: Int, utime: Int, stime: Int, rss: Int) -> String {
        "\(pid) \(ppid) \(utime) \(stime) \(rss) \(name)"
    }

    private static let linuxOutput: String = {
        let first = [stat(1, "systemd", ppid: 0, utime: 100, stime: 50, rss: 2000),
                     stat(100, "sshd", ppid: 1, utime: 10, stime: 5, rss: 1000),
                     stat(200, "my app (v2)", ppid: 100, utime: 100, stime: 50, rss: 25_600),
                     stat(300, "kthreadd", ppid: 0, utime: 0, stime: 0, rss: 0)]
        let second = [stat(1, "systemd", ppid: 0, utime: 100, stime: 50, rss: 2000),
                      stat(100, "sshd", ppid: 1, utime: 10, stime: 5, rss: 1000),
                      stat(200, "my app (v2)", ppid: 100, utime: 160, stime: 90, rss: 25_600),
                      stat(201, "worker", ppid: 200, utime: 25, stime: 0, rss: 5120),
                      stat(300, "kthreadd", ppid: 0, utime: 0, stime: 0, rss: 0)]
        return (["kind=linux", "clk=100", "page=4096", "t0=1000.00"] + first.map { "A " + $0 }
                + ["t1=1000.50"] + second.map { "B " + $0 }).joined(separator: "\n")
    }()

    private static let nvidiaPmon = """
        gpu=pmon
        G # gpu         pid   type     sm    mem    enc    dec    jpg    ofa    command
        G # Idx           #    C/G      %      %      %      %      %      %    name
        G     0       201     C     45     12      -      -      -      -    worker
        G     1       201     C     10      3      -      -      -      -    worker
        G     0      4321     G      -      -      -      -      -      -    Xorg
        G     1      5000     C     20      4      -      -      -      -    trainer
        """

    private static let gnuDu = """
        5000\t/srv/proj
        4500\t/srv/proj/node_modules
        300\t/srv/proj/src
        120\t/srv/proj/src/ui
        30\t/srv/proj/src/ui/widgets
        50\t/srv/proj/docs
        40\t/srv/proj/node_modules/.bin
        rc=1
        """

    /// BSD `du` writes the folder it was given with its trailing slash, and "dir//sub" under it.
    private static let bsdDu = """
        10240\t/Users/me/code/
        8192\t/Users/me/code//app
        2048\t/Users/me/code//app/Sources
        rc=0
        """

    private let target = HostDetailTarget(machine: nil, directory: "/srv/proj", hostname: "build-box", gpus: [])

    private func process(_ pid: Int, _ ppid: Int, _ name: String = "p", cpu: Double = 1, rss: UInt64 = 1024) -> HostProcess {
        HostProcess(pid: pid, ppid: ppid, name: name == "p" ? "p\(pid)" : name, path: nil, cpu: cpu, rss: rss)
    }

    // MARK: Parsers

    func testParsesMacProcessList() throws {
        let reading = try XCTUnwrap(HostProcessList.parse(Self.macOutput))
        XCTAssertEqual(reading.processes.map(\.pid), [1, 100, 101, 200, 300])
        let chrome = reading.processes[1]
        XCTAssertEqual(chrome.name, "Google Chrome")
        XCTAssertEqual(chrome.path, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        XCTAssertEqual(chrome.cpu, 12.5)
        XCTAssertEqual(chrome.rss, 204_800 * 1024)
        XCTAssertEqual(reading.processes[2].name, "Google Chrome Helper (Renderer)")
        XCTAssertEqual(reading.processes[3].name, "-zsh")
        XCTAssertNil(reading.processes[3].path)
        XCTAssertNil(reading.gpuUsage, "No GPU report was asked for")
        XCTAssertNil(HostProcessList.parse("kind=darwin\n"), "No processes")
        XCTAssertNil(HostProcessList.parse("P 1 0 0.0 100 /sbin/launchd\n"), "Not from the script")
    }

    func testParsesLinuxProcSnapshotsWithTheirCPUOverTheInterval() throws {
        let reading = try XCTUnwrap(HostProcessList.parse(Self.linuxOutput))
        let byPid = Dictionary(uniqueKeysWithValues: reading.processes.map { ($0.pid, $0) })
        XCTAssertEqual(Set(byPid.keys), [1, 100, 200, 201, 300])
        XCTAssertEqual(byPid[200]?.name, "my app (v2)", "A name with spaces and parentheses")
        XCTAssertEqual(byPid[200]?.ppid, 100)
        // 100 ticks of a 100 Hz clock in half a second: two cores' worth.
        XCTAssertEqual(try XCTUnwrap(byPid[200]?.cpu), 200, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(byPid[201]?.cpu), 50, accuracy: 0.001, "A process new in the second snapshot, from zero")
        XCTAssertEqual(byPid[1]?.cpu, 0)
        XCTAssertEqual(byPid[200]?.rss, 25_600 * 4096)
    }

    func testLinuxParsingRejectsOutputWithoutASecondSnapshotOrWithBrokenLines() {
        XCTAssertNil(HostProcessList.parse("kind=linux\nclk=100\nt0=1.0\n"))
        let broken = Self.linuxOutput + "\nB 999 1 2\nB not a stat line"
        XCTAssertEqual(HostProcessList.parse(broken)?.processes.count, 5, "Broken lines are skipped")
    }

    func testParsesNvidiaPerProcessUsage() throws {
        let reading = try XCTUnwrap(HostProcessList.parse(Self.linuxOutput + "\n" + Self.nvidiaPmon))
        XCTAssertEqual(reading.gpuUsage, [201: 55, 4321: 0, 5000: 20], "Summed over GPUs, with - as 0")
        XCTAssertEqual(reading.gpuNames[4321], "Xorg")
        XCTAssertEqual(reading.processes.first { $0.pid == 201 }?.gpu, 55)
        XCTAssertEqual(reading.processes.first { $0.pid == 200 }?.gpu, 0)
    }

    func testParsesGNUDuIntoTheFolderTree() throws {
        let usage = try XCTUnwrap(HostDiskUsage.parse(Self.gnuDu))
        XCTAssertFalse(usage.isPartial)
        let root = usage.root
        XCTAssertEqual(root.name, "proj")
        XCTAssertEqual(root.detail, "/srv/proj")
        XCTAssertEqual(root.value, 5000 * 1024)
        XCTAssertEqual(root.children.map(\.name), ["node_modules", "src", "docs"], "Largest first")
        XCTAssertEqual(root.selfValue, (5000 - 4500 - 300 - 50) * 1024, "What lies in the folder itself")
        let src = try XCTUnwrap(root.children.first { $0.name == "src" })
        XCTAssertEqual(src.children.map(\.detail), ["/srv/proj/src/ui"])
        XCTAssertEqual(src.selfValue, 180 * 1024)
        XCTAssertEqual(root.children[0].children.first?.name, ".bin")
    }

    func testParsesBSDDuWithTrailingAndDoubledSlashes() throws {
        let usage = try XCTUnwrap(HostDiskUsage.parse(Self.bsdDu))
        XCTAssertEqual(usage.root.detail, "/Users/me/code")
        XCTAssertEqual(usage.root.children.map(\.detail), ["/Users/me/code/app"])
        XCTAssertEqual(usage.root.children.first?.children.map(\.name), ["Sources"])
        XCTAssertEqual(usage.root.value, 10240 * 1024)
    }

    func testDuNotesATimeoutAndKeepsOrphansUnderTheNearestFolder() throws {
        let partial = try XCTUnwrap(HostDiskUsage.parse("100\t/a\n60\t/a/b/c/d\nrc=124\n"))
        XCTAssertTrue(partial.isPartial)
        XCTAssertEqual(partial.root.children.map(\.detail), ["/a/b/c/d"], "Its parents were cut from the list")
        XCTAssertEqual(partial.root.value, 100 * 1024)
        for code in [124, 137, 143] {
            XCTAssertEqual(HostDiskUsage.parse("100\t/a\nrc=\(code)\n")?.isPartial, true, "rc=\(code)")
        }
        XCTAssertEqual(HostDiskUsage.parse("100\t/a\nrc=1\n")?.isPartial, false, "Unreadable folders are not a cut-short run")
        XCTAssertNil(HostDiskUsage.parse("rc=0\n"))
        XCTAssertNil(HostDiskUsage.parse("garbage\nnot\tnumber\n"))
        // A child can total more than its folder, as with files changing while du runs.
        let racy = try XCTUnwrap(HostDiskUsage.parse("10\t/a\n30\t/a/b\n"))
        XCTAssertEqual(racy.root.value, 30 * 1024)
        XCTAssertEqual(racy.root.selfValue, 0)
    }

    // MARK: Scripts

    func testScriptsUseTheCommandsOfBothSystems() {
        let processes = HostProcessList.script(includeGPU: false)
        XCTAssertTrue(processes.contains("/proc/[0-9]*/stat"))
        XCTAssertTrue(processes.contains("sleep 0.5"))
        XCTAssertTrue(processes.contains("awk -v tag="), "The host cuts each line down to six fields")
        XCTAssertTrue(processes.contains("ps -A -o pid=,ppid=,pcpu=,rss=,comm="))
        XCTAssertFalse(processes.contains("nvidia-smi"))
        XCTAssertTrue(HostProcessList.script(includeGPU: true).contains("nvidia-smi pmon -c 1 -s u"))
        let disk = HostDiskUsage.script(directory: "/srv/it's here")
        XCTAssertTrue(disk.contains("du -k -x -d 3 --"))
        XCTAssertTrue(disk.contains("'/srv/it'\\''s here'"), "The folder is quoted")
        XCTAssertTrue(disk.contains("head -n 4000"), "The output is bounded")
        XCTAssertTrue(disk.contains("trap 'kill $s 2>/dev/null; exit 0' TERM; sleep 45 & s=$!"), "A watcher stops du, as macOS has no timeout")
        XCTAssertTrue(disk.contains(") >/dev/null 2>&1 &"), "Its output must not hold the caller's pipe")
        XCTAssertTrue(disk.contains("trap 'exit 143' TERM INT HUP"))
        XCTAssertLessThan(HostDiskUsage.measuringLimit, 60, "Under the time the caller allows")
        XCTAssertTrue(HostDiskUsage.script(directory: nil, limit: 3).contains("sleep 3 & s=$!"))
        XCTAssertTrue(HostDiskUsage.script(directory: nil).contains("d=\"$HOME\""))
    }

    /// The real scripts on the machine the tests run on, which is a Mac.
    func testScriptsRunHere() throws {
        let processes = String(decoding: try WorkspaceFiles.run("/bin/sh", ["-c", HostProcessList.script(includeGPU: false)],
                                                                limit: 8_000_000, timeout: 30), as: UTF8.self)
        let reading = try XCTUnwrap(HostProcessList.parse(processes))
        XCTAssertTrue(reading.processes.contains { $0.pid == Int(getpid()) })
        XCTAssertGreaterThan(reading.processes.map(\.rss).reduce(0, +), 0)

        let folder = NSTemporaryDirectory() + "wooloo-du-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder + "/a/b", withIntermediateDirectories: true)
        try Data(repeating: 1, count: 200_000).write(to: URL(fileURLWithPath: folder + "/a/b/big.bin"))
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let output = String(decoding: try WorkspaceFiles.run("/bin/sh", ["-c", HostDiskUsage.script(directory: folder)],
                                                             limit: 1_000_000, timeout: 30), as: UTF8.self)
        let usage = try XCTUnwrap(HostDiskUsage.parse(output))
        XCTAssertEqual(usage.root.children.map(\.name), ["a"])
        XCTAssertGreaterThanOrEqual(usage.root.value, 200_000)
        XCTAssertEqual(usage.root.children.first?.children.map(\.name), ["b"])
    }

    /// A directory for one test's temporary files, and a `du` that writes a line, records its pid
    /// and then sleeps, as a `du` of a huge folder would.
    private func slowDu() throws -> (shims: String, temp: String, pidFile: String) {
        let root = NSTemporaryDirectory() + "wooloo-hostdetail-\(UUID().uuidString)"
        let shims = root + "/shims", temp = root + "/tmp"
        try FileManager.default.createDirectory(atPath: shims, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: temp, withIntermediateDirectories: true)
        let pidFile = root + "/du.pid"
        let script = "#!/bin/sh\necho $$ > \(WorkspaceFiles.quote(pidFile))\nfor a; do last=$a; done\n"
            + "printf '100\\t%s\\n' \"$last\"\nexec sleep 60\n"
        try script.write(toFile: shims + "/du", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shims + "/du")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
        return (shims, temp, pidFile)
    }

    private func processIsGone(_ pid: pid_t) -> Bool {
        for _ in 0..<100 {
            if kill(pid, 0) != 0 { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return false
    }

    /// macOS has no `timeout`: the script's own watcher ends a slow `du`, and what it measured so
    /// far comes back as a partial result, with no `du` left running and no temporary file.
    func testASlowDuIsStoppedByTheScriptAndLeavesNothingBehind() throws {
        let fixture = try slowDu()
        let started = Date()
        let output = String(decoding: try WorkspaceFiles.run(
            "/bin/sh", ["-c", HostDiskUsage.script(directory: "/srv/proj", limit: 1)],
            environment: ["PATH": fixture.shims + ":" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"),
                          "TMPDIR": fixture.temp],
            limit: 1_000_000, timeout: 20, label: "du-test"), as: UTF8.self)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "Stopped by the watcher, not by the caller's timeout")
        XCTAssertTrue(output.hasSuffix("rc=143\n"), output)
        let usage = try XCTUnwrap(HostDiskUsage.parse(output))
        XCTAssertTrue(usage.isPartial)
        XCTAssertEqual(usage.root.detail, "/srv/proj")
        let pid = try XCTUnwrap(pid_t(String(contentsOfFile: fixture.pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertTrue(processIsGone(pid), "du is not left running")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.temp), [], "The temporary file is removed")
    }

    /// When the caller's own timeout ends the script, its trap still stops `du` and removes the file.
    func testAScriptStoppedByItsCallerStopsDuAndRemovesItsFile() throws {
        let fixture = try slowDu()
        XCTAssertThrowsError(try WorkspaceFiles.run(
            "/bin/sh", ["-c", HostDiskUsage.script(directory: "/srv/proj", limit: 30)],
            environment: ["PATH": fixture.shims + ":" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"),
                          "TMPDIR": fixture.temp],
            limit: 1_000_000, timeout: 1, label: "du-test"))
        // The shim writes its pid a moment after it starts; poll as for the temporary file.
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: fixture.pidFile) { Thread.sleep(forTimeInterval: 0.02) }
        let pid = try XCTUnwrap(pid_t(String(contentsOfFile: fixture.pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertTrue(processIsGone(pid), "du is not left running")
        for _ in 0..<100 where !((try? FileManager.default.contentsOfDirectory(atPath: fixture.temp)) ?? ["x"]).isEmpty {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.temp), [])
    }

    // MARK: Trees

    func testProcessTreeCountsChildrenInTheirParentsAndDropsIdleProcesses() throws {
        let reading = try XCTUnwrap(HostProcessList.parse(Self.linuxOutput))
        let tree = HostProcessList.tree(reading.processes, rootName: "build-box", rootDetail: "CPU", value: \.cpu)
        XCTAssertEqual(tree.value, 250, accuracy: 0.001)
        XCTAssertEqual(tree.children.map(\.name), ["systemd"], "kthreadd uses nothing")
        let systemd = tree.children[0]
        XCTAssertEqual(systemd.value, 250, accuracy: 0.001)
        XCTAssertEqual(systemd.selfValue, 0, accuracy: 0.001)
        let app = try XCTUnwrap(systemd.children.first?.children.first)
        XCTAssertEqual(app.name, "my app (v2)")
        XCTAssertEqual(app.value, 250, accuracy: 0.001)
        XCTAssertEqual(app.selfValue, 200, accuracy: 0.001)
        XCTAssertEqual(app.detail, "pid 200")
        XCTAssertEqual(app.children.map(\.name), ["worker"])
        // The invariant everywhere: a frame is its own value plus its children's.
        func check(_ node: FlameNode) {
            XCTAssertEqual(node.value, node.selfValue + node.children.reduce(0) { $0 + $1.value }, accuracy: 0.001, node.name)
            node.children.forEach(check)
        }
        check(tree)
        let memory = HostProcessList.tree(reading.processes, rootName: "build-box", rootDetail: "MEM", value: { Double($0.rss) })
        XCTAssertEqual(memory.value, Double((2000 + 1000 + 25_600 + 5120) * 4096))
    }

    func testOrphansSelfParentsAndRingsOfParentsAreAllShownOnce() {
        let processes = [
            process(10, 20), process(20, 10), process(30, 20),   // a ring of two, with a child
            process(40, 999),                                     // its parent is not listed
            process(50, 50),                                      // its own parent
            process(60, 40),                                      // under the orphan
        ]
        let tree = HostProcessList.tree(processes, rootName: "host", rootDetail: "", value: { _ in 1 })
        XCTAssertEqual(tree.value, 6)
        func ids(_ node: FlameNode) -> [String] { node.children.flatMap { [$0.id] + ids($0) } }
        XCTAssertEqual(Set(ids(tree)), ["pid:10", "pid:20", "pid:30", "pid:40", "pid:50", "pid:60"])
        XCTAssertEqual(ids(tree).count, 6, "Nothing twice")
        XCTAssertEqual(tree.children.map(\.id), ["pid:10", "pid:40", "pid:50"], "Largest first")
        let ring = tree.children.first { $0.id == "pid:10" }
        XCTAssertEqual(ring?.value, 3, "The ring starts at its lowest pid")
        XCTAssertEqual(ring?.children.map(\.id), ["pid:20"])
        XCTAssertEqual(ring?.children.first?.children.map(\.id), ["pid:30"])
    }

    func testDuplicatePidsKeepDistinctFramesAndEmptyListsGiveAnEmptyRoot() {
        let tree = HostProcessList.tree([process(5, 0), process(5, 0)], rootName: "h", rootDetail: "", value: { _ in 2 })
        XCTAssertEqual(tree.value, 4)
        XCTAssertEqual(Set(tree.children.map(\.id)).count, 2)
        let empty = HostProcessList.tree([], rootName: "h", rootDetail: "", value: { _ in 1 })
        XCTAssertEqual(empty.value, 0)
        XCTAssertTrue(empty.children.isEmpty)
    }

    func testGPUGraphMapsPerProcessUsageOntoTheProcessTree() throws {
        let reading = try XCTUnwrap(HostProcessList.parse(Self.linuxOutput + "\n" + Self.nvidiaPmon))
        let withGPU = HostDetailTarget(machine: nil, directory: nil, hostname: "gpu-box",
                                       gpus: [GPUUsage(id: "nvidia-0", name: "A100", fraction: 0.5)])
        let graph = HostDetailProbe.processGraph(.gpu, reading: reading, target: withGPU)
        XCTAssertEqual(graph.root.value, 75, accuracy: 0.001, "worker 55 and trainer 20; Xorg uses nothing")
        XCTAssertNil(graph.note)
        let names = graph.root.children.map(\.name)
        XCTAssertEqual(names, ["systemd", "trainer"], "A process only nvidia-smi sees stands alone, under its name")
        let worker = try XCTUnwrap(graph.root.children.first?.children.first?.children.first?.children.first)
        XCTAssertEqual(worker.name, "worker")
        XCTAssertEqual(worker.selfValue, 55)
        XCTAssertEqual(worker.id, "pid:201")
    }

    func testGPUsWithoutPerProcessUsageShowOneFramePerGPU() {
        let gpus = [GPUUsage(id: "mac-0", name: "Apple M2 Max", fraction: 0.25), GPUUsage(id: "mac-1", name: "Other", fraction: 0.5)]
        let target = HostDetailTarget(machine: nil, directory: nil, hostname: "mini", gpus: gpus)
        XCTAssertFalse(target.hasNVIDIA)
        let reading = HostDetailProbe.gpuLevel(target)
        XCTAssertEqual(reading.note, "Per-process GPU usage isn't available on this host.")
        XCTAssertEqual(reading.root.children.map(\.value), [50, 25], "Largest first, a percent of one GPU each")
        XCTAssertEqual(reading.root.children.map(\.name), ["GPU1 Other", "GPU0 Apple M2 Max"])
        XCTAssertEqual(reading.root.value, 75)
        // NVIDIA without pmon output falls back to the same level.
        let nvidia = HostDetailTarget(machine: nil, directory: nil, hostname: "box",
                                      gpus: [GPUUsage(id: "nvidia-0", name: "A100", fraction: 0.1)])
        XCTAssertTrue(nvidia.hasNVIDIA)
        let reading2 = HostProcessReading(processes: [process(1, 0)], gpuUsage: nil)
        XCTAssertEqual(HostDetailProbe.processGraph(.gpu, reading: reading2, target: nvidia).note,
                       HostDetailProbe.noGPUProcessesNote)
    }

    // MARK: Folding and layout

    private func node(_ id: String, _ value: Double, children: [FlameNode] = []) -> FlameNode {
        FlameNode(id: id, name: id, value: value, children: children)
    }

    func testSmallFramesFoldIntoOtherAndWidthsSumToTheParent() {
        let root = node("root", 1000, children: [node("A", 600), node("B", 390), node("t1", 4), node("t2", 3), node("t3", 3)])
        let frames = FlameLayout.frames(for: root)
        XCTAssertEqual(frames.map(\.name), ["root", "A", "B", "other (3)"])
        let children = frames.filter { $0.depth == 1 }
        for (child, width) in zip(children, [0.6, 0.39, 0.01]) { XCTAssertEqual(child.width, width, accuracy: 1e-9, child.name) }
        for (child, x) in zip(children, [0, 0.6, 0.99]) { XCTAssertEqual(child.x, x, accuracy: 1e-9, child.name) }
        XCTAssertEqual(children.reduce(0) { $0 + $1.width }, 1, accuracy: 1e-9)
        let other = frames[3]
        XCTAssertTrue(other.isOther)
        XCTAssertFalse(other.canZoom, "Other cannot be zoomed into")
        XCTAssertEqual(other.detail, "3 smaller items")
        XCTAssertEqual(other.value, 10)
    }

    func testAFrameLeavesItsOwnValueAsAGapAfterItsChildren() throws {
        let root = node("root", 100, children: [FlameNode(id: "A", name: "A", value: 60, selfValue: 20, children: [node("A1", 40)]),
                                                 node("B", 40)])
        let frames = FlameLayout.frames(for: root)
        let a = try XCTUnwrap(frames.first { $0.id == "A" })
        let a1 = try XCTUnwrap(frames.first { $0.id == "A1" })
        XCTAssertEqual(a.width, 0.6, accuracy: 1e-9)
        XCTAssertEqual(a1.x, a.x, accuracy: 1e-9, "Children start at the parent's left edge")
        XCTAssertEqual(a1.width, 0.4, accuracy: 1e-9)
        XCTAssertEqual(a.width - a1.width, 0.6 * 20 / 60, accuracy: 1e-9, "The gap is the parent's own value")
        XCTAssertEqual(a1.depth, 2)
        XCTAssertEqual(a1.path, ["A", "A1"])
        // Every level, in general: children and the gap fill their parent exactly.
        for parent in frames {
            let kids = frames.filter { $0.depth == parent.depth + 1 && $0.x >= parent.x - 1e-9 && $0.x + $0.width <= parent.x + parent.width + 1e-9 }
            XCTAssertLessThanOrEqual(kids.reduce(0) { $0 + $1.width }, parent.width + 1e-9)
        }
    }

    func testLayoutFoldsRelativeToTheZoomedRootAndStopsAtTheDepthLimit() {
        var chain = node("n19", 10)
        for level in stride(from: 18, through: 0, by: -1) { chain = node("n\(level)", 10, children: [chain]) }
        let frames = FlameLayout.frames(for: chain, maxDepth: 14)
        XCTAssertEqual(frames.count, 15)
        XCTAssertEqual(frames.last?.depth, 14)
        let root = node("root", 1000, children: [node("big", 900), node("small", 8), node("tiny", 2)])
        XCTAssertEqual(FlameLayout.frames(for: root).map(\.name), ["root", "big", "small", "other (1)"])
        // Zoomed into `small` (8), its own children are judged against 8, not 1000.
        let zoomed = node("small", 8, children: [node("s1", 5), node("s2", 3)])
        XCTAssertEqual(FlameLayout.frames(for: zoomed, total: 1000).map(\.name), ["small", "s1", "s2"])
        XCTAssertEqual(FlameLayout.frames(for: zoomed, total: 1000)[1].fractionOfTotal, 0.005, accuracy: 1e-9,
                       "A share of the whole graph, not of the zoomed frame")
        XCTAssertTrue(FlameLayout.frames(for: node("idle", 0)).isEmpty)
    }

    func testHitTestingFindsTheFrameUnderAPoint() {
        let root = node("root", 100, children: [node("A", 70), node("B", 30)])
        let frames = FlameLayout.frames(for: root)
        XCTAssertEqual(FlameLayout.frame(atX: 0.5, depth: 0, in: frames)?.id, "root")
        XCTAssertEqual(FlameLayout.frame(atX: 0.69, depth: 1, in: frames)?.id, "A")
        XCTAssertEqual(FlameLayout.frame(atX: 0.7, depth: 1, in: frames)?.id, "B")
        XCTAssertNil(FlameLayout.frame(atX: 0.5, depth: 2, in: frames))
        XCTAssertNil(FlameLayout.frame(atX: 1.0, depth: 1, in: frames))
    }

    func testTopFiveRanksFramesByTheirOwnValue() {
        let root = FlameNode(id: "root", name: "root", value: 100, selfValue: 5, children: [
            FlameNode(id: "a", name: "a", value: 60, selfValue: 10, children: [node("a1", 30), node("a2", 20)]),
            node("b", 35),
        ])
        let top = root.top(3)
        XCTAssertEqual(top.map(\.id), ["b", "a1", "a2"])
        XCTAssertEqual(top.map(\.value), [35, 30, 20])
        XCTAssertEqual(top[0].fractionOfTotal, 0.35, accuracy: 1e-9)
        XCTAssertEqual(root.top(10).count, 5, "Never more than there are")
        XCTAssertEqual(root.top(2, total: 1000).first?.fractionOfTotal ?? 0, 0.035, accuracy: 1e-9)
        XCTAssertTrue(node("empty", 0).top(5).isEmpty)
    }

    // MARK: Zoom

    func testZoomResolvesAPathAndGoesUpWhenAFrameIsGone() {
        let root = node("root", 100, children: [node("A", 60, children: [node("A1", 40)]), node("B", 40)])
        let found = root.resolve(["A", "A1"])
        XCTAssertEqual(found.nodes.map(\.id), ["root", "A", "A1"])
        XCTAssertEqual(found.path, ["A", "A1"])
        let gone = root.resolve(["A", "missing", "deeper"])
        XCTAssertEqual(gone.nodes.map(\.id), ["root", "A"])
        XCTAssertEqual(gone.path, ["A"])
        XCTAssertEqual(root.resolve([]).nodes.map(\.id), ["root"])
    }

    @MainActor
    func testModelZoomsIntoFramesAndBackOut() async throws {
        let output = Self.gnuDu
        let saved = HostDetailProbe.execute
        HostDetailProbe.execute = { _, _, _, _ in Data(output.utf8) }
        defer { HostDetailProbe.execute = saved }
        let model = HostDetailModel(metric: .disk, target: target)
        model.start()
        try await waitUntil("the folder is measured") { model.reading != nil }
        XCTAssertEqual(model.zoomed?.id, "/srv/proj")
        let frames = FlameLayout.frames(for: try XCTUnwrap(model.zoomed), total: model.reading?.root.value)
        let src = try XCTUnwrap(frames.first { $0.name == "src" })
        model.zoomIn(src)
        XCTAssertEqual(model.zoomed?.id, "/srv/proj/src")
        XCTAssertEqual(model.chain.map(\.name), ["proj", "src"])
        let inner = FlameLayout.frames(for: try XCTUnwrap(model.zoomed), total: model.reading?.root.value)
        model.zoomIn(try XCTUnwrap(inner.first { $0.name == "ui" }))
        XCTAssertEqual(model.zoom, ["/srv/proj/src", "/srv/proj/src/ui"])
        model.back()
        XCTAssertEqual(model.zoomed?.name, "src")
        model.zoomOut(to: 0)
        XCTAssertEqual(model.zoom, [])
        // A frame with no children, or "other", does not zoom.
        model.zoomIn(try XCTUnwrap(frames.first { $0.name == "docs" }))
        XCTAssertEqual(model.zoom, [], "docs holds nothing under it")
        model.stop()
    }

    // MARK: Model

    @MainActor
    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out waiting until \(what)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor
    func testDiskMeasuresOnceOnOpenAndAgainOnRefresh() async throws {
        let calls = Locked<[String]>([])
        let saved = HostDetailProbe.execute
        HostDetailProbe.execute = { _, script, timeout, limit in
            calls.withLock { $0.append("\(script.contains("du -k")) \(Int(timeout)) \(limit)") }
            return Data(Self.gnuDu.utf8)
        }
        defer { HostDetailProbe.execute = saved }
        let model = HostDetailModel(metric: .disk, target: target)
        XCTAssertNil(model.reading)
        model.start()
        XCTAssertTrue(model.isRunning)
        try await waitUntil("the first measurement") { model.reading != nil && !model.isMeasuring }
        XCTAssertEqual(calls.value, ["true 60 1000000"], "A timeout and a bounded output")
        XCTAssertEqual(model.reading?.root.value, 5000 * 1024)
        model.stop()
        model.start()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(calls.value.count, 1, "Reopening keeps the reading; du can be slow")
        model.refresh()
        try await waitUntil("the second measurement") { calls.value.count == 2 && !model.isMeasuring }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(calls.value.count, 2, "DISK does not poll")
        model.stop()
    }

    @MainActor
    func testDiskShowsMeasuringFirstAndKeepsTheReadingWhenARefreshFails() async throws {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let fail = Locked(false)
        let saved = HostDetailProbe.execute
        HostDetailProbe.execute = { _, _, _, _ in
            if fail.value { throw WorkspaceFileError.message("Connection lost") }
            // Held until the test lets go, so the "Measuring…" state can be seen.
            let done = DispatchSemaphore(value: 0)
            Task { for await _ in gate { break }; done.signal() }
            done.wait()
            return Data(Self.gnuDu.utf8)
        }
        defer { HostDetailProbe.execute = saved }
        let model = HostDetailModel(metric: .disk, target: target)
        model.start()
        try await waitUntil("the measurement starts") { model.isMeasuring }
        XCTAssertNil(model.reading)
        XCTAssertNil(model.error)
        open.yield()
        try await waitUntil("the reading arrives") { model.reading != nil && !model.isMeasuring }
        fail.value = true
        model.refresh()
        try await waitUntil("the error shows") { model.error != nil }
        XCTAssertEqual(model.error, "Connection lost")
        XCTAssertNotNil(model.reading, "The last reading stays")
        model.stop()
    }

    @MainActor
    func testCPUReadsAgainAtTheIntervalOnlyWhileRunning() async throws {
        let calls = Locked(0)
        let saved = HostDetailProbe.execute
        HostDetailProbe.execute = { _, _, _, _ in
            calls.withLock { $0 += 1 }
            return Data(Self.macOutput.utf8)
        }
        defer { HostDetailProbe.execute = saved }
        let model = HostDetailModel(metric: .cpu, target: target, interval: .milliseconds(15))
        model.start()
        try await waitUntil("three readings") { calls.value >= 3 }
        XCTAssertEqual(model.reading?.root.name, "build-box")
        XCTAssertEqual(model.reading?.root.value ?? 0, 19, accuracy: 0.001)
        model.stop()
        XCTAssertFalse(model.isRunning)
        try await Task.sleep(for: .milliseconds(60))
        let stopped = calls.value
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertLessThanOrEqual(calls.value, stopped + 1, "Stopped: at most the reading under way")
        model.start()
        try await waitUntil("it reads again") { calls.value > stopped + 1 }
        model.stop()
    }

    @MainActor
    func testGPUOfAHostWithoutNVIDIAIsReadWithoutAProbe() async throws {
        let saved = HostDetailProbe.execute
        HostDetailProbe.execute = { _, _, _, _ in XCTFail("No probe is needed"); return Data() }
        defer { HostDetailProbe.execute = saved }
        let gpus = [GPUUsage(id: "mac-0", name: "Apple GPU", fraction: 0.4)]
        let model = HostDetailModel(metric: .gpu, target: HostDetailTarget(machine: nil, directory: nil, hostname: "mini", gpus: gpus))
        model.start()
        XCTAssertEqual(model.reading?.root.children.map(\.value), [40])
        model.start(HostDetailTarget(machine: nil, directory: nil, hostname: "mini",
                                     gpus: [GPUUsage(id: "mac-0", name: "Apple GPU", fraction: 0.9)]))
        XCTAssertEqual(model.reading?.root.children.map(\.value), [90], "A new sample of the GPUs shows at once")
    }

    /// A sample that changes nothing publishes nothing, and one that changes the graph publishes once.
    @MainActor
    func testALiveSamplePublishesOnlyWhatChanged() async throws {
        let calls = Locked(0)
        let changing = Locked(false)
        let saved = HostDetailProbe.execute
        HostDetailProbe.execute = { _, _, _, _ in
            let call = calls.withLock { $0 += 1; return $0 }
            let output = Self.macOutput.replacingOccurrences(of: "12.5", with: changing.value ? "\(call).5" : "12.5")
            return Data(output.utf8)
        }
        defer { HostDetailProbe.execute = saved }
        let model = HostDetailModel(metric: .cpu, target: target, interval: .milliseconds(10))
        let published = Locked(0)
        let subscription = model.objectWillChange.sink { published.withLock { $0 += 1 } }
        defer { subscription.cancel() }
        model.start()
        try await waitUntil("the first graph") { model.reading != nil && !model.isMeasuring && calls.value >= 2 }
        // Unchanged data: nothing is published, the spinner stays off.
        let quiet = (published.value, calls.value)
        try await waitUntil("more samples") { calls.value >= quiet.1 + 4 }
        XCTAssertEqual(published.value, quiet.0, "Four identical samples published nothing")
        XCTAssertFalse(model.isMeasuring)
        // Changing data: one publication per changed sample.
        changing.value = true
        let before = (published.value, calls.value)
        try await waitUntil("changing samples") { calls.value >= before.1 + 4 }
        model.stop()
        let samples = calls.value - before.1
        XCTAssertGreaterThan(published.value, before.0)
        XCTAssertLessThanOrEqual(published.value - before.0, samples + 2, "At most one publication a sample, give or take the one in flight")
    }

    /// Another folder or machine under an open popover starts over: no old graph, no old zoom.
    @MainActor
    func testAnotherFolderClearsTheGraphAndTheZoomAndMeasuresAgain() async throws {
        let saved = HostDetailProbe.execute
        HostDetailProbe.execute = { _, script, _, _ in
            let other = script.contains("/srv/other")
            return Data((other ? "70\t/srv/other\n20\t/srv/other/x\nrc=0\n" : Self.gnuDu).utf8)
        }
        defer { HostDetailProbe.execute = saved }
        let model = HostDetailModel(metric: .disk, target: target)
        model.start()
        try await waitUntil("the first folder") { model.reading != nil && !model.isMeasuring }
        let frames = FlameLayout.frames(for: try XCTUnwrap(model.zoomed))
        model.zoomIn(try XCTUnwrap(frames.first { $0.name == "src" }))
        XCTAssertFalse(model.zoom.isEmpty)

        // The GPUs and the host name change with every sample and are not a move.
        var sameFolder = target
        sameFolder.hostname = "renamed"
        model.start(sameFolder)
        XCTAssertNotNil(model.reading)
        XCTAssertFalse(model.zoom.isEmpty)

        var other = target
        other.directory = "/srv/other"
        model.start(other)
        XCTAssertNil(model.reading, "The old folder's graph is gone at once")
        XCTAssertEqual(model.zoom, [])
        XCTAssertNil(model.error)
        try await waitUntil("the other folder") { model.reading?.root.detail == "/srv/other" }
        XCTAssertEqual(model.reading?.root.value, 70 * 1024)
        model.stop()
    }

    // MARK: Colors, labels, text

    func testEachMetricHasItsOwnHueInEveryTheme() {
        for theme in WoolooTheme.all {
            let colors = HostMetric.allCases.map { FlameColors.base(for: $0, palette: theme.herdr) }
            XCTAssertEqual(Set(colors).count, colors.count, theme.id)
        }
    }

    func testFrameColorsAreStableBlendedAndReadable() {
        XCTAssertEqual(FlameColors.mix(0x000000, 0xFFFFFF, amount: 0.5), 0x808080)
        XCTAssertEqual(FlameColors.mix(0x102030, 0xFFFFFF, amount: 0), 0x102030)
        XCTAssertEqual(FlameColors.mix(0x102030, 0xFFFFFF, amount: 2), 0xFFFFFF, "Clamped")
        let first = FlameColors.fill(base: 0x89B4FA, background: 0x1E1E2E, key: "node")
        XCTAssertEqual(first, FlameColors.fill(base: 0x89B4FA, background: 0x1E1E2E, key: "node"))
        let names = (0..<20).map { FlameColors.fill(base: 0x89B4FA, background: 0x1E1E2E, key: "name\($0)") }
        XCTAssertGreaterThan(Set(names).count, 3, "Neighbours differ")
        XCTAssertEqual(FlameColors.label(on: 0xFFFFFF), 0x000000)
        XCTAssertEqual(FlameColors.label(on: 0x000000), 0xFFFFFF)
        for theme in WoolooTheme.all {
            for metric in HostMetric.allCases {
                let fill = FlameColors.fill(base: FlameColors.base(for: metric, palette: theme.herdr), background: theme.background, key: "x")
                let label = FlameColors.label(on: fill)
                XCTAssertTrue(label == 0x000000 || label == 0xFFFFFF)
            }
        }
    }

    func testLabelsAreCutToFitTheirFrame() {
        XCTAssertEqual(FlameLabel.fit("chrome", width: 200, fontSize: 11), "chrome")
        XCTAssertEqual(FlameLabel.fit("Google Chrome Helper (Renderer)", width: 80, fontSize: 11), "Google Chr…")
        XCTAssertEqual(FlameLabel.fit("anything", width: 10, fontSize: 11), "", "Not even a letter fits")
        XCTAssertEqual(FlameLabel.fit("ab", width: 8 + 13, fontSize: 11), "ab")
        XCTAssertEqual(FlameLabel.fit("abc", width: 8 + 7, fontSize: 11), "", "One glyph of room is no room for an ellipsis")
        XCTAssertLessThanOrEqual(FlameLabel.fit(String(repeating: "x", count: 100), width: 120, fontSize: 11).count, 18)
    }

    func testMetricValuesReadInTheirOwnUnits() {
        XCTAssertEqual(HostMetric.cpu.format(8.46), "8.5%")
        XCTAssertEqual(HostMetric.cpu.format(250), "250%")
        XCTAssertEqual(HostMetric.gpu.format(55), "55%")
        XCTAssertEqual(HostMetric.memory.format(2 * 1_073_741_824), "2.0 GB")
        XCTAssertEqual(HostMetric.disk.format(5 * 1_048_576), "5 MB")
        XCTAssertEqual(HostMetric.percent(0.1234), "12.3%")
        XCTAssertEqual(HostMetric.percent(0.0001), "<0.1%")
        XCTAssertEqual(HostMetric.percent(0), "0.0%")
        XCTAssertEqual(HostMetric.cpu.accessibilityAction, "Show CPU details")
        XCTAssertEqual(HostMetric.disk.accessibilityAction, "Show DISK details")
    }

    func testDiskHelpAndFolderTitleName() {
        var sample = HostSample(hostname: "h")
        sample.diskFree = 120 * 1_073_741_824
        sample.diskTotal = 500 * 1_073_741_824
        XCTAssertEqual(HostStats(sample: sample, cpuUsage: nil).diskHelp, "120 GB free of 500 GB")
        XCTAssertNil(HostStats(sample: HostSample(hostname: "h"), cpuUsage: nil).diskHelp)
        XCTAssertEqual(HostDetailTarget(machine: nil, directory: "/Users/me/wooloo/", hostname: "h", gpus: []).folderName, "wooloo")
        XCTAssertEqual(HostDetailTarget(machine: nil, directory: nil, hostname: "h", gpus: []).folderName, "Home")
        XCTAssertEqual(HostDetailTarget(machine: nil, directory: "/", hostname: "h", gpus: []).folderName, "/")
    }
}
