import Foundation

/// The live presentation of the selected tab: terminal surfaces come in, and input, resizes,
/// focus and split ratios go out. `HerdrStore` holds one while the window shows terminals;
/// the Herdr TUI's binary client endpoint (`HerdrSurfaceStream`) is today's only kind, and a
/// herdr-core connection will provide another (docs/proposals/herdr-core-backend.md, §4).
/// Every method returns at once: implementations queue their writes off the main thread.
protocol TerminalSurfaceConnection: AnyObject, Sendable {
    /// Connected, and able to send.
    var isReady: Bool { get }
    var inputError: String? { get }
    var visualGeneration: UInt64 { get }
    func discardPendingInput()
    func setTerminalPanelVisible(_ visible: Bool)
    func cancel()
    func resize(cols: Int, rows: Int, cellWidth: Int, cellHeight: Int)
    /// The window's colours and focus, which programs read through terminal queries.
    func updateHost(theme: WoolooTheme, focused: Bool)
    func focus(tabID: String)
    /// Reflect a locally chosen or repaired selection in client-owned presentations.
    func reconcileSelection(tabID: String, paneID: String?)
    @discardableResult func focus(paneID: String) -> Bool
    func focus(workspaceID: String)
    @discardableResult func setSplitRatio(tabID: String, path: [Bool], ratio: Double) -> Bool
    /// Sends typed text, a paste, a key or a mouse event to a pane; false when it could not.
    func sendInput(_ event: HerdrInputEvent, to paneID: String) -> Bool
    func sendPopupInput(_ event: HerdrInputEvent, terminalID: String) -> Bool
    func closePopup() -> Bool
    /// Pastes `text` into a pane only if it can be written in this call, as typing would be, and
    /// otherwise queues nothing: unlike `sendInput`, which holds input for later. `bracketedOnly`
    /// refuses a presentation that knows the program did not ask for a bracketed paste.
    func pasteNow(_ text: String, to paneID: String, bracketedOnly: Bool) -> TerminalPasteOutcome
    /// Finds text in a pane's terminal, scrollback included, and shows the next match, older or
    /// newer; nil when nothing matches or the presentation cannot search (the TUI's). It can
    /// search a long scrollback, so it blocks its thread. `request` numbers finds in the order
    /// they were asked for: one that begins after a newer one does nothing.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    func find(_ query: String, in paneID: String, older: Bool, request: UInt64) -> TerminalFindResult?
    /// Ends a search and removes its highlight.
    func endFind()
    /// Runs the search again after its pane was attached again; nil, doing nothing, unless the
    /// window's search is still that query on that pane.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    func restartFind(_ query: String, in paneID: String, request: UInt64) -> TerminalFindResult?
    /// Where the search in `paneID` stands, read without touching the terminal; nil when it has none.
    func findStatus(in paneID: String) -> TerminalFindStatus?
    /// How many lines the emulator of `paneID` holds (screen and scrollback): what a search there reaches.
    func searchedLines(in paneID: String) -> Int?
    /// A new find opened on `paneID`: tries once per attachment a deeper attach beside the displayed one (#483).
    func widenHistory(in paneID: String)
    /// Someone wants the older lines of `paneID` (scrolled past the top, selected everything): a pane whose screen came first
    /// gets its history now (#561). Nothing on a pane that has it.
    func loadHistory(in paneID: String)
    /// The find bar closed: a deeper attach still being painted is dropped.
    func cancelWidening()
    /// Reads the text of a pane's selection in absolute scrollback coordinates (start inclusive,
    /// end column exclusive), or nil when the presentation has no client scrollback or the
    /// selection's generation no longer matches.
    func selectedText(in paneID: String, generation: UInt64,
                      fromRow startRow: Int, column startColumn: Int,
                      toRow endRow: Int, column endColumn: Int) -> String?
}

/// What `pasteNow` did. Only `sent` wrote anything.
enum TerminalPasteOutcome: Equatable, Sendable {
    /// Handed to the connection in that call.
    case sent
    /// It could not be written now, so nothing was written or queued.
    case notReady
    /// The program has not asked for bracketed paste and the caller wanted one.
    case notBracketed
}

/// Where a terminal search stands: the shown match's place among all of them, 1 the newest.
struct TerminalFindResult: Equatable, Sendable {
    let index: Int
    let total: Int
}

/// How far a search has got: what the find bar's label is made of.
struct TerminalFindStatus: Equatable, Sendable {
    let total: Int
    /// The selected match, 1 the newest; nil when none is selected yet.
    let index: Int?
    let complete: Bool

    /// The bar's text for a search that has this status, and "" before there is one.
    static func label(_ status: TerminalFindStatus?, searched: Bool) -> String {
        // No search: nothing yet, or the pane closed. Neither is "No results".
        guard let status else { return "" }
        if !status.complete { return status.total > 0 ? "\(status.total)+" : "Searching…" }
        guard status.total > 0 else { return "No results" }
        guard let index = status.index else { return "\(status.total) results" }
        return "\(index) of \(status.total)"
    }
}

