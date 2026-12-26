import SwiftUI

/// The popover a HOST meter opens: a flame graph of what the meter measures, with the five
/// biggest contributors listed under it. The logic is in `HostDetailModel` and `FlameLayout`.
struct HostDetailView: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    @StateObject private var model: HostDetailModel

    let target: HostDetailTarget
    /// False while the window is inactive; the readings pause then.
    let isActive: Bool

    init(metric: HostMetric, target: HostDetailTarget, isActive: Bool) {
        _model = StateObject(wrappedValue: HostDetailModel(metric: metric, target: target))
        self.target = target
        self.isActive = isActive
    }

    private var metric: HostMetric { model.metric }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if !model.zoom.isEmpty { breadcrumb }
            content
            if let note = model.reading?.note {
                Text(note)
                    .font(.system(size: typography.caption))
                    .dimForeground()
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.error, model.reading != nil {
                Text("Not updating: \(error)")
                    .font(.system(size: typography.caption))
                    .foregroundStyle(theme.warningText)
                    .lineLimit(2)
            }
        }
        .padding(12)
        .frame(width: 400)
        .onAppear { if isActive { model.start(target) } }
        .onDisappear { model.stop() }
        .onChange(of: isActive) { _, active in
            if active { model.start(target) } else { model.stop() }
        }
        .onChange(of: target) { _, next in
            if isActive { model.start(next) }
        }
    }

    private var title: String {
        switch metric {
        case .disk: return "DISK · \(target.folderName)"
        default: return "\(metric.title) · \(target.hostname)"
        }
    }

    private var subtitle: String {
        switch metric {
        case .cpu: return "Processes by CPU, with their children. 100% is one core."
        case .memory: return "Processes by resident memory, with their children."
        case .disk: return "Folders under \(target.directory ?? "the home folder"), three levels deep. The volume meter counts all of its disk."
        case .gpu: return "Processes by GPU use, with their children."
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: typography.body, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if model.isMeasuring {
                    ProgressView().controlSize(.small)
                }
                if metric == .disk {
                    Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain)
                        .disabled(model.isMeasuring)
                        .help("Measure again")
                        .accessibilityLabel("Refresh")
                }
            }
            Text(subtitle)
                .font(.system(size: typography.caption))
                .dimForeground()
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var breadcrumb: some View {
        HStack(spacing: 4) {
            Button { model.back() } label: { Label("Back", systemImage: "chevron.left") }
                .buttonStyle(.plain)
                .foregroundStyle(theme.accent)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    let chain = model.chain
                    ForEach(Array(chain.enumerated()), id: \.offset) { depth, node in
                        if depth > 0 { Image(systemName: "chevron.right").font(.system(size: typography.tiny)).foregroundStyle(.secondary) }
                        Button(node.name) { model.zoomOut(to: depth) }
                            .buttonStyle(.plain)
                            .foregroundStyle(depth == chain.count - 1 ? Color.primary : theme.accent)
                            .lineLimit(1)
                    }
                }
            }
        }
        .font(.system(size: typography.secondary))
    }

    @ViewBuilder private var content: some View {
        if let reading = model.reading, let node = model.zoomed {
            if node.value > 0 {
                FlameGraphView(frames: FlameLayout.frames(for: node, total: reading.root.value), metric: metric) {
                    model.zoomIn($0)
                }
                ranking(node, total: reading.root.value)
            } else {
                Text(metric == .gpu ? "Nothing is using the GPU." : "Idle: nothing to show.")
                    .font(.system(size: typography.secondary))
                    .dimForeground()
            }
        } else if let error = model.error {
            Text(error)
                .font(.system(size: typography.secondary))
                .foregroundStyle(theme.warningText)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Measuring…")
                    .font(.system(size: typography.secondary))
                    .dimForeground()
            }
        }
    }

    private func ranking(_ node: FlameNode, total: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("TOP 5")
                .font(.system(size: typography.caption, weight: .semibold))
                .foregroundStyle(.secondary)
                .tracking(0.7)
            ForEach(Array(node.top(5, total: total).enumerated()), id: \.element.id) { rank, entry in
                HStack(spacing: 6) {
                    Text("\(rank + 1)")
                        .foregroundStyle(.secondary)
                        .frame(width: 12, alignment: .trailing)
                    Text(entry.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(entry.detail)
                    Spacer(minLength: 4)
                    Text(metric.format(entry.value))
                        .font(.system(size: typography.secondary, design: .monospaced))
                    Text(HostMetric.percent(entry.fractionOfTotal))
                        .font(.system(size: typography.secondary, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .trailing)
                }
                .font(.system(size: typography.secondary))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(rank + 1). \(entry.name), \(metric.format(entry.value)), \(HostMetric.percent(entry.fractionOfTotal)) of the total")
            }
        }
    }
}

