/// The app's needs AppKit. This one records nothing, as `wooloo-crew`'s does.
final class TerminalPipelineMetrics: Sendable {
    static let shared: TerminalPipelineMetrics? = nil
    static func now() -> UInt64 { 0 }
    func record(_ event: String, fields: [String: String]) {}
    func process(label: String, remote: Bool, start: UInt64, nanos: UInt64, bytes: Int, status: Int32?) {}
    func interval(_ name: String, start: UInt64, end: UInt64) {}
    static func spanShown(_ name: String, start: UInt64, detail: String) {}
}
