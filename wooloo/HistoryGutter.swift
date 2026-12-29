import SwiftUI

/// The lines and the dot of one row of the graph (#602). Each row draws its own over its full height, so the lines of two
/// rows meet and no drawing follows the scroll. VoiceOver reads the row's words instead.
struct HistoryGutter: View {
    enum Mark { case pushed, unpushed, header, folded }

    let lanes: HistoryLanes
    var mark = Mark.pushed
    /// Whether the row belongs to the Space's own branch, whose line has the accent.
    var isCurrent = false
    /// Lanes that every row of the list leaves room for.
    let width: Int
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    /// Deeper lanes are drawn over the last one; the header names the branch below.
    nonisolated static let maximumLanes = 4

    var body: some View {
        let lane = Self.lane(typography)
        let dot = (typography.body * 8 / 13).rounded()
        Canvas { context, size in
            HistoryGutterDrawing(lanes: lanes, mark: mark, laneWidth: lane, dot: dot, size: size,
                                 base: theme.graphLine, own: theme.graphOwnLine, isOwn: isCurrent).draw(in: context)
        }
        .frame(width: lane * CGFloat(min(width, Self.maximumLanes)))
        .accessibilityHidden(true)
    }

    /// 11 pt at the default text size, and in proportion at the others.
    static func lane(_ typography: WoolooTypography) -> CGFloat { (typography.body * 11 / 13).rounded() }
}

private struct HistoryGutterDrawing {
    let lanes: HistoryLanes
    let mark: HistoryGutter.Mark
    let laneWidth: CGFloat
    let dot: CGFloat
    let size: CGSize
    let base: Color
    let own: Color
    let isOwn: Bool

    private static let line: CGFloat = 1.5

    func draw(in context: GraphicsContext) {
        for lane in lanes.through {
            stroke(context, from: 0, to: size.height, lane: lane, color: lane == lanes.current ? own : base)
        }
        guard let lane = lanes.lane else { return }
        let x = x(lane), middle = size.height / 2
        let isFolded = mark == .folded
        let radius = isFolded ? 0 : (mark == .header ? dot / 2 - 1 : dot / 2)
        let color = isOwn ? own : base
        if lanes.comesFromAbove {
            stroke(context, from: 0, to: middle - radius, lane: lane, color: lane == lanes.current ? own : base, isDashed: isFolded)
        }
        if lanes.goesDown { stroke(context, from: middle + radius, to: size.height, lane: lane, color: color, isDashed: isFolded) }
        if let target = lanes.joins { join(context, from: CGPoint(x: x, y: middle + radius), to: self.x(target), color: color) }
        guard !isFolded else { return }
        let circle = CGRect(x: x - radius, y: middle - radius, width: radius * 2, height: radius * 2)
        if mark == .unpushed {
            // Inside the circle, so both kinds have one size.
            context.stroke(Path(ellipseIn: circle.insetBy(dx: Self.line / 2, dy: Self.line / 2)), with: .color(color), lineWidth: Self.line)
        } else {
            context.fill(Path(ellipseIn: circle), with: .color(color))
        }
    }

    private func x(_ lane: Int) -> CGFloat {
        (CGFloat(min(lane, HistoryGutter.maximumLanes - 1)) + 0.5) * laneWidth
    }

    private func stroke(_ context: GraphicsContext, from top: CGFloat, to bottom: CGFloat, lane: Int, color: Color, isDashed: Bool = false) {
        var path = Path()
        path.move(to: CGPoint(x: x(lane), y: top))
        path.addLine(to: CGPoint(x: x(lane), y: bottom))
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: Self.line, dash: isDashed ? [2, 3] : []))
    }

    private func join(_ context: GraphicsContext, from start: CGPoint, to x: CGFloat, color: Color) {
        var path = Path()
        path.move(to: start)
        path.addCurve(to: CGPoint(x: x, y: size.height), control1: CGPoint(x: start.x, y: size.height),
                      control2: CGPoint(x: x, y: start.y))
        context.stroke(path, with: .color(color), lineWidth: Self.line)
    }
}
