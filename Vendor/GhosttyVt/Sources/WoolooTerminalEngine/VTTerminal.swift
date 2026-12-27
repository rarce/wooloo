import Foundation
import GhosttyVt

// A terminal emulator for herdr-core's raw terminal output (docs/proposals/herdr-core-backend.md,
// Phase 4): bytes in, a grid of cells with dirty rows out, plus the bytes the terminal must send
// back to the program (query answers) and encoders for keys, pastes and focus that follow the
// program's modes. It wraps libghostty-vt; nothing here depends on wooloo's own types.

public struct TerminalRGB: Hashable, Sendable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8

    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// `#rrggbb`, the form herdr-core's display facts take.
    public var hex: String { String(format: "#%02x%02x%02x", r, g, b) }
}

public struct TerminalCellStyle: OptionSet, Hashable, Sendable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let bold = TerminalCellStyle(rawValue: 1 << 0)
    public static let italic = TerminalCellStyle(rawValue: 1 << 1)
    public static let faint = TerminalCellStyle(rawValue: 1 << 2)
    public static let blink = TerminalCellStyle(rawValue: 1 << 3)
    public static let inverse = TerminalCellStyle(rawValue: 1 << 4)
    public static let invisible = TerminalCellStyle(rawValue: 1 << 5)
    public static let strikethrough = TerminalCellStyle(rawValue: 1 << 6)
    public static let overline = TerminalCellStyle(rawValue: 1 << 7)
    /// Any underline style (single, double, curly, dotted or dashed).
    public static let underline = TerminalCellStyle(rawValue: 1 << 8)
}

public struct TerminalCell: Hashable, Sendable {
    public enum Width: UInt8, Sendable {
        case narrow = 1
        case wide = 2
        /// The second column of a wide character, drawn by the cell before it.
        case spacer = 0
    }

    /// The cell's grapheme, empty for a blank cell.
    public var text: String
    /// Resolved colours; nil means the terminal's default.
    public var foreground: TerminalRGB?
    public var background: TerminalRGB?
    public var style: TerminalCellStyle
    public var width: Width

    public init(text: String = "", foreground: TerminalRGB? = nil, background: TerminalRGB? = nil,
                style: TerminalCellStyle = [], width: Width = .narrow) {
        self.text = text
        self.foreground = foreground
        self.background = background
        self.style = style
        self.width = width
    }
}

public struct TerminalCursor: Hashable, Sendable {
    public enum Shape: Sendable { case block, bar, underline, hollowBlock }

    public var x: Int
    public var y: Int
    public var visible: Bool
    public var shape: Shape
}

/// What changed since the previous frame. `rows` holds only the rows that need drawing again,
/// every row when `full` is true.
public struct TerminalFrame: Sendable {
    public let cols: Int
    public let rowCount: Int
    public let full: Bool
    public let rows: [Int: [TerminalCell]]
    public let cursor: TerminalCursor?
    public let foreground: TerminalRGB
    public let background: TerminalRGB
}

public struct TerminalScrollbackState: Equatable, Sendable {
    public let generation: UInt64
    public let topRow: Int
    public let minRow: Int
    public let totalRows: Int
    public let cols: Int
    public let viewportRows: Int
    public let isAlternateScreen: Bool

    public init(generation: UInt64, topRow: Int, minRow: Int, totalRows: Int,
                cols: Int, viewportRows: Int, isAlternateScreen: Bool) {
        self.generation = generation
        self.topRow = topRow
        self.minRow = minRow
        self.totalRows = totalRows
        self.cols = cols
        self.viewportRows = viewportRows
        self.isAlternateScreen = isAlternateScreen
    }
}

/// The kitty graphics memory budget, one set of numbers for every place that holds images.
public enum KittyImageBudget {
    /// Decoded bytes one emulator keeps per screen, and one snapshot or watcher holds. libghostty's
    /// own default (10 MB) holds only two or three browser screenshots.
    public static let storageLimit: UInt64 = 32 * 1024 * 1024
    /// Decoded bytes all the snapshots and watchers of one presentation hold together.
    public static let presentationLimit = 128 * 1024 * 1024
}

/// One virtual placement (Unicode placeholders) of a kitty image.
public struct TerminalImagePlacement: Equatable, Sendable {
    public var placementID: UInt32
    /// Zero when the program gave no size: the placement then follows the image.
    public var columns: UInt32
    public var rows: UInt32
    public var xOffset: UInt32 = 0
    public var yOffset: UInt32 = 0
    public var sourceX: UInt32 = 0
    public var sourceY: UInt32 = 0
    public var sourceWidth: UInt32 = 0
    public var sourceHeight: UInt32 = 0
    public var z: Int32 = 0

    public init(placementID: UInt32, columns: UInt32, rows: UInt32) {
        self.placementID = placementID
        self.columns = columns
        self.rows = rows
    }
}

/// An image the program transmitted that Unicode placeholders show, with its pixels copied out
/// of the emulator. Memory only: these are screenshots.
public struct TerminalImageRecord: Equatable, Sendable {
    public let id: UInt32
    public let width: Int
    public let height: Int
    public let format: TerminalImage.Format
    public let pixels: Data
    public var placements: [TerminalImagePlacement]
    /// Whether the image was on the alternate screen.
    public let alternateScreen: Bool

    public var byteCount: Int { pixels.count }

    public init(id: UInt32, width: Int, height: Int, format: TerminalImage.Format, pixels: Data,
                placements: [TerminalImagePlacement], alternateScreen: Bool = false) {
        self.id = id
        self.width = width
        self.height = height
        self.format = format
        self.pixels = pixels
        self.placements = placements
        self.alternateScreen = alternateScreen
    }
}

/// The images of one terminal, oldest first.
public struct TerminalImageSet: Equatable, Sendable {
    public var images: [TerminalImageRecord]

    public init(images: [TerminalImageRecord] = []) { self.images = images }

    public var isEmpty: Bool { images.isEmpty }
    public var byteCount: Int { images.reduce(0) { $0 + $1.byteCount } }

    /// This set with `newer`'s images on top: an image with the same id and screen is replaced.
    public func merging(_ newer: TerminalImageSet) -> TerminalImageSet {
        var merged = images.filter { old in !newer.images.contains { $0.id == old.id && $0.alternateScreen == old.alternateScreen } }
        merged += newer.images
        return TerminalImageSet(images: merged)
    }

    /// The newest images that fit in `limit` decoded bytes.
    public func trimmed(toBytes limit: Int) -> TerminalImageSet {
        var total = byteCount
        var kept = images
        while total > limit, !kept.isEmpty { total -= kept.removeFirst().byteCount }
        return TerminalImageSet(images: kept)
    }
}

public enum VTTerminalError: Error, Equatable {
    case failed(String, Int32)
}

/// One terminal emulator. Not thread-safe: use it from one thread or queue at a time.
public final class VTTerminal {
    private var terminal: GhosttyTerminal?
    private var renderState: GhosttyRenderState?
    private var rowIterator: GhosttyRenderStateRowIterator?
    private var rowCells: GhosttyRenderStateRowCells?
    private var keyEncoder: GhosttyKeyEncoder?
    private var keyEvent: GhosttyKeyEvent?
    private var mouseEncoder: GhosttyMouseEncoder?
    private var mouseEvent: GhosttyMouseEvent?
    private var imageIterator: GhosttyRenderStateImageIterator?
    private var search: VTSearchIndex?
    private var selectionPins: [Bool: SelectionPin] = [:]
    private var shownImagesGeneration: UInt64 = 0
    /// Converted pixels of the images last shown, by `imageID:generation`.
    private var imagePixels: [String: (data: Data, format: TerminalImage.Format)] = [:]
    private var cellWidth = 8
    private var cellHeight = 16

    /// Bytes the terminal answers the program with, such as replies to queries herdr-core
    /// forwards to the viewer. Send them as `AUTOMATIC_INPUT` when the attach allows it.
    public var onReply: ((Data) -> Void)?
    /// How many replies it made, whether or not anyone took them.
    public private(set) var replyCount = 0
    /// Replies are dropped while this is above zero (see `withoutReplies`).
    private var repliesSuppressed = 0
    /// The title the program set.
    public var onTitle: ((String) -> Void)?
    /// Text the program put on the system clipboard (OSC 52, OSC 1337 Copy or OSC 5522), at
    /// most `maximumClipboardBytes`. Without it the terminal refuses clipboard writes.
    public var onClipboard: ((String) -> Void)?
    public static let maximumClipboardBytes = 1024 * 1024

    public private(set) var cols: Int
    public private(set) var rows: Int
    public private(set) var historyGeneration: UInt64 = 0
    public private(set) var prunedRows: Int = 0
    private var historyAnchor: GhosttyTrackedGridRef?
    private var blankRowMark: GhosttyTrackedGridRef?

    /// What an emulator that shows a terminal keeps of its history: the cap herdr-app uses. libghostty's
    /// own default is 10,000 bytes, which is one page: about 1,000 lines at 80 columns and 250 at 200.
    public static let defaultScrollbackBytes = 10 << 20

