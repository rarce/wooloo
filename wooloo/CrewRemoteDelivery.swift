import Foundation

/// Whether a send to a role on a machine that core answered with `cancelled` or a timeout was typed and submitted, from what the role's
/// screen shows (`openspec/changes/crew-remote-hosts/design.md`, "Phase 3", M4). Pure and Foundation-only.
enum CrewRemoteDelivery {
    /// **False until live check 7 (task 6.2) has defined, on a Mac with a real Claude, what the echo of a submitted message looks like.** The
    /// design says that until then nothing is reported delivered by reading. The gate is `resolution(for:...)`, the one place a verdict becomes
    /// a reply.
    static let deliveredByReading = false

    /// What `terminal.get` said of the recipient: before the send and after it.
    struct Snapshot: Equatable, Sendable {
        var turn: UInt64?
        var state: String?
        var statusMs: Int64?
    }

    enum Why: Equatable, Sendable {
        /// The read said it is not the whole screen and scrollback asked for.
        case incomplete
        /// The nonce is nowhere in it (rotated away, or never typed).
        case notFound
        /// The screen shows no input box, so nothing can be told to be outside it.
        case noInputBox
        /// The read failed.
        case unread
    }

    enum Verdict: Equatable, Sendable {
        /// Outside the box, on a line that begins with the header, with a sign that it was submitted.
        case delivered
        /// On a submitted line that does not begin with the header: core appended it to text that was already in the input.
        case joinedToDraft
        /// Typed, but nothing shows it was submitted: in the input box, or outside it with no sign.
        case typed
        case unknown(Why)
    }

    /// The one of two readings of the same send that says more, the first when they say as much. A read that failed or was cut says nothing; a
    /// screen without the message, less than one that shows it (`noInputBox` does).
    static func stronger(_ first: Verdict, _ second: Verdict) -> Verdict {
        func rank(_ verdict: Verdict) -> Int {
            switch verdict {
            case .unknown(.unread): 0
            case .unknown(.incomplete): 1
            case .unknown(.notFound): 2
            case .unknown(.noInputBox): 3
            case .typed: 4
            case .joinedToDraft: 5
            case .delivered: 6
            }
        }
        return rank(second) > rank(first) ? second : first
    }

    /// Claude's mark in front of a submitted message in the transcript, and in front of the prompt.
    private static let echoMarks: Set<Character> = [">", "❯", "›"]

    static func judge(screen: String, complete: Bool, nonce: String, before: Snapshot, after: Snapshot) -> Verdict {
        guard complete else { return .unknown(.incomplete) }
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let header = "[crew message \(nonce) from"
        let mentions = lines.indices.filter { lines[$0].contains(nonce) }
        guard !mentions.isEmpty else { return .unknown(.notFound) }
        guard let box = inputBox(in: lines) else { return .unknown(.noInputBox) }
        let outside = mentions.filter { !box.contains($0) && lines[$0].contains("[crew message \(nonce)") }
        guard let index = outside.last else {
            // Only inside the box, or only the closing line of a message whose header is not on the screen.
            return mentions.contains { box.contains($0) } ? .typed : .unknown(.incomplete)
        }
        let (rest, marked) = strippingEchoMark(lines[index])
        guard rest.hasPrefix(header) else { return .joinedToDraft }
        let advanced = (after.turn ?? 0) > (before.turn ?? 0) && after.turn != nil
        let working = after.state == "working" && after.statusMs != nil && after.statusMs != before.statusMs
        return advanced || working || marked ? .delivered : .typed
    }

    /// What the person is told, with the nonce's id: a success only for `delivered` when `switchOn`, else an uncertain detail. **The only place
    /// that turns a verdict into a reply**: while the switch is off nothing is `confirmed`.
    enum Resolution: Equatable, Sendable {
        case confirmed(String)
        case uncertain(String)
    }

    static func resolution(for verdict: Verdict, id: String, role: String, address: String, switchOn: Bool = deliveredByReading) -> Resolution {
        let ask = "Ask \(role), or send again yourself; it was not resent."
        switch verdict {
        case .delivered, .joinedToDraft:
            if !switchOn {
                return .uncertain("Message \(id) to \(role) (\(address)) was typed, not confirmed submitted (the check of its screen is not validated yet). " + ask)
            }
            if verdict == .delivered { return .confirmed("confirmed by reading \(address)") }
            return .uncertain("Message \(id) to \(role) was submitted joined to text that was already in its input, so it is not delivered as sent. " + ask)
        case .typed:
            return .uncertain("Message \(id) to \(role) (\(address)) was typed, not confirmed submitted. " + ask)
        case .unknown(let why):
            let reason: String
            switch why {
            case .incomplete: reason = "its screen could not be read whole"
            case .notFound: reason = "the message is not on its screen (it may have scrolled away, or never been typed)"
            case .noInputBox: reason = "its screen shows no input box, so where the message sits cannot be told"
            case .unread: reason = "its screen could not be read"
            }
            return .uncertain("Cannot confirm \(id) to \(role) (\(address)): \(reason). " + ask)
        }
    }

    // MARK: The input box

    /// The line indices of the input box: the last box on the screen drawn between two rules whose first line starts with the prompt mark. The
    /// same rule as `PromptDraft` (`CrewRestart.swift`), copied while #513 changes that file; task 3.5 unifies them.
    static func inputBox(in lines: [String]) -> Range<Int>? {
        let rules = lines.indices.filter { isRule(lines[$0]) }
        guard rules.count >= 2, let bottom = rules.last, let top = rules.dropLast().last, bottom - top >= 2 else { return nil }
        let first = content(lines[top + 1])
        guard let mark = first.first, echoMarks.contains(mark) else { return nil }
        return top..<(bottom + 1)
    }

    private static let ruleCharacters: Set<Character> = ["─", "━", "═", "╌", "┄", "╭", "╮", "╰", "╯", "┌", "┐", "└", "┘"]

    private static func isRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count >= 8 && trimmed.allSatisfy { ruleCharacters.contains($0) }
    }

    private static func content(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        for side in ["│", "┃", "|"] {
            if text.hasPrefix(side) { text.removeFirst() }
            if text.hasSuffix(side) { text.removeLast() }
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// The line without leading spaces and one echo mark with the spaces after it, and whether there was a mark.
    private static func strippingEchoMark(_ line: String) -> (String, Bool) {
        var text = Substring(line.trimmingCharacters(in: .whitespaces))
        guard let first = text.first, echoMarks.contains(first) else { return (String(text), false) }
        text = text.dropFirst()
        return (String(text.drop { $0 == " " || $0 == "\t" }), true)
    }
}
