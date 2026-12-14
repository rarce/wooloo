/// `CoreConnection` records terminal metrics for the app, which needs AppKit. The tool records none.
final class TerminalPipelineMetrics: Sendable {
    static let shared: TerminalPipelineMetrics? = nil
    static func now() -> UInt64 { 0 }
    func record(_ event: String, fields: [String: String]) {}
    func interval(_ name: String, start: UInt64, end: UInt64) {}
}