/// An icicle chart: the root on top, each level below it, widths in proportion to value. It is
/// one `Canvas`, so a few hundred frames cost one view; hovering names a frame, clicking zooms.
private struct FlameGraphView: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    let frames: [FlameFrame]
    let metric: HostMetric
    let zoom: (FlameFrame) -> Void

    @State private var hovered: FlameFrame?

    private static let rowHeight: CGFloat = 18

    private var rows: Int { (frames.map(\.depth).max() ?? 0) + 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geometry in
                Canvas { context, size in draw(context, size) }
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            let next = frame(at: point, width: geometry.size.width)
                            if next != hovered { hovered = next }
                        case .ended:
                            hovered = nil
                        }
                    }
                    .gesture(SpatialTapGesture().onEnded { value in
                        if let frame = frame(at: value.location, width: geometry.size.width), frame.canZoom { zoom(frame) }
                    })
            }
            .frame(height: CGFloat(rows) * Self.rowHeight)
            // The list under the graph carries the same data for VoiceOver.
            .accessibilityHidden(true)
            Text(hoverText)
                .font(.system(size: typography.secondary))
                .dimForeground()
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, minHeight: typography.metric(30), alignment: .topLeading)
                .accessibilityHidden(true)
        }
    }

    private var hoverText: String {
        guard let frame = hovered else { return "Hover a frame for details; click one to zoom in." }
        return [frame.name, frame.detail, metric.format(frame.value),
                HostMetric.percent(frame.fractionOfTotal) + " of total"]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func frame(at point: CGPoint, width: CGFloat) -> FlameFrame? {
        guard width > 0, point.x >= 0, point.y >= 0 else { return nil }
        return FlameLayout.frame(atX: Double(point.x / width), depth: Int(point.y / Self.rowHeight), in: frames)
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize) {
        let palette = theme.herdr
        let background = theme.background
        let font = typography.secondary
        for frame in frames {
            let rect = CGRect(x: frame.x * size.width, y: CGFloat(frame.depth) * Self.rowHeight,
                              width: frame.width * size.width, height: Self.rowHeight)
                .insetBy(dx: 0.5, dy: 0.5)
            guard rect.width >= 1 else { continue }
            let base = frame.isOther ? palette.overlay0 : FlameColors.base(for: metric, palette: palette)
            let fill = frame.isOther ? FlameColors.mix(base, background, amount: 0.4)
                                     : FlameColors.fill(base: base, background: background, key: frame.name)
            let path = Path(roundedRect: rect, cornerRadius: 2)
            context.fill(path, with: .color(WoolooTheme.color(fill)))
            if frame.id == hovered?.id {
                context.stroke(path, with: .color(WoolooTheme.color(palette.text)), lineWidth: 1.5)
            }
            let label = FlameLabel.fit(frame.name, width: rect.width, fontSize: Double(font))
            guard !label.isEmpty else { continue }
            var inner = context
            inner.clip(to: Path(rect))
            inner.draw(Text(label).font(.system(size: font)).foregroundColor(WoolooTheme.color(FlameColors.label(on: fill))),
                       at: CGPoint(x: rect.minX + 4, y: rect.midY), anchor: .leading)
        }
    }
}