extension TerminalSurfaceConnection {
    var inputError: String? { nil }
    var visualGeneration: UInt64 { 0 }
    func discardPendingInput() {}
    func setTerminalPanelVisible(_ visible: Bool) {}
    func reconcileSelection(tabID: String, paneID: String?) {}

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    func find(_ query: String, in paneID: String, older: Bool, request: UInt64) -> TerminalFindResult? { nil }
    func endFind() {}
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork.run")
    func restartFind(_ query: String, in paneID: String, request: UInt64) -> TerminalFindResult? { nil }
    func findStatus(in paneID: String) -> TerminalFindStatus? { nil }
    func searchedLines(in paneID: String) -> Int? { nil }
    func widenHistory(in paneID: String) {}
    func loadHistory(in paneID: String) {}
    func cancelWidening() {}
    func setSelection(_ selection: TerminalSelectedRows?) {}
    func selectedText(in paneID: String, generation: UInt64,
                      fromRow startRow: Int, column startColumn: Int,
                      toRow endRow: Int, column endColumn: Int) -> String? { nil }
}

extension HerdrSurfaceStream: TerminalSurfaceConnection {}

/// A surface connection that can be run: it connects, reports readiness, and delivers surfaces,
/// agent projections and clipboard writes until the connection ends. `run` blocks; `HerdrStore`
/// calls it on a thread of its own.
protocol TerminalPresentation: TerminalSurfaceConnection {
    func run(cols: Int, rows: Int, cellWidth: Int, cellHeight: Int,
             onReady: () -> Void, onSurface: (HerdrSurface) -> Void,
             onAgents: ((HerdrAgentProjection) -> Void)?,
             onClipboard: ((String) -> Void)?) throws
}

/// Makes the live presentation for a connection; one per attempt, since a connection that
/// ended is not reused.
protocol TerminalPresentationProvider: Sendable {
    func makePresentation(timeouts: HerdrEndpointTimeouts) -> any TerminalPresentation
}

extension TUISessionBackend: TerminalPresentationProvider {
    func makePresentation(timeouts: HerdrEndpointTimeouts) -> any TerminalPresentation {
        TUITerminalPresentation(stream: HerdrSurfaceStream(timeouts: timeouts), path: surfacePath)
    }
}

/// The Herdr TUI's binary client endpoint (`herdr-client.sock`) at a known path.
final class TUITerminalPresentation: TerminalPresentation, @unchecked Sendable {
    private let stream: HerdrSurfaceStream
    private let path: String

    init(stream: HerdrSurfaceStream, path: String) {
        self.stream = stream
        self.path = path
    }

    func run(cols: Int, rows: Int, cellWidth: Int, cellHeight: Int,
             onReady: () -> Void, onSurface: (HerdrSurface) -> Void,
             onAgents: ((HerdrAgentProjection) -> Void)?,
             onClipboard: ((String) -> Void)?) throws {
        try stream.run(path: path, cols: cols, rows: rows, cellWidth: cellWidth, cellHeight: cellHeight,
                       onReady: onReady, onSurface: onSurface, onAgents: onAgents, onClipboard: onClipboard)
    }

    var isReady: Bool { stream.isReady }
    func cancel() { stream.cancel() }
    func resize(cols: Int, rows: Int, cellWidth: Int, cellHeight: Int) {
        stream.resize(cols: cols, rows: rows, cellWidth: cellWidth, cellHeight: cellHeight)
    }
    func updateHost(theme: WoolooTheme, focused: Bool) { stream.updateHost(theme: theme, focused: focused) }
    func focus(tabID: String) { stream.focus(tabID: tabID) }
    @discardableResult func focus(paneID: String) -> Bool { stream.focus(paneID: paneID) }
    func focus(workspaceID: String) { stream.focus(workspaceID: workspaceID) }
    @discardableResult func setSplitRatio(tabID: String, path: [Bool], ratio: Double) -> Bool {
        stream.setSplitRatio(tabID: tabID, path: path, ratio: ratio)
    }
    func sendInput(_ event: HerdrInputEvent, to paneID: String) -> Bool { stream.sendInput(event, to: paneID) }
    func sendPopupInput(_ event: HerdrInputEvent, terminalID: String) -> Bool {
        stream.sendPopupInput(event, terminalID: terminalID)
    }
    func closePopup() -> Bool { stream.closePopup() }
    func pasteNow(_ text: String, to paneID: String, bracketedOnly: Bool) -> TerminalPasteOutcome {
        stream.pasteNow(text, to: paneID, bracketedOnly: bracketedOnly)
    }
}