    /// `scrollbackBytes` caps the history kept above the screen (libghostty keeps whole pages, so it
    /// is a little over). With 0 it keeps at most the page libghostty always holds (the header says 0
    /// disables scrollback; what we observe is about one page), for emulators nobody scrolls.
    public init(cols: Int, rows: Int, scrollbackBytes: Int = VTTerminal.defaultScrollbackBytes) throws {
        _ = VTSystem.installed
        self.cols = max(cols, 1)
        self.rows = max(rows, 1)
        try check(ghostty_terminal_new(nil, &terminal, UInt16(clamping: self.cols), UInt16(clamping: self.rows)),
                  "terminal_new")
        try check(ghostty_render_state_new(nil, &renderState), "render_state_new")
        try check(ghostty_render_state_row_iterator_new(nil, &rowIterator), "row_iterator_new")
        try check(ghostty_render_state_row_cells_new(nil, &rowCells), "row_cells_new")
        try check(ghostty_key_encoder_new(nil, &keyEncoder), "key_encoder_new")
        try check(ghostty_key_event_new(nil, &keyEvent), "key_event_new")
        try check(ghostty_mouse_encoder_new(nil, &mouseEncoder), "mouse_encoder_new")
        try check(ghostty_mouse_event_new(nil, &mouseEvent), "mouse_event_new")
        try check(ghostty_render_state_image_iterator_new(nil, &imageIterator), "image_iterator_new")
        let userdata = Unmanaged.passUnretained(self).toOpaque()
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_USERDATA, userdata)
        let writePty: GhosttyTerminalWritePtyFn = { _, userdata, data, length in
            guard let userdata, let data, length > 0 else { return }
            let owner = Unmanaged<VTTerminal>.fromOpaque(userdata).takeUnretainedValue()
            guard owner.repliesSuppressed == 0 else { return }
            owner.replyCount += 1
            owner.onReply?(Data(bytes: data, count: length))
        }
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(writePty, to: UnsafeRawPointer.self))
        let titleChanged: GhosttyTerminalTitleChangedFn = { terminal, userdata in
            guard let userdata else { return }
            let owner = Unmanaged<VTTerminal>.fromOpaque(userdata).takeUnretainedValue()
            var title = GhosttyString()
            guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_TITLE, &title) == GHOSTTY_SUCCESS else { return }
            owner.onTitle?(title.string)
        }
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_TITLE_CHANGED,
                                 unsafeBitCast(titleChanged, to: UnsafeRawPointer.self))
        let clipboardWrite: GhosttyTerminalClipboardWriteFn = { _, userdata, write in
            guard let write else { return }
            var reply = GhosttyClipboardWriteReply()
            reply.size = MemoryLayout<GhosttyClipboardWriteReply>.size
            reply.result = GHOSTTY_CLIPBOARD_WRITE_RESULT_UNSUPPORTED
            defer { write.pointee.reply?(write, &reply) }
            guard let userdata else { return }
            let owner = Unmanaged<VTTerminal>.fromOpaque(userdata).takeUnretainedValue()
            guard let text = VTTerminal.clipboardText(write.pointee), let onClipboard = owner.onClipboard else { return }
            onClipboard(text)
            reply.result = GHOSTTY_CLIPBOARD_WRITE_RESULT_SUCCESS
        }
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE,
                                 unsafeBitCast(clipboardWrite, to: UnsafeRawPointer.self))
        var scrollbackLimit = scrollbackBytes
        _ = withUnsafePointer(to: &scrollbackLimit) {
            ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, UnsafeRawPointer($0))
        }
        var imageLimit = KittyImageBudget.storageLimit
        _ = withUnsafePointer(to: &imageLimit) {
            ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, UnsafeRawPointer($0))
        }
        // OSC 5522 writes buffer up to this before the callback; OSC 52 is bounded by its sequence.
        var clipboardLimit = Self.maximumClipboardBytes
        _ = withUnsafePointer(to: &clipboardLimit) {
            ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE_MAX_BYTES, UnsafeRawPointer($0))
        }
    }

    deinit {
        ghostty_tracked_grid_ref_free(historyAnchor)
        for pin in selectionPins.values { ghostty_tracked_grid_ref_free(pin.row) }
        ghostty_tracked_grid_ref_free(blankRowMark)
        ghostty_render_state_image_iterator_free(imageIterator)
        ghostty_mouse_event_free(mouseEvent)
        ghostty_mouse_encoder_free(mouseEncoder)
        ghostty_key_event_free(keyEvent)
        ghostty_key_encoder_free(keyEncoder)
        ghostty_render_state_row_cells_free(rowCells)
        ghostty_render_state_row_iterator_free(rowIterator)
        ghostty_render_state_free(renderState)
        ghostty_terminal_free(terminal)
    }

    private func check(_ result: GhosttyResult, _ call: String) throws {
        guard result == GHOSTTY_SUCCESS else { throw VTTerminalError.failed(call, Int32(result.rawValue)) }
    }

    // MARK: Input from the program

    /// Feeds the program's output.
    public func write(_ data: Data) {
        guard !data.isEmpty else { return }
        tracked {
            data.withUnsafeBytes { buffer in
                guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else { return }
                ghostty_terminal_vt_write(terminal, base, buffer.count)
            }
        }
    }

    /// Feeds output up to and including the first byte that leaves the parser between
    /// sequences (not inside an escape sequence or a partial UTF-8 character), and returns how
    /// many bytes it took: 0 when the stream is already there, `data.count` with `reached`
    /// false when `data` never gets there. The rest is for a later call.
    public func writeToGround(_ data: Data) -> (consumed: Int, reached: Bool) {
        var stop = GhosttyTerminalWriteStop()
        stop.size = MemoryLayout<GhosttyTerminalWriteStop>.size
        var result = GHOSTTY_NO_VALUE
        tracked {
            if data.isEmpty {
                result = ghostty_terminal_vt_write_until(terminal, nil, 0, GHOSTTY_TERMINAL_BOUNDARY_GROUND.rawValue, &stop)
            } else {
                data.withUnsafeBytes { buffer in
                    guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else { return }
                    result = ghostty_terminal_vt_write_until(terminal, base, buffer.count,
                                                             GHOSTTY_TERMINAL_BOUNDARY_GROUND.rawValue, &stop)
                }
            }
        }
        // NO_VALUE: the whole input was consumed without reaching a boundary.
        guard result == GHOSTTY_SUCCESS else { return (result == GHOSTTY_NO_VALUE ? data.count : 0, false) }
        return (stop.consumed, true)
    }

    /// Whether the parser is between sequences, where bytes of our own can be inserted.
    public var isAtGround: Bool { writeToGround(Data()).reached }

    /// Runs a write of the program's output and keeps the scrollback bookkeeping.
    private func tracked(_ body: () -> Void) {
        let oldAlt = isAlternateScreen
        let oldBar = scrollPosition
        let oldAnchorY = max(0, oldBar.total - oldBar.length)
        var anchored = false
        if !oldAlt, oldBar.total > 0 {
            let point = GhosttyPoint(
                tag: GHOSTTY_POINT_TAG_SCREEN,
                value: GhosttyPointValue(coordinate: GhosttyPointCoordinate(x: 0, y: UInt32(clamping: oldAnchorY)))
            )
            if let historyAnchor {
                anchored = ghostty_tracked_grid_ref_set(historyAnchor, terminal, point) == GHOSTTY_SUCCESS
            } else {
                var tracked: GhosttyTrackedGridRef?
                if ghostty_terminal_grid_ref_track(terminal, point, &tracked) == GHOSTTY_SUCCESS, let tracked {
                    historyAnchor = tracked
                    anchored = true
                }
            }
        }
        body()
        let newAlt = isAlternateScreen
        let newBar = scrollPosition
        if newAlt != oldAlt {
            historyGeneration &+= 1
            prunedRows = 0
        } else if !newAlt {
            if oldBar.total > oldBar.length && newBar.total <= newBar.length {
                historyGeneration &+= 1
                prunedRows = 0
            } else if anchored, let historyAnchor {
                var coord = GhosttyPointCoordinate()
                let resolved = ghostty_tracked_grid_ref_point(historyAnchor, GHOSTTY_POINT_TAG_SCREEN, &coord)
                if resolved != GHOSTTY_SUCCESS || Int(coord.y) > oldAnchorY {
                    historyGeneration &+= 1
                    prunedRows = 0
                } else if Int(coord.y) < oldAnchorY {
                    prunedRows += oldAnchorY - Int(coord.y)
                }
            } else if newBar.total < oldBar.total {
                historyGeneration &+= 1
                prunedRows = 0
            }
        }
    }

    public func resize(cols: Int, rows: Int, cellWidth: Int, cellHeight: Int) throws {
        let newCols = max(cols, 1)
        let newRows = max(rows, 1)
        let resized = newCols != self.cols || newRows != self.rows
        self.cols = newCols
        self.rows = newRows
        self.cellWidth = max(cellWidth, 1)
        self.cellHeight = max(cellHeight, 1)
        try check(ghostty_terminal_resize(terminal, UInt16(clamping: self.cols), UInt16(clamping: self.rows),
                                          UInt32(clamping: max(cellWidth, 1)), UInt32(clamping: max(cellHeight, 1))),
                  "terminal_resize")
        if resized {
            historyGeneration &+= 1
            prunedRows = 0
        }
    }

    /// The window's colours, which the terminal uses for its defaults and colour queries.
    public func setColors(foreground: TerminalRGB, background: TerminalRGB, cursor: TerminalRGB?) {
        var fg = GhosttyColorRgb(r: foreground.r, g: foreground.g, b: foreground.b)
        var bg = GhosttyColorRgb(r: background.r, g: background.g, b: background.b)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &fg)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &bg)
        if let cursor {
            var color = GhosttyColorRgb(r: cursor.r, g: cursor.g, b: cursor.b)
            _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &color)
        } else {
            _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, nil)
        }
    }

    /// The first colours of the 256-colour palette (the window theme's ANSI colours); the rest
    /// keep the standard colour cube and grey ramp.
    public func setPalette(_ ansi: [TerminalRGB]) {
        var palette = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: 256)
        let levels: [UInt8] = [0, 95, 135, 175, 215, 255]
        for index in 16..<232 {
            let n = index - 16
            palette[index] = GhosttyColorRgb(r: levels[n / 36], g: levels[(n / 6) % 6], b: levels[n % 6])
        }
        for index in 232..<256 {
            let level = UInt8(8 + (index - 232) * 10)
            palette[index] = GhosttyColorRgb(r: level, g: level, b: level)
        }
        let defaults: [TerminalRGB] = [
            .init(0, 0, 0), .init(205, 49, 49), .init(13, 188, 121), .init(229, 229, 16), .init(36, 114, 200),
            .init(188, 63, 188), .init(17, 168, 205), .init(229, 229, 229), .init(102, 102, 102),
            .init(241, 76, 76), .init(35, 209, 139), .init(245, 245, 67), .init(59, 142, 234),
            .init(214, 112, 214), .init(41, 184, 219), .init(255, 255, 255),
        ]
        for index in 0..<16 {
            let color = index < ansi.count ? ansi[index] : defaults[index]
            palette[index] = GhosttyColorRgb(r: color.r, g: color.g, b: color.b)
        }
        palette.withUnsafeMutableBufferPointer { buffer in
            _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, buffer.baseAddress)
        }
    }

    /// Whether the program asked for a terminal mode, such as 2004 (bracketed paste).
    public func mode(_ value: UInt16, ansi: Bool = false) -> Bool {
        var config = GhosttyTerminalModeConfig(mode: ghostty_mode_new(value, ansi), value: false)
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &config) == GHOSTTY_SUCCESS else { return false }
        return config.value
    }

    /// Whether the program asked for mouse reports (any of modes 9, 1000, 1002 and 1003).
    public var reportsMouse: Bool {
        var value = false
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &value)
        return value
    }

    /// Whether the program switched to the alternate screen, which keeps no scrollback.
    public var isAlternateScreen: Bool {
        var screen = GHOSTTY_TERMINAL_SCREEN_PRIMARY
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen)
        return screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE
    }

    // MARK: Scrollback

    /// Where the viewport is in the scrollback, in rows: `offset` is its first row out of
    /// `total`, and it shows `length` rows. At the bottom, `offset + length == total`.
    public var scrollPosition: (total: Int, offset: Int, length: Int) {
        var bar = GhosttyTerminalScrollbar()
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &bar)
        return (Int(clamping: bar.total), Int(clamping: bar.offset), Int(clamping: bar.len))
    }

    /// Whether the viewport shows the live screen rather than older lines.
    public var isAtBottom: Bool {
        let position = scrollPosition
        return position.offset + position.length >= position.total
    }

    /// Moves the viewport through the scrollback; negative `lines` go back in time.
    public func scroll(by lines: Int) {
        var behavior = GhosttyTerminalScrollViewport()
        behavior.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA
        behavior.value.delta = lines
        _ = ghostty_terminal_scroll_viewport(terminal, behavior)
    }

    /// Moves the viewport so that its first row is `row`, counted as in `scrollbackState`, or as near as the history allows.
    public func scroll(toRow row: Int) {
        let delta = row - prunedRows - scrollPosition.offset
        if delta != 0 { scroll(by: delta) }
    }

    /// herdr-core's first picture leaves one blank row, which the program never printed, between the history and the screen
    /// (measured on 0.1.23). Called where that picture has drawn the main screen: notes the row above it if it is blank.
    /// libghostty moves the note with the text.
    public func markBlankRowAboveScreen() {
        ghostty_tracked_grid_ref_free(blankRowMark)
        blankRowMark = nil
        let position = scrollPosition
        let row = position.total - position.length - 1
        guard !isAlternateScreen, row >= 0, rowTexts(prunedRows + row..<prunedRows + row + 1) == [""] else { return }
        let point = GhosttyPoint(tag: GHOSTTY_POINT_TAG_SCREEN,
                                 value: GhosttyPointValue(coordinate: GhosttyPointCoordinate(x: 0, y: UInt32(clamping: row))))
        var mark: GhosttyTrackedGridRef?
        if ghostty_terminal_grid_ref_track(terminal, point, &mark) == GHOSTTY_SUCCESS { blankRowMark = mark }
    }

    /// Where the row that `markBlankRowAboveScreen` noted is now, counted as in `scrollbackState`; nil when it left the
    /// history, or on the alternate screen.
    public var blankRow: Int? {
        guard let blankRowMark, !isAlternateScreen else { return nil }
        var point = GhosttyPointCoordinate()
        guard ghostty_tracked_grid_ref_point(blankRowMark, GHOSTTY_POINT_TAG_SCREEN, &point) == GHOSTTY_SUCCESS else { return nil }
        let row = prunedRows + Int(point.y)
        return rowTexts(row..<row + 1) == [""] ? row : nil
    }

    /// The text of some rows, counted as in `scrollbackState`, without the blanks that end each.
    public func rowTexts(_ range: Range<Int>) -> [String] {
        copyRows(range) { bytes in
            var lines = bytes.split(separator: 0x0a, omittingEmptySubsequences: false).prefix(range.count).map { line in
                String(decoding: line[..<(line.lastIndex { $0 != 0x20 }.map { $0 + 1 } ?? line.startIndex)], as: UTF8.self)
            }
            // The blank rows at the end are left out.
            lines += Array(repeating: "", count: max(0, range.count - lines.count))
            return lines
        }
    }

    /// Column and row of the cursor on the live screen.
    public var cursorPosition: [UInt16] {
        var x: UInt16 = 0, y: UInt16 = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_X, &x)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y)
        return [x, y]
    }

    /// Current viewport and history coordinates for absolute-row selection.
    public var scrollbackState: TerminalScrollbackState {
        let bar = scrollPosition
        return TerminalScrollbackState(generation: historyGeneration, topRow: prunedRows + bar.offset,
                                       minRow: prunedRows, totalRows: bar.total,
                                       cols: cols, viewportRows: bar.length, isAlternateScreen: isAlternateScreen)
    }

    /// The number of libghostty's first `SCREEN` row, counted as `prunedRows` counts. Without scrollback, as on the
    /// alternate screen, libghostty's scrollbar leaves out the rows it still holds above the screen (`CSI 22 J` puts some
    /// there), but its `SCREEN` rows count them (#484).
    private var firstScreenRow: Int {
        var above = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &above)
        let bar = scrollPosition
        return prunedRows - max(0, above - (bar.total - bar.length))
    }

    private func isRowSoftWrapped(_ screenRow: Int) -> Bool {
        let point = GhosttyPoint(
            tag: GHOSTTY_POINT_TAG_SCREEN,
            value: GhosttyPointValue(coordinate: GhosttyPointCoordinate(x: 0, y: UInt32(clamping: screenRow)))
        )
        var ref = GhosttyGridRef()
        guard ghostty_terminal_grid_ref(terminal, point, &ref) == GHOSTTY_SUCCESS else { return false }
        var row: GhosttyRow = 0
        guard ghostty_grid_ref_row(&ref, &row) == GHOSTTY_SUCCESS else { return false }
        var wrapped = false
        guard ghostty_row_get(row, GHOSTTY_ROW_DATA_WRAP, &wrapped) == GHOSTTY_SUCCESS else { return false }
        return wrapped
    }

    /// Formats the plain text of a range in absolute history rows (start inclusive, end column
    /// exclusive), returning nil if `generation` is stale or the range no longer overlaps history.
    public func text(fromRow startRow: Int, column startColumn: Int,
                     toRow endRow: Int, column endColumn: Int,
                     generation: UInt64) -> String? {
        guard generation == historyGeneration,
              (startRow, startColumn) < (endRow, endColumn) else { return nil }
        let bar = scrollPosition
        let first = startRow - prunedRows
        let last = endRow - prunedRows
        guard bar.total > 0, last >= 0, first < bar.total else { return nil }

        let clampedStartRow = first < 0 ? 0 : first
        let clampedStartCol = first < 0 ? 0 : min(max(0, startColumn), cols)
        let clampedEndRow = last >= bar.total ? bar.total - 1 : last
        let clampedEndCol = last >= bar.total ? cols : min(max(0, endColumn), cols)
        guard (clampedStartRow, clampedStartCol) < (clampedEndRow, clampedEndCol) else { return nil }

        var prefix = ""
        var suffix = ""
        let hidden = prunedRows - firstScreenRow
        var effStartRow = clampedStartRow + hidden
        var effStartCol = clampedStartCol
        var effEndRow = clampedEndRow + hidden
        var effEndCol = clampedEndCol

        if effStartCol >= cols {
            guard effStartRow < effEndRow else { return nil }
            prefix = isRowSoftWrapped(effStartRow) ? "" : "\n"
            effStartRow += 1
            effStartCol = 0
        }
        if effEndCol <= 0 {
            if effStartRow >= effEndRow {
                return prefix.isEmpty ? nil : prefix
            }
            suffix = isRowSoftWrapped(effEndRow - 1) ? "" : "\n"
            effEndRow -= 1
            effEndCol = cols - 1
        } else {
            effEndCol -= 1
        }
        guard (effStartRow, effStartCol) <= (effEndRow, effEndCol) else {
            let combined = prefix + suffix
            return combined.isEmpty ? nil : combined
        }

        let startPoint = GhosttyPoint(
            tag: GHOSTTY_POINT_TAG_SCREEN,
            value: GhosttyPointValue(coordinate: GhosttyPointCoordinate(x: UInt16(clamping: effStartCol),
                                                                        y: UInt32(clamping: effStartRow)))
        )
        let endPoint = GhosttyPoint(
            tag: GHOSTTY_POINT_TAG_SCREEN,
            value: GhosttyPointValue(coordinate: GhosttyPointCoordinate(x: UInt16(clamping: effEndCol),
                                                                        y: UInt32(clamping: effEndRow)))
        )
        var startRef = GhosttyGridRef()
        var endRef = GhosttyGridRef()
        guard ghostty_terminal_grid_ref(terminal, startPoint, &startRef) == GHOSTTY_SUCCESS,
              ghostty_terminal_grid_ref(terminal, endPoint, &endRef) == GHOSTTY_SUCCESS else {
            return nil
        }

        var selection = GhosttySelection(start: startRef, end: endRef, rectangle: false)
        var formatter: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &formatter, terminal) == GHOSTTY_SUCCESS,
              let formatter else { return nil }
        defer { ghostty_formatter_free(formatter) }

        var emit = GHOSTTY_FORMATTER_FORMAT_PLAIN
        var unwrap = true
        var trim = false
        guard ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &emit) == GHOSTTY_SUCCESS,
              ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap) == GHOSTTY_SUCCESS,
              ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &trim) == GHOSTTY_SUCCESS,
              ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection) == GHOSTTY_SUCCESS else {
            return nil
        }

        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen = 0
        guard ghostty_formatter_format_alloc(formatter, nil, &outPtr, &outLen) == GHOSTTY_SUCCESS else {
            return nil
        }
        defer { ghostty_free(nil, outPtr, outLen) }

        let body: String
        if let outPtr, outLen > 0 {
            body = String(decoding: UnsafeBufferPointer(start: outPtr, count: outLen), as: UTF8.self)
        } else {
            body = ""
        }
        return prefix + body + suffix
    }

    /// Returns the viewport to the live screen.
    public func scrollToBottom() {
        var behavior = GhosttyTerminalScrollViewport()
        behavior.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM
        _ = ghostty_terminal_scroll_viewport(terminal, behavior)
    }

    // MARK: Search

    /// Finds `needle` in the screen and the scrollback and selects the next match: older
    /// (upward, as a search from the prompt usually goes) or newer, wrapping around. The
    /// viewport scrolls to show it. Nil when nothing matches.
    public func find(_ needle: String, older: Bool = true) -> TerminalSearchMatch? {
        guard beginFind(needle) else { return nil }
        while !continueFind() {}
        return selectMatch(older: older)
    }

    /// Starts searching for `needle`, keeping the results found so far when it is unchanged.
    /// An interactive caller then calls `continueFind()` until it returns true, giving other
    /// users of the terminal a turn between calls, and selects a match with `selectMatch`.
    public func beginFind(_ needle: String) -> Bool {
        guard !needle.isEmpty else { endSearch(); return false }
        let index = VTSearchIndex(needle: needle)
        if search?.needle != index.needle {
            endSearch()
            search = index
        }
        return true
    }

    /// Goes on here with the search of `other`, whose rows `row` finds here: the matches in view and the selected one are
    /// there at once, and the rest is searched in steps as always. Nothing if it has none selected, or one whose row is not
    /// here (nil): there is no place to keep, and a new search selects one here.
    public func continueSearch(of other: VTTerminal, row: (Int) -> Int?) {
        guard let place = other.search?.selected, let row = row(place.row) else { return }
        continueSearch(of: other, at: (row, place.offset))
    }

    /// The same, with the selected match at `match`.
    public func continueSearch(of other: VTTerminal, at match: (row: Int, offset: Int)) {
        guard let theirs = other.search else { return }
        endSearch()
        search = VTSearchIndex(like: theirs)
        stepSearch()
        search?.expectSelection(at: VTSearchPlace(row: match.row, offset: match.offset))
        pinSelection()
        readShownMatches()
    }

    /// How many rows `place(ofRow:in:)` compares at most: a few milliseconds.
    static let comparedRows = 4000

    /// Where the text that starts `row` of `other` is here, when the lines of the two wrap at other columns: everything from
    /// there to the end must be the same here, but for blanks and where the rows end. Nil if it isn't, or is too long.
    public func place(ofRow row: Int, in other: VTTerminal) -> (row: Int, offset: Int)? {
        place(of: VTSearchPlace(row: row, offset: 0), in: other).map { ($0.row, $0.offset) }
    }

    /// The same for the match that `other` has selected: the row where its text starts, and the match to select. That is another
    /// one where a row ends within the text here: the next newer one, from which the next older one is the same as before.
    public func placeOfSelectedMatch(in other: VTTerminal) -> (row: Int, match: (row: Int, offset: Int))? {
        guard let theirs = other.search, let selected = theirs.selected, let place = place(of: selected, in: other) else { return nil }
        // `place` is that of the first character that is not blank.
        let blanks = theirs.needle.prefix { $0 == 0x20 }.count
        var older: VTSearchPlace?, newer: VTSearchPlace?
        let first = max(prunedRows, place.row - rows), end = prunedRows + scrollPosition.total
        searchText(first..<end).matches(of: theirs.needle, startingIn: first..<end) { start, _ in
            if VTSearchPlace(row: start.row, offset: start.offset + blanks) < place { older = start } else if newer == nil { newer = start }
        }
        return (newer ?? older).map { (place.row, ($0.row, $0.offset)) }
    }

    private func place(of place: VTSearchPlace, in other: VTTerminal) -> VTSearchPlace? {
        let theirEnd = other.prunedRows + other.scrollPosition.total
        guard place.row >= other.prunedRows, place.row < theirEnd, theirEnd - place.row <= Self.comparedRows else { return nil }
        let ink = other.searchText(place.row..<theirEnd).inked(from: place)
        let end = prunedRows + scrollPosition.total
        var count = theirEnd - place.row + rows
        while true {
            let first = max(prunedRows, end - count)
            let found = searchText(first..<end).place(ofLast: ink)
            guard found.isShort, first > prunedRows, count < 2 * Self.comparedRows else { return found.place }
            count *= 2
        }
    }

    /// One bounded step of the search: copies the next rows and searches them. True once it has caught up with the
    /// terminal.
    public func continueFind() -> Bool {
        guard search != nil else { return true }
        let started = DispatchTime.now().uptimeNanoseconds
        defer { lastFindStepNanoseconds = DispatchTime.now().uptimeNanoseconds &- started }
        stepSearch()
        return search?.isComplete != false
    }

    /// How long the last `continueFind` step took: a caller that holds a lock around it sleeps
    /// a multiple of this between steps to keep the lock's duty low.
    public private(set) var lastFindStepNanoseconds: UInt64 = 0
    /// How many cells of history one step copies and searches, besides the screen: well under a millisecond, and a full
    /// 10 MB history in about 20 steps. Tests make it smaller.
    public var searchStepCells = 60_000
    /// How many steps the search made, each of which reads the matches in the viewport again.
    public private(set) var searchStepCount = 0
    /// The matches in the viewport after the last step.
    private var shownMatches: [(start: (column: Int, row: Int), end: (column: Int, row: Int), isSelected: Bool)] = []

    private func stepSearch() {
        let position = scrollPosition
        let screen = VTSearchIndex.Screen(generation: historyGeneration, firstRow: prunedRows,
                                          activeRow: prunedRows + max(0, position.total - position.length),
                                          endRow: prunedRows + position.total, cols: cols)
        // A program that opens the alternate screen again finds it empty.
        if isAlternateScreen, historyGeneration != searchedGeneration { dropPin(alternate: true) }
        let first = firstScreenRow
        let pinned = pinnedSelection()
        if historyGeneration == searchedGeneration, let pinned { search?.moveSelection(toRow: pinned.row) }
        searchedGeneration = historyGeneration
        search?.advance(to: screen, rows: max(1, searchStepCells / cols),
                        isWrapped: { isRowSoftWrapped($0 - first) }, read: searchText)
        // Back from a full-screen program, its match is selected again.
        if let pinned, search?.isComplete == true, search?.selected == nil { search?.select(at: pinned) }
        pinSelection()
        readShownMatches()
    }

    /// The row of the selected match and the match's offset in it. libghostty moves the row with text that scrolls up, but
    /// not when lines are inserted or deleted or the text scrolls down: the selection stays on that row. One for each
    /// screen (the alternate one is true): a full-screen program leaves the main screen's selection as it was.
    private struct SelectionPin {
        let row: GhosttyTrackedGridRef
        let offset: Int
        let size: [Int]
    }
    private var searchedGeneration: UInt64 = 0

    /// Where the text of this screen's selected match is now: above the first row once it is gone, nil after a resize.
    private func pinnedSelection() -> VTSearchPlace? {
        guard let pin = selectionPins[isAlternateScreen], pin.size == [cols, rows] else { return nil }
        var point = GhosttyPointCoordinate()
        let found = ghostty_tracked_grid_ref_point(pin.row, GHOSTTY_POINT_TAG_SCREEN, &point) == GHOSTTY_SUCCESS
        return VTSearchPlace(row: found ? firstScreenRow + Int(point.y) : prunedRows - 1, offset: pin.offset)
    }

    private func pinSelection() {
        let alternate = isAlternateScreen
        guard let selected = search?.selected else {
            if search?.isComplete != false { dropPin(alternate: alternate) }
            return
        }
        let point = GhosttyPoint(tag: GHOSTTY_POINT_TAG_SCREEN, value: GhosttyPointValue(
            coordinate: GhosttyPointCoordinate(x: 0, y: UInt32(clamping: selected.row - firstScreenRow))))
        if let pin = selectionPins[alternate] {
            guard ghostty_tracked_grid_ref_set(pin.row, terminal, point) == GHOSTTY_SUCCESS else { return dropPin(alternate: alternate) }
            selectionPins[alternate] = SelectionPin(row: pin.row, offset: selected.offset, size: [cols, rows])
        } else {
            var row: GhosttyTrackedGridRef?
            guard ghostty_terminal_grid_ref_track(terminal, point, &row) == GHOSTTY_SUCCESS, let row else { return }
            selectionPins[alternate] = SelectionPin(row: row, offset: selected.offset, size: [cols, rows])
        }
    }

    private func dropPin(alternate: Bool) {
        if let pin = selectionPins.removeValue(forKey: alternate) { ghostty_tracked_grid_ref_free(pin.row) }
    }

    /// How many cells without text end a row that wraps, as an erase or a resize can leave it; nil when it does not wrap.
    private func blanksBeforeWrap(inRow screenRow: Int) -> Int? {
        guard isRowSoftWrapped(screenRow) else { return nil }
        var blanks = 0
        for x in stride(from: cols - 1, through: 0, by: -1) {
            let point = GhosttyPoint(tag: GHOSTTY_POINT_TAG_SCREEN, value: GhosttyPointValue(
                coordinate: GhosttyPointCoordinate(x: UInt16(clamping: x), y: UInt32(clamping: screenRow))))
            var ref = GhosttyGridRef()
            var cell: GhosttyCell = 0
            var wide = GHOSTTY_CELL_WIDE_NARROW, hasText = false
            guard ghostty_terminal_grid_ref(terminal, point, &ref) == GHOSTTY_SUCCESS,
                  ghostty_grid_ref_cell(&ref, &cell) == GHOSTTY_SUCCESS,
                  ghostty_cell_get(cell, GHOSTTY_CELL_DATA_WIDE, &wide) == GHOSTTY_SUCCESS,
                  ghostty_cell_get(cell, GHOSTTY_CELL_DATA_HAS_TEXT, &hasText) == GHOSTTY_SUCCESS else { break }
            // The last cell is left out when a wide character did not fit in it.
            if wide == GHOSTTY_CELL_WIDE_SPACER_HEAD { continue }
            if hasText || wide == GHOSTTY_CELL_WIDE_SPACER_TAIL { break }
            blanks += 1
        }
        return blanks
    }

    /// Copies the text of some rows, by their absolute numbers, to search it.
    private func searchText(_ range: Range<Int>) -> VTSearchText {
        let first = firstScreenRow
        return copyRows(range) { VTSearchText($0, rows: range, blanksBeforeWrap: { blanksBeforeWrap(inRow: $0 - first) }) }
    }

    /// Hands `text` the text of some rows, by their absolute numbers: a line for each, with the spaces the program wrote and
    /// without the blank rows at the end.
    private func copyRows<Text>(_ range: Range<Int>, _ text: (UnsafeRawBufferPointer) -> Text) -> Text {
        let first = firstScreenRow
        let empty = UnsafeRawBufferPointer(start: nil, count: 0)
        guard !range.isEmpty else { return text(empty) }
        func ref(x: Int, row: Int) -> GhosttyGridRef? {
            var ref = GhosttyGridRef()
            let point = GhosttyPoint(tag: GHOSTTY_POINT_TAG_SCREEN, value: GhosttyPointValue(
                coordinate: GhosttyPointCoordinate(x: UInt16(clamping: x), y: UInt32(clamping: row - first))))
            return ghostty_terminal_grid_ref(terminal, point, &ref) == GHOSTTY_SUCCESS ? ref : nil
        }
        guard let start = ref(x: 0, row: range.lowerBound), let end = ref(x: cols - 1, row: range.upperBound - 1) else { return text(empty) }
        var formatter: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &formatter, terminal) == GHOSTTY_SUCCESS, let formatter else { return text(empty) }
        defer { ghostty_formatter_free(formatter) }
        // One line per row of the screen: `VTSearchText` joins the wrapped ones.
        var selection = GhosttySelection(start: start, end: end, rectangle: false)
        var trim = false
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &trim) == GHOSTTY_SUCCESS,
              ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection) == GHOSTTY_SUCCESS,
              ghostty_formatter_format_alloc(formatter, nil, &bytes, &count) == GHOSTTY_SUCCESS else { return text(empty) }
        defer { ghostty_free(nil, bytes, count) }
        return text(UnsafeRawBufferPointer(start: bytes, count: count))
    }

    /// Searches the rows in the viewport, whose matches are therefore never older than what is on screen.
    private func readShownMatches() {
        shownMatches = []
        searchStepCount += 1
        guard let search else { return }
        let position = scrollPosition
        let shown = prunedRows + position.offset ..< prunedRows + position.offset + position.length
        let reach = search.reach(cols: cols)
        // A match can start above the viewport or end below it.
        let from = max(prunedRows, shown.lowerBound - reach)
        let end = prunedRows + position.total
        let text = search.text(from..<min(end, shown.upperBound + reach), endRow: end, cols: cols, read: searchText)
        let isASCII = text.rows.map(\.isASCII)
        var columns: [Int: [Int]] = [:]
        func column(_ place: VTSearchPlace) -> Int {
            if isASCII[place.row - from] { return min(place.offset, cols - 1) }
            let map = columns[place.row] ?? byteColumns(ofViewportRow: place.row - shown.lowerBound)
            columns[place.row] = map
            return place.offset < map.count ? map[place.offset] : cols - 1
        }
        text.matches(of: search.needle, startingIn: from..<shown.upperBound) { start, end in
            guard end.row >= shown.lowerBound else { return }
            shownMatches.append((
                start: start.row < shown.lowerBound ? (0, 0) : (column(start), start.row - shown.lowerBound),
                end: end.row >= shown.upperBound ? (cols - 1, shown.count - 1) : (column(end), end.row - shown.lowerBound),
                isSelected: start == search.selected))
        }
    }

    /// The column of each byte of a row's text, for a row with characters of more than one byte.
    private func byteColumns(ofViewportRow row: Int) -> [Int] {
        var columns: [Int] = []
        var codepoints = [UInt32](repeating: 0, count: 32)
        for x in 0..<cols {
            let point = GhosttyPoint(tag: GHOSTTY_POINT_TAG_VIEWPORT, value: GhosttyPointValue(
                coordinate: GhosttyPointCoordinate(x: UInt16(clamping: x), y: UInt32(clamping: row))))
            var ref = GhosttyGridRef()
            var cell: GhosttyCell = 0
            var wide = GHOSTTY_CELL_WIDE_NARROW
            guard ghostty_terminal_grid_ref(terminal, point, &ref) == GHOSTTY_SUCCESS,
                  ghostty_grid_ref_cell(&ref, &cell) == GHOSTTY_SUCCESS,
                  ghostty_cell_get(cell, GHOSTTY_CELL_DATA_WIDE, &wide) == GHOSTTY_SUCCESS else { break }
            if wide == GHOSTTY_CELL_WIDE_SPACER_TAIL || wide == GHOSTTY_CELL_WIDE_SPACER_HEAD { continue }
            var count = 0
            if ghostty_grid_ref_graphemes(&ref, &codepoints, codepoints.count, &count) == GHOSTTY_OUT_OF_SPACE {
                codepoints = [UInt32](repeating: 0, count: count)
                _ = ghostty_grid_ref_graphemes(&ref, &codepoints, codepoints.count, &count)
            }
            // A cell nothing was written to is a space.
            let length = count == 0 ? 1 : codepoints[..<min(count, codepoints.count)].reduce(0) {
                $0 + (Unicode.Scalar($1).map { UTF8.width($0) } ?? 3)
            }
            columns.append(contentsOf: repeatElement(x, count: length))
        }
        return columns
    }

    /// Selects the next older or newer match, wrapping around, and scrolls to show it.
    public func selectMatch(older: Bool) -> TerminalSearchMatch? {
        guard search != nil else { return nil }
        stepSearch()
        guard let place = search?.select(older: older), let search, let number = search.ordinal(of: place) else { return nil }
        pinSelection()
        let position = scrollPosition
        let top = prunedRows + position.offset
        var last = place.row
        let end = prunedRows + position.total
        search.text(place.row..<min(place.row + search.reach(cols: cols) + 1, end), endRow: end, cols: cols, read: searchText)
            .matches(of: search.needle, startingIn: place.row..<place.row + 1) { start, end in if start == place { last = end.row } }
        // As libghostty: a match with any row in view does not scroll; another goes to the first row.
        if last < top || place.row >= top + position.length { scroll(by: place.row - top) }
        readShownMatches()
        let shown = selectedMatchInViewport()
        return TerminalSearchMatch(index: number, total: search.total, start: shown?.start, end: shown?.end)
    }

    /// Where the selected match was in the viewport at the last step, clamped as in `viewportMatches`; nil when nothing
    /// is selected or it is out of view.
    public func selectedMatchInViewport() -> (start: (column: Int, row: Int), end: (column: Int, row: Int))? {
        shownMatches.first { $0.isSelected }.map { ($0.start, $0.end) }
    }

    /// The selected match's place after the terminal changed or was scrolled: the search first catches up, by one
    /// bounded step.
    public func followMatch() -> (start: (column: Int, row: Int), end: (column: Int, row: Int))? {
        guard search != nil else { return nil }
        stepSearch()
        return selectedMatchInViewport()
    }

    /// Whether rows of the terminal are still to be searched: the caller should call `followMatch` again soon. Output
    /// alone does not get there; a resize or a program that leaves the other screen does, since everything is searched
    /// again, and a large burst.
    public var followPending: Bool { search?.isComplete == false }

    /// The matches in the viewport after the last step, in viewport cells (both ends included): one that starts above
    /// (or ends below) is clamped to the first (or last) cell. In reading order.
    public func viewportMatches() -> [(start: (column: Int, row: Int), end: (column: Int, row: Int))] {
        shownMatches.map { ($0.start, $0.end) }
    }

    /// Where the open search stands as of its last step. It never reads the terminal. Nil when no search is open.
    public func searchStatus() -> TerminalSearchStatus? {
        guard let search else { return nil }
        return TerminalSearchStatus(total: search.total, selected: search.selected.flatMap(search.ordinal(of:)),
                                    complete: search.isComplete)
    }

    /// The row where the selected match starts, counted as in `scrollbackState`.
    public var selectedMatchRow: Int? { search?.selected?.row }

    /// Whether a search is open: it is kept up to date as output arrives, until `endSearch()`.
    public var isSearching: Bool { search != nil }

    /// Ends a search and frees what it found.
    public func endSearch() {
        search = nil
        dropPin(alternate: false)
        dropPin(alternate: true)
        shownMatches = []
    }

    /// Every match of `needle` as libghostty's own search finds them, oldest first, in rows from the first one held
    /// (tests only: what ours is checked against).
    public func libraryMatches(_ needle: String) -> [(start: (column: Int, row: Int), end: (column: Int, row: Int))] {
        var search: GhosttySearch?
        guard ghostty_search_new(nil, &search, terminal) == GHOSTTY_SUCCESS else { return [] }
        defer { ghostty_search_free(search) }
        let bytes = Array(needle.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            var value = GhosttyString(ptr: buffer.baseAddress, len: buffer.count)
            _ = ghostty_search_set(search, GHOSTTY_SEARCH_OPT_NEEDLE, &value)
        }
        guard ghostty_search_run(search) == GHOSTTY_SUCCESS else { return [] }
        var count = 0
        _ = ghostty_search_get(search, GHOSTTY_SEARCH_DATA_TOTAL_MATCHES, &count)
        var found = [GhosttySelection](repeating: GhosttySelection(), count: count)
        found.withUnsafeMutableBufferPointer { buffer in
            var out = GhosttySelectionBuffer(ptr: buffer.baseAddress, cap: buffer.count, len: 0)
            _ = ghostty_search_get(search, GHOSTTY_SEARCH_DATA_MATCHES, &out)
        }
        return found.reversed().compactMap { match in
            var match = match
            var start = GhosttyPointCoordinate(), end = GhosttyPointCoordinate()
            guard ghostty_terminal_point_from_grid_ref(terminal, &match.start, GHOSTTY_POINT_TAG_SCREEN, &start) == GHOSTTY_SUCCESS,
                  ghostty_terminal_point_from_grid_ref(terminal, &match.end, GHOSTTY_POINT_TAG_SCREEN, &end) == GHOSTTY_SUCCESS
            else { return nil }
            return ((Int(start.x), Int(start.y)), (Int(end.x), Int(end.y)))
        }
    }

    // MARK: Images

    /// The kitty graphics images in the viewport after the last `frame()`, or nil when the
    /// placements are the same as at the previous call.
    public func imagesIfChanged() -> [TerminalImage]? {
        var generation: UInt64 = 0
        _ = ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_IMAGE_PLACEMENTS_GENERATION, &generation)
        guard generation != shownImagesGeneration else { return nil }
        shownImagesGeneration = generation
        guard ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_IMAGE_ITERATOR, &imageIterator) == GHOSTTY_SUCCESS
        else { imagePixels = [:]; return [] }
        var graphics: GhosttyKittyGraphics?
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, &graphics)
        var images: [TerminalImage] = []
        var shownPixels: [String: (data: Data, format: TerminalImage.Format)] = [:]
        defer { imagePixels = shownPixels }
        while ghostty_render_state_image_iterator_next(imageIterator), images.count < 64 {
            var proto = GHOSTTY_IMAGE_PROTOCOL_KITTY
            _ = ghostty_render_state_image_get(imageIterator, GHOSTTY_RENDER_STATE_IMAGE_DATA_PROTOCOL, &proto)
            guard proto == GHOSTTY_IMAGE_PROTOCOL_KITTY, let graphics else { continue }
            func u32(_ data: GhosttyRenderStateImageData) -> Int {
                var value: UInt32 = 0
                _ = ghostty_render_state_image_get(imageIterator, data, &value)
                return Int(value)
            }
            func i32(_ data: GhosttyRenderStateImageData) -> Int {
                var value: Int32 = 0
                _ = ghostty_render_state_image_get(imageIterator, data, &value)
                return Int(value)
            }
            var imageID: UInt32 = 0, imageGeneration: UInt64 = 0
            var layer = GHOSTTY_IMAGE_LAYER_ABOVE_TEXT
            _ = ghostty_render_state_image_get(imageIterator, GHOSTTY_RENDER_STATE_IMAGE_DATA_IMAGE_ID, &imageID)
            _ = ghostty_render_state_image_get(imageIterator, GHOSTTY_RENDER_STATE_IMAGE_DATA_IMAGE_GENERATION, &imageGeneration)
            _ = ghostty_render_state_image_get(imageIterator, GHOSTTY_RENDER_STATE_IMAGE_DATA_LAYER, &layer)
            guard let image = ghostty_kitty_graphics_image(graphics, imageID) else { continue }
            var width: UInt32 = 0, height: UInt32 = 0
            var format = GHOSTTY_KITTY_IMAGE_FORMAT_RGBA
            var pixels = GhosttyString()
            _ = ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_WIDTH, &width)
            _ = ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_HEIGHT, &height)
            _ = ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_FORMAT, &format)
            let identity = "\(imageID):\(imageGeneration)"
            // Placements move with every scrolled line; an image's pixels change only with its
            // generation, so they are copied once.
            let converted: (data: Data, format: TerminalImage.Format)
            if let cached = imagePixels[identity] {
                converted = cached
            } else {
                guard ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_PIXELS, &pixels) == GHOSTTY_SUCCESS,
                      let base = pixels.ptr, width > 0, height > 0,
                      let fresh = Self.pixels(Data(bytes: base, count: pixels.len), format: format,
                                              count: Int(width) * Int(height)) else { continue }
                converted = fresh
            }
            shownPixels[identity] = converted
            let z = i32(GHOSTTY_RENDER_STATE_IMAGE_DATA_Z)
            images.append(TerminalImage(
                identity: identity, width: Int(width), height: Int(height),
                format: converted.format, pixels: converted.data,
                column: i32(GHOSTTY_RENDER_STATE_IMAGE_DATA_VIEWPORT_COL), row: i32(GHOSTTY_RENDER_STATE_IMAGE_DATA_VIEWPORT_ROW),
                cols: u32(GHOSTTY_RENDER_STATE_IMAGE_DATA_GRID_COLS), rows: u32(GHOSTTY_RENDER_STATE_IMAGE_DATA_GRID_ROWS),
                offsetX: u32(GHOSTTY_RENDER_STATE_IMAGE_DATA_CELL_OFFSET_X), offsetY: u32(GHOSTTY_RENDER_STATE_IMAGE_DATA_CELL_OFFSET_Y),
                sourceX: u32(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_X), sourceY: u32(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_Y),
                sourceWidth: u32(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_WIDTH),
                sourceHeight: u32(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_HEIGHT),
                belowText: layer != GHOSTTY_IMAGE_LAYER_ABOVE_TEXT, z: z))
        }
        return images
    }

    // MARK: Image snapshot and restore

    /// Runs `body` with the terminal's replies dropped: bytes of our own that the program never
    /// sent must not be answered to Core.
    public func withoutReplies(_ body: () -> Void) {
        repliesSuppressed += 1
        defer { repliesSuppressed -= 1 }
        body()
    }

    /// The images the program placed with Unicode placeholders (virtual placements), pixels
    /// copied, oldest first. libghostty lists only the active screen's placements, so on the
    /// alternate screen the primary one is read by switching to it and back (`?47`).
    public func snapshotImages() -> TerminalImageSet {
        let alternate = isAlternateScreen
        var records = readImageRecords(alternate: alternate)
        if alternate {
            withoutReplies {
                write(Data("\u{1b}[?47l".utf8))
                records = readImageRecords(alternate: false) + records
                write(Data("\u{1b}[?47h".utf8))
            }
        }
        return TerminalImageSet(images: records)
    }

    private func readImageRecords(alternate: Bool) -> [TerminalImageRecord] {
        var graphics: GhosttyKittyGraphics?
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, &graphics) == GHOSTTY_SUCCESS,
              let graphics else { return [] }
        var iterator: GhosttyKittyGraphicsPlacementIterator?
        guard ghostty_kitty_graphics_placement_iterator_new(nil, &iterator) == GHOSTTY_SUCCESS, let iterator else { return [] }
        defer { ghostty_kitty_graphics_placement_iterator_free(iterator) }
        var handle: GhosttyKittyGraphicsPlacementIterator? = iterator
        guard ghostty_kitty_graphics_get(graphics, GHOSTTY_KITTY_GRAPHICS_DATA_PLACEMENT_ITERATOR, &handle) == GHOSTTY_SUCCESS
        else { return [] }
        var order: [UInt32] = []
        var placements: [UInt32: [TerminalImagePlacement]] = [:]
        while ghostty_kitty_graphics_placement_next(iterator) {
            func u32(_ data: GhosttyKittyGraphicsPlacementData) -> UInt32 {
                var value: UInt32 = 0
                _ = ghostty_kitty_graphics_placement_get(iterator, data, &value)
                return value
            }
            var virtual = false
            _ = ghostty_kitty_graphics_placement_get(iterator, GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_IS_VIRTUAL, &virtual)
            guard virtual else { continue }
            let id = u32(GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_IMAGE_ID)
            var placement = TerminalImagePlacement(placementID: u32(GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_PLACEMENT_ID),
                                                   columns: u32(GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_COLUMNS),
                                                   rows: u32(GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_ROWS))
            placement.xOffset = u32(GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_X_OFFSET)
            placement.yOffset = u32(GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_Y_OFFSET)
            placement.sourceX = u32(GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_SOURCE_X)
            placement.sourceY = u32(GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_SOURCE_Y)
            placement.sourceWidth = u32(GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_SOURCE_WIDTH)
            placement.sourceHeight = u32(GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_SOURCE_HEIGHT)
            var z: Int32 = 0
            _ = ghostty_kitty_graphics_placement_get(iterator, GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_Z, &z)
            placement.z = z
            if placements[id] == nil { order.append(id) }
            placements[id, default: []].append(placement)
        }
        var records: [(generation: UInt64, record: TerminalImageRecord)] = []
        for id in order {
            guard let image = ghostty_kitty_graphics_image(graphics, id) else { continue }
            var width: UInt32 = 0, height: UInt32 = 0
            var generation: UInt64 = 0
            _ = ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_GENERATION, &generation)
            var format = GHOSTTY_KITTY_IMAGE_FORMAT_RGBA
            var pixels = GhosttyString()
            _ = ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_WIDTH, &width)
            _ = ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_HEIGHT, &height)
            _ = ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_FORMAT, &format)
            // Grey images stay as they are: restored as RGB or RGBA they would be a different image.
            let kind: TerminalImage.Format
            switch format {
            case GHOSTTY_KITTY_IMAGE_FORMAT_RGB: kind = .rgb
            case GHOSTTY_KITTY_IMAGE_FORMAT_RGBA: kind = .rgba
            default: continue
            }
            guard width > 0, height > 0,
                  ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_PIXELS, &pixels) == GHOSTTY_SUCCESS,
                  let base = pixels.ptr, pixels.len == Int(width) * Int(height) * (kind == .rgb ? 3 : 4) else { continue }
            records.append((generation, TerminalImageRecord(id: id, width: Int(width), height: Int(height), format: kind,
                                                            pixels: Data(bytes: base, count: pixels.len),
                                                            placements: placements[id] ?? [], alternateScreen: alternate)))
        }
        // libghostty never reuses a generation, and a newer image has a larger one: oldest first.
        return records.sorted { ($0.generation, $0.record.id) < ($1.generation, $1.record.id) }.map(\.record)
    }

    /// The bytes that transmit `set` again as a program would: each image in chunks of 4096
    /// base64 characters, then its virtual placements, with every reply silenced (`q=2`).
    /// Images of the primary screen are wrapped in `?47l` / `?47h` when `alternate` says the
    /// emulator is on the alternate screen; images of the alternate screen are left out when it
    /// is not. Base64 is encoded here, not when the snapshot was taken.
    public static func restoreSequence(for set: TerminalImageSet, alternate: Bool) -> Data {
        var out = Data()
        func emit(_ records: [TerminalImageRecord]) {
            for record in records {
                let code = record.format == .rgb ? 24 : 32
                // Encoded straight to bytes: no String in between, which would hold the data twice more.
                let encoded = ContiguousArray(record.pixels.base64EncodedData())
                var offset = 0
                var first = true
                repeat {
                    let count = min(4096, encoded.count - offset)
                    let more = offset + count < encoded.count ? 1 : 0
                    if first {
                        out.append(contentsOf: "\u{1b}_Ga=t,f=\(code),s=\(record.width),v=\(record.height),i=\(record.id),q=2,m=\(more);".utf8)
                    } else {
                        out.append(contentsOf: "\u{1b}_Gq=2,m=\(more);".utf8)
                    }
                    out.append(contentsOf: encoded[offset..<(offset + count)])
                    out.append(contentsOf: [0x1b, 0x5c])
                    offset += count
                    first = false
                } while offset < encoded.count
                for placement in record.placements {
                    var keys = "a=p,U=1,i=\(record.id)"
                    func add(_ key: String, _ value: UInt32) { if value != 0 { keys += ",\(key)=\(value)" } }
                    add("p", placement.placementID)
                    add("c", placement.columns)
                    add("r", placement.rows)
                    add("x", placement.sourceX)
                    add("y", placement.sourceY)
                    add("w", placement.sourceWidth)
                    add("h", placement.sourceHeight)
                    add("X", placement.xOffset)
                    add("Y", placement.yOffset)
                    if placement.z != 0 { keys += ",z=\(placement.z)" }
                    out.append(contentsOf: "\u{1b}_G\(keys),q=2\u{1b}\\".utf8)
                }
            }
        }
        let primary = set.images.filter { !$0.alternateScreen }
        let alt = set.images.filter(\.alternateScreen)
        if alternate {
            if !primary.isEmpty {
                out.append(contentsOf: "\u{1b}[?47l".utf8)
                emit(primary)
                out.append(contentsOf: "\u{1b}[?47h".utf8)
            }
            emit(alt)
        } else {
            emit(primary)
        }
        return out
    }

    /// Transmits `set` into this emulator as `restoreSequence` says, without any reply. The
    /// parser must be between sequences (`isAtGround`).
    public func restoreImages(_ set: TerminalImageSet) {
        guard !set.isEmpty else { return }
        let bytes = Self.restoreSequence(for: set, alternate: isAlternateScreen)
        withoutReplies { write(bytes) }
    }

    /// Stored pixels as RGB or RGBA; grey images are widened to RGBA.
    static func pixels(_ data: Data, format: GhosttyKittyImageFormat, count: Int) -> (data: Data, format: TerminalImage.Format)? {
        switch format {
        case GHOSTTY_KITTY_IMAGE_FORMAT_RGB: return data.count == count * 3 ? (data, .rgb) : nil
        case GHOSTTY_KITTY_IMAGE_FORMAT_RGBA: return data.count == count * 4 ? (data, .rgba) : nil
        case GHOSTTY_KITTY_IMAGE_FORMAT_GRAY, GHOSTTY_KITTY_IMAGE_FORMAT_GRAY_ALPHA:
            let channels = format == GHOSTTY_KITTY_IMAGE_FORMAT_GRAY ? 1 : 2
            guard data.count == count * channels else { return nil }
            let source = [UInt8](data)
            var rgba = [UInt8](repeating: 255, count: count * 4)
            for index in 0..<count {
                let grey = source[index * channels]
                rgba[index * 4] = grey
                rgba[index * 4 + 1] = grey
                rgba[index * 4 + 2] = grey
                if channels == 2 { rgba[index * 4 + 3] = source[index * channels + 1] }
            }
            return (Data(rgba), .rgba)
        default: return nil
        }
    }

    // MARK: Output to draw

    /// The rows that changed since the last frame; marks them drawn.
    public func frame() -> TerminalFrame? {
        guard ghostty_render_state_update(renderState, terminal) == GHOSTTY_SUCCESS else { return nil }
        var dirty = GHOSTTY_RENDER_STATE_DIRTY_FALSE
        _ = ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_DIRTY, &dirty)
        var colors = GhosttyRenderStateColors()
        colors.size = MemoryLayout<GhosttyRenderStateColors>.size
        _ = ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors)
        var cursorState = GhosttyRenderStateCursor()
        cursorState.size = MemoryLayout<GhosttyRenderStateCursor>.size
        _ = ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursorState)
        let full = dirty == GHOSTTY_RENDER_STATE_DIRTY_FULL
        var changed: [Int: [TerminalCell]] = [:]
        if dirty != GHOSTTY_RENDER_STATE_DIRTY_FALSE,
           ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &rowIterator) == GHOSTTY_SUCCESS {
            var y: UInt16 = 0
            if full {
                while ghostty_render_state_row_iterator_next(rowIterator) {
                    changed[Int(y)] = readRow()
                    y += 1
                }
            } else {
                while ghostty_render_state_row_iterator_next_dirty(rowIterator, &y) {
                    changed[Int(y)] = readRow()
                }
            }
        }
        _ = ghostty_render_state_clean(renderState)
        let cursor = cursorState.viewport_has_value
            ? TerminalCursor(x: Int(cursorState.viewport_x), y: Int(cursorState.viewport_y),
                             visible: cursorState.visible, shape: Self.shape(cursorState.visual_style))
            : nil
        return TerminalFrame(cols: cols, rowCount: rows, full: full, rows: changed, cursor: cursor,
                             foreground: TerminalRGB(colors.foreground), background: TerminalRGB(colors.background))
    }

    /// U+10EEEE, the cell kitty graphics' Unicode placeholders are made of.
    static let kittyPlaceholder: UInt32 = 0x10EEEE

    private func readRow() -> [TerminalCell] {
        guard ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &rowCells) == GHOSTTY_SUCCESS
        else { return [] }
        var cells: [TerminalCell] = []
        cells.reserveCapacity(cols)
        var codepoints = [UInt32](repeating: 0, count: 16)
        while ghostty_render_state_row_cells_next(rowCells) {
            var cell = TerminalCell()
            var raw: GhosttyCell = 0
            if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw) == GHOSTTY_SUCCESS {
                var wide = GHOSTTY_CELL_WIDE_NARROW
                if ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide) == GHOSTTY_SUCCESS {
                    switch wide {
                    case GHOSTTY_CELL_WIDE_WIDE: cell.width = .wide
                    case GHOSTTY_CELL_WIDE_SPACER_TAIL, GHOSTTY_CELL_WIDE_SPACER_HEAD: cell.width = .spacer
                    default: cell.width = .narrow
                    }
                }
            }
            var length: UInt32 = 0
            _ = ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_LEN, &length)
            if length > 0 {
                let count = codepoints.withUnsafeMutableBufferPointer { buffer -> Int in
                    var graphemes = GhosttyCodepointBuffer(ptr: buffer.baseAddress, cap: buffer.count, len: 0)
                    _ = ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF,
                                                           &graphemes)
                    return min(graphemes.len, graphemes.cap)
                }
                var scalars = String.UnicodeScalarView()
                for value in codepoints.prefix(count) { if let scalar = Unicode.Scalar(value) { scalars.append(scalar) } }
                cell.text = String(scalars)
            }
            var style = GhosttyStyle()
            if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style) == GHOSTTY_SUCCESS {
                var flags = TerminalCellStyle(rawValue: style.flags & 0xff)
                if style.flags & 0x0700 != 0 { flags.insert(.underline) }
                cell.style = flags
            }
            var color = GhosttyColorRgb()
            if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &color) == GHOSTTY_SUCCESS {
                cell.foreground = TerminalRGB(color)
            }
            if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &color) == GHOSTTY_SUCCESS {
                cell.background = TerminalRGB(color)
            }
            // A kitty Unicode placeholder only marks where its image goes, which the render
            // state's image list already reports. Its foreground and underline colours encode the
            // image and placement ids, so like Ghostty only its background is drawn.
            if cell.text.unicodeScalars.first?.value == Self.kittyPlaceholder {
                cell.text = ""
                cell.foreground = nil
                cell.style = []
            }
            cells.append(cell)
        }
        return cells
    }

    private static func shape(_ style: GhosttyCursorStyle) -> TerminalCursor.Shape {
        switch style {
        case GHOSTTY_CURSOR_STYLE_BAR: return .bar
        case GHOSTTY_CURSOR_STYLE_UNDERLINE: return .underline
        case GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW: return .hollowBlock
        default: return .block
        }
    }

    // MARK: Encoding the user's input

    /// Encodes a key named like wooloo's semantic input (`enter`, `ctrl+c`, `alt+left`, `a`) for
    /// the program's current keyboard modes, or nil when the name is unknown.
    public func encodeKey(_ name: String) -> Data? {
        guard let (key, mods, text) = Self.parseKey(name) else { return nil }
        _ = ghostty_key_encoder_set_from_terminal(keyEncoder, terminal)
        _ = ghostty_key_event_set_action(keyEvent, GHOSTTY_KEY_ACTION_PRESS)
        _ = ghostty_key_event_set_key(keyEvent, key)
        _ = ghostty_key_event_set_mods(keyEvent, mods)
        // Kitty identifies printable chords by their base codepoint. Reset it on
        // every key because keyEvent is reused, including for navigation keys.
        let base = text?.lowercased().unicodeScalars
        let codepoint = base?.count == 1 ? base?.first?.value : nil
        _ = ghostty_key_event_set_unshifted_codepoint(keyEvent, codepoint ?? 0)
        let utf8 = Array((text ?? "").utf8)
        return utf8.withUnsafeBufferPointer { buffer -> Data? in
            _ = ghostty_key_event_set_utf8(keyEvent, GhosttyString(ptr: buffer.baseAddress, len: buffer.count))
            var written = 0
            var output = [UInt8](repeating: 0, count: 128)
            let result = output.withUnsafeMutableBufferPointer { out in
                ghostty_key_encoder_encode(keyEncoder, keyEvent, out.baseAddress, out.count, &written)
            }
            guard result == GHOSTTY_SUCCESS else { return nil }
            let encoded = Data(output.prefix(written))
            // modifyOtherKeys has a form of its own (`CSI 27;…~`), so only `CSI u` is looked at.
            if let text, encoded.starts(with: [0x1b, UInt8(ascii: "[")]), encoded.last == UInt8(ascii: "u"),
               let bytes = Self.legacyControl(text, mods: mods), keyboardFlags == 0 { return bytes }
            return encoded
        }
    }

    /// What Control and a key that types `text` send to a program that set neither the kitty protocol nor modifyOtherKeys
    /// 2, for the keys that Ghostty has no control byte for: it reports them as `CSI u` there too, which a shell shows as
    /// junk (#574, #581). Under the kitty protocol the same `CSI u` is the right answer.
    ///
    /// A program that set modifyOtherKeys 1 (`CSI > 4 ; 1 m`, as Emacs can) gets these bytes too, where xterm sends it
    /// `CSI 27;5;46~` for ⌃. : libghostty does not keep level 1, nor does what Core replays to a new attachment.
    ///
    /// Characters from `@` on lose their high bits, as in xterm: `⌃@` is NUL, `⌃[` and `⌃{` are ESC, ⌃I is Tab. `⌃-` is
    /// ^_, as in Terminal. Every other symbol (`.` `,` `;` `=` `'`…) types itself, as in xterm and Terminal, and as
    /// Ghostty itself does for ⌃1, and so does a backtick, as in Terminal and kitty (xterm sends NUL). A letter that is
    /// not ASCII types itself too, but `TerminalKeyInput` has given the Latin letter to a chord of a Russian or Greek
    /// layout by then: what is left is `ñ` or `ö`. Option puts ESC before it.
    ///
    /// Nil for ⌃⇧ and a letter: Ghostty and kitty tell it from ⌃ and the letter on purpose.
    private static func legacyControl(_ text: String, mods: GhosttyMods) -> Data? {
        let shift: GhosttyMods = 1 << 0, control: GhosttyMods = 1 << 1, option: GhosttyMods = 1 << 2, command: GhosttyMods = 1 << 3
        guard mods & control != 0, mods & command == 0,
              text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first else { return nil }
        let bytes: Data
        switch scalar {
        case "a"..."z", "A"..."Z":
            guard mods & shift == 0 else { return nil }
            bytes = Data([UInt8(scalar.value & 0x1f)])
        case "@", "["..."_", "{"..."~": bytes = Data([UInt8(scalar.value & 0x1f)])
        case "-": bytes = Data([0x1f])
        default: bytes = Data(text.utf8)
        }
        return mods & option == 0 ? bytes : Data([0x1b]) + bytes
    }

    /// The kitty keyboard protocol flags the program set, 0 without the protocol.
    private var keyboardFlags: UInt8 {
        var flags: UInt8 = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_KITTY_KEYBOARD_FLAGS, &flags)
        return flags
    }

    /// Text as the program should receive a paste: bracketed when it asked for mode 2004.
    public func encodePaste(_ text: String) -> Data {
        var bytes = Array(text.utf8)
        let bracketed = mode(2004)
        var written = 0
        var output = [UInt8](repeating: 0, count: bytes.count + 16)
        let result = bytes.withUnsafeMutableBufferPointer { input in
            output.withUnsafeMutableBufferPointer { out in
                input.baseAddress!.withMemoryRebound(to: CChar.self, capacity: input.count) { characters in
                    ghostty_paste_encode(characters, input.count, bracketed, out.baseAddress, out.count, &written)
                }
            }
        }
        guard result == GHOSTTY_SUCCESS else { return Data(text.utf8) }
        return Data(output.prefix(written))
    }

    public enum MouseAction: Sendable { case press, release, motion }

    /// A mouse report for the program's mouse mode and format, at a cell of the screen, or nil
    /// when the program takes no such report. Buttons: 1 left, 2 right, 3 middle, 4 and 5 the
    /// wheel up and down, 6 and 7 left and right; nil for motion with no button. Modifiers use
    /// the same bits as keys: shift 1, control 2, option 4.
    public func encodeMouse(_ action: MouseAction, button: Int?, column: Int, row: Int,
                            modifiers: UInt16 = 0, anyButtonPressed: Bool = false) -> Data? {
        _ = ghostty_mouse_encoder_set_from_terminal(mouseEncoder, terminal)
        var size = GhosttyMouseEncoderSize()
        size.size = MemoryLayout<GhosttyMouseEncoderSize>.size
        size.screen_width = UInt32(clamping: cols * cellWidth)
        size.screen_height = UInt32(clamping: rows * cellHeight)
        size.cell_width = UInt32(clamping: cellWidth)
        size.cell_height = UInt32(clamping: cellHeight)
        _ = withUnsafePointer(to: &size) { ghostty_mouse_encoder_set(mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, $0) }
        var pressed = anyButtonPressed
        _ = withUnsafePointer(to: &pressed) {
            ghostty_mouse_encoder_set(mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED, $0)
        }
        switch action {
        case .press: _ = ghostty_mouse_event_set_action(mouseEvent, GHOSTTY_MOUSE_ACTION_PRESS)
        case .release: _ = ghostty_mouse_event_set_action(mouseEvent, GHOSTTY_MOUSE_ACTION_RELEASE)
        case .motion: _ = ghostty_mouse_event_set_action(mouseEvent, GHOSTTY_MOUSE_ACTION_MOTION)
        }
        let buttons = [GHOSTTY_MOUSE_BUTTON_LEFT, GHOSTTY_MOUSE_BUTTON_RIGHT, GHOSTTY_MOUSE_BUTTON_MIDDLE,
                       GHOSTTY_MOUSE_BUTTON_FOUR, GHOSTTY_MOUSE_BUTTON_FIVE, GHOSTTY_MOUSE_BUTTON_SIX,
                       GHOSTTY_MOUSE_BUTTON_SEVEN]
        if let button, (1...buttons.count).contains(button) {
            _ = ghostty_mouse_event_set_button(mouseEvent, buttons[button - 1])
        } else {
            _ = ghostty_mouse_event_clear_button(mouseEvent)
        }
        _ = ghostty_mouse_event_set_mods(mouseEvent, modifiers)
        // The middle of the cell, in the surface pixels the encoder converts back to cells.
        let x = (Float(max(0, min(column, cols - 1))) + 0.5) * Float(cellWidth)
        let y = (Float(max(0, min(row, rows - 1))) + 0.5) * Float(cellHeight)
        _ = ghostty_mouse_event_set_position(mouseEvent, GhosttyMousePosition(x: x, y: y))
        var written = 0
        var output = [UInt8](repeating: 0, count: 128)
        let result = output.withUnsafeMutableBufferPointer { out in
            ghostty_mouse_encoder_encode(mouseEncoder, mouseEvent, out.baseAddress, out.count, &written)
        }
        guard result == GHOSTTY_SUCCESS, written > 0 else { return nil }
        return Data(output.prefix(written))
    }

    /// The focus report for programs that asked for mode 1004; empty otherwise.
    public func encodeFocus(_ gained: Bool) -> Data {
        guard mode(1004) else { return Data() }
        var written = 0
        var output = [UInt8](repeating: 0, count: 8)
        let result = output.withUnsafeMutableBufferPointer { out in
            ghostty_focus_encode(gained ? GHOSTTY_FOCUS_GAINED : GHOSTTY_FOCUS_LOST, out.baseAddress, out.count, &written)
        }
        return result == GHOSTTY_SUCCESS ? Data(output.prefix(written)) : Data()
    }

    /// The plain text of a write to the standard clipboard; nil for another destination or a clear.
    static func clipboardText(_ write: GhosttyClipboardWrite) -> String? {
        guard write.location == GHOSTTY_CLIPBOARD_LOCATION_STANDARD, let contents = write.contents else { return nil }
        let representations = UnsafeBufferPointer(start: contents, count: write.contents_len).map { representation in
            let data = representation.data
            let bytes = data.ptr.flatMap { ptr in
                data.len <= maximumClipboardBytes ? Data(UnsafeBufferPointer(start: ptr, count: data.len)) : nil
            }
            return (mime: representation.mime.string, data: bytes)
        }
        return plainText(in: representations)
    }

    /// The text to copy from a clipboard write's representations: the first `text/plain` in UTF-8
    /// or without a charset, else the first other `text/plain` that decodes as UTF-8. Nil when
    /// none has text, so an empty write leaves the clipboard alone. A nil `data` is over the limit.
    public static func plainText(in representations: [(mime: String, data: Data?)]) -> String? {
        let plain = representations.compactMap { representation -> (utf8: Bool, data: Data?)? in
            let mime = representation.mime.lowercased().filter { !$0.isWhitespace }
            guard mime.hasPrefix("text/plain") else { return nil }
            let utf8 = mime == "text/plain" || mime.contains("charset=utf-8") || mime.contains("charset=\"utf-8\"")
            return (utf8, representation.data)
        }
        for candidate in plain.filter({ $0.utf8 }) + plain.filter({ !$0.utf8 }) {
            guard let data = candidate.data, !data.isEmpty, let text = String(data: data, encoding: .utf8) else { continue }
            return text
        }
        return nil
    }

    /// Splits `ctrl+alt+x` into a key, modifiers and the text the key types.
    static func parseKey(_ name: String) -> (GhosttyKey, GhosttyMods, String?)? {
        var parts = name.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if parts.count >= 2, parts.suffix(2) == ["", ""] { parts = Array(parts.dropLast(2)) + ["+"] }
        guard let last = parts.last, !last.isEmpty else { return nil }
        var mods: GhosttyMods = 0
        for modifier in parts.dropLast() {
            switch modifier {
            case "shift": mods |= 1 << 0
            case "ctrl", "control": mods |= 1 << 1
            case "alt", "option", "meta": mods |= 1 << 2
            case "super", "cmd": mods |= 1 << 3
            default: return nil
            }
        }
        let named: [String: GhosttyKey] = [
            "enter": GHOSTTY_KEY_ENTER, "return": GHOSTTY_KEY_ENTER, "tab": GHOSTTY_KEY_TAB,
            "backspace": GHOSTTY_KEY_BACKSPACE, "esc": GHOSTTY_KEY_ESCAPE, "escape": GHOSTTY_KEY_ESCAPE,
            "space": GHOSTTY_KEY_SPACE, "delete": GHOSTTY_KEY_DELETE, "insert": GHOSTTY_KEY_INSERT,
            "home": GHOSTTY_KEY_HOME, "end": GHOSTTY_KEY_END, "pageup": GHOSTTY_KEY_PAGE_UP,
            "pagedown": GHOSTTY_KEY_PAGE_DOWN, "up": GHOSTTY_KEY_ARROW_UP, "down": GHOSTTY_KEY_ARROW_DOWN,
            "left": GHOSTTY_KEY_ARROW_LEFT, "right": GHOSTTY_KEY_ARROW_RIGHT,
            "f1": GHOSTTY_KEY_F1, "f2": GHOSTTY_KEY_F2, "f3": GHOSTTY_KEY_F3, "f4": GHOSTTY_KEY_F4,
            "f5": GHOSTTY_KEY_F5, "f6": GHOSTTY_KEY_F6, "f7": GHOSTTY_KEY_F7, "f8": GHOSTTY_KEY_F8,
            "f9": GHOSTTY_KEY_F9, "f10": GHOSTTY_KEY_F10, "f11": GHOSTTY_KEY_F11, "f12": GHOSTTY_KEY_F12,
            "f13": GHOSTTY_KEY_F13, "f14": GHOSTTY_KEY_F14, "f15": GHOSTTY_KEY_F15, "f16": GHOSTTY_KEY_F16,
            "f17": GHOSTTY_KEY_F17, "f18": GHOSTTY_KEY_F18, "f19": GHOSTTY_KEY_F19, "f20": GHOSTTY_KEY_F20,
            "f21": GHOSTTY_KEY_F21, "f22": GHOSTTY_KEY_F22, "f23": GHOSTTY_KEY_F23, "f24": GHOSTTY_KEY_F24,
        ]
        if let key = named[last] {
            let text: String? = switch last {
            case "space": " "
            case "enter", "return": "\r"
            case "tab": "\t"
            default: nil
            }
            return (key, mods, mods & (1 << 1 | 1 << 2) == 0 ? text : nil)
        }
        guard last.unicodeScalars.count == 1, let scalar = last.unicodeScalars.first else { return nil }
        let punctuation: [Character: GhosttyKey] = [
            "`": GHOSTTY_KEY_BACKQUOTE, "\\": GHOSTTY_KEY_BACKSLASH, "[": GHOSTTY_KEY_BRACKET_LEFT,
            "]": GHOSTTY_KEY_BRACKET_RIGHT, ",": GHOSTTY_KEY_COMMA, "=": GHOSTTY_KEY_EQUAL, "-": GHOSTTY_KEY_MINUS,
            ".": GHOSTTY_KEY_PERIOD, "'": GHOSTTY_KEY_QUOTE, ";": GHOSTTY_KEY_SEMICOLON, "/": GHOSTTY_KEY_SLASH,
        ]
        let key: GhosttyKey
        if ("a"..."z").contains(last) {
            key = GhosttyKey(rawValue: GHOSTTY_KEY_A.rawValue + (scalar.value - 97))
        } else if ("0"..."9").contains(last) {
            key = GhosttyKey(rawValue: GHOSTTY_KEY_DIGIT_0.rawValue + (scalar.value - 48))
        } else if let punctuationKey = punctuation[Character(last)] {
            key = punctuationKey
        } else {
            key = GHOSTTY_KEY_UNIDENTIFIED
        }
        let typed = mods & (1 << 0) != 0 ? last.uppercased() : last
        return (key, mods, typed)
    }
}

private extension TerminalRGB {
    init(_ color: GhosttyColorRgb) { self.init(color.r, color.g, color.b) }
}

private extension GhosttyString {
    var string: String {
        guard let ptr, len > 0 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)
    }
}
