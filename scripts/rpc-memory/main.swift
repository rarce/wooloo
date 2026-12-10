import Darwin
import Foundation

// Link the production transport without AppKit or optional drawing instrumentation.
final class TerminalPipelineMetrics {
    static let shared: TerminalPipelineMetrics? = nil
    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func record(_ name: String, fields: [String: String]) {}
    func interval(_ name: String, start: UInt64, end: UInt64) {}
}

let done = DispatchSemaphore(value: 0)
Thread.detachNewThread {
    do {
        let transport = try ProcessCoreTransport(executable: "/usr/bin/python3", arguments: [CommandLine.arguments[1]])
        let connection = CoreConnection(transport: transport)
        try connection.open()
        defer { connection.close() }

        func request() throws {
            let list = try connection.call("terminal.list", as: CoreListResult.self)
            precondition(list.terminals.count == 40 && list.terminals.last?.address == "terminal-39")
        }

        let baseline = CommandLine.arguments[2] == "control"
        var warmBytes = 0
        var finalGrowth = 0
        for index in 0...2000 {
            if baseline {
                try request()
            } else {
                try autoreleasepool { try request() }
            }
            if index.isMultiple(of: 100) {
                var stats = malloc_statistics_t()
                malloc_zone_statistics(nil, &stats)
                print(index, stats.blocks_in_use, stats.size_in_use)
                if index == 600 { warmBytes = stats.size_in_use }
                if index >= 600 {
                    finalGrowth = Int(stats.size_in_use) - warmBytes
                    precondition(baseline || finalGrowth <= 1_048_576, "RPC memory exceeded the growth budget")
                }
            }
        }
        precondition(!baseline || finalGrowth > 1_048_576, "Control failed to reproduce growth")
    } catch {
        fatalError("RPC memory benchmark failed: \(error)")
    }
    done.signal()
}
done.wait()
