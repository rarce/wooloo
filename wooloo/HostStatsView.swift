import SwiftUI

/// The sidebar's HOST section: the machine the explorer points at and its CPU, memory, GPU,
/// disk and uptime; collapsed, CPU and MEM on one row and GPU (the busiest) and DISK, the used
/// part of the Space's volume, on the next. It samples only while its window is active.
/// Each meter is a button that opens a popover with a flame graph of what it measures.
struct HostStatsSection: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    @Environment(\.controlActiveState) private var activeState
    @StateObject private var monitor = HostStatsMonitor()
    // Collapsed by default: one line of meters leaves the sidebar to the agents.
    @AppStorage("HostStatsCollapsed") private var collapsed = true
    /// The meter whose flame graph is open.
    @State private var openDetail: MeterKey?

    let machine: HerdrMachineProfile?
    /// The selected Space's folder on that machine, for its volume's free space.
    let directory: String?
    /// The window is too short for the details; the saved choice stays.
    var forcesSummary = false

    private var showsSummary: Bool { collapsed || forcesSummary }

    private var wantedTarget: HostStatsMonitor.Target? {
        activeState == .inactive ? nil : .init(machine: machine, directory: directory)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            SidebarSectionToggle(title: "HOST", systemImage: "gauge.with.dots.needle.33percent",
                                 help: "Host Stats", collapsed: $collapsed,
                                 warning: monitor.failure.map { "Host stats are not updating: \($0)" },
                                 forced: forcesSummary)
            if showsSummary {
                summary
            } else {
                header
                details
            }
        }
        .onAppear { update(wantedTarget) }
        .onChange(of: wantedTarget) { _, target in update(target) }
        // A popover must not reopen by itself when its meter comes back.
        .onChange(of: showsSummary) { _, _ in openDetail = nil }
        .onChange(of: monitor.stats == nil) { _, missing in if missing { openDetail = nil } }
        .onDisappear { monitor.stop() }
    }

    /// Which meter: its metric, and for a GPU which one.
    private struct MeterKey: Hashable {
        let metric: HostMetric
        var gpu: String?
    }

    private var detailTarget: HostDetailTarget {
        HostDetailTarget(machine: machine, directory: directory,
                         hostname: monitor.stats?.sample.hostname ?? machine?.label ?? "Local",
                         gpus: monitor.stats?.sample.gpus ?? [])
    }

    /// A meter as a button that shows its flame graph in a popover beside it. `value` is what
    /// the meter reads, for VoiceOver.
    private func meterButton<Meter: View>(_ metric: HostMetric, gpu: String? = nil, value: String,
                                          @ViewBuilder _ meter: () -> Meter) -> some View {
        let key = MeterKey(metric: metric, gpu: gpu)
        return Button { openDetail = key } label: {
            meter().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(metric.accessibilityAction)
        .accessibilityValue(value)
        .popover(isPresented: Binding(get: { openDetail == key },
                                      set: { if !$0, openDetail == key { openDetail = nil } }),
                 arrowEdge: .trailing) {
            HostDetailView(metric: metric, target: detailTarget, isActive: activeState != .inactive)
        }
    }

    private static func percentText(_ fraction: Double?) -> String {
        fraction.map { "\(Int(($0 * 100).rounded())) percent" } ?? "unknown"
    }

    private func update(_ target: HostStatsMonitor.Target?) {
        if let target { monitor.start(target) } else { monitor.stop() }
    }

    private var header: some View {
        HStack(spacing: 7) {
            // Nothing while sampling works; the title carries a warning when it stops.
            Image(systemName: machine == nil ? "desktopcomputer" : "network")
                .font(.system(size: typography.secondary))
                .foregroundStyle(.secondary)
            Text(monitor.stats?.sample.hostname ?? machine?.label ?? "Local")
                .font(.system(size: typography.body, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 0)
            if let uptime = monitor.stats?.sample.uptime {
                Text("up \(HostStats.uptimeText(uptime))")
                    .font(.system(size: typography.secondary, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: typography.metric(22))
        .help(machine.map { "\($0.label) — \($0.target)" } ?? "This Mac")
    }

    @ViewBuilder private var summary: some View {
        if let stats = monitor.stats {
            VStack(alignment: .leading, spacing: 3) {
                if monitor.failure != nil {
                    // The meters below are the last reading, not the host now.
                    Text("Last reading; not updating")
                        .font(.system(size: typography.caption))
                        .foregroundStyle(theme.warningText)
                        .lineLimit(1)
                }
                HStack(spacing: 10) {
                    meterButton(.cpu, value: Self.percentText(stats.cpuUsage)) {
                        SidebarMiniMeter(label: "CPU", fraction: stats.cpuUsage)
                    }
                    meterButton(.memory, value: Self.percentText(stats.memoryFraction)) {
                        SidebarMiniMeter(label: "MEM", fraction: stats.memoryFraction)
                    }
                }
                let busiest = stats.sample.gpus.max(by: { $0.fraction < $1.fraction })
                if busiest != nil || stats.diskUsedFraction != nil {
                    HStack(spacing: 10) {
                        if let busiest {
                            // One meter for all GPUs, so its graph shows them all.
                            meterButton(.gpu, value: Self.percentText(busiest.fraction)) {
                                SidebarMiniMeter(label: "GPU", fraction: busiest.fraction)
                            }
                            .help("Busiest GPU: \(busiest.name)")
                        }
                        if let used = stats.diskUsedFraction {
                            meterButton(.disk, value: Self.percentText(used) + " used") {
                                SidebarMiniMeter(label: "DISK", fraction: used)
                            }
                            .help(stats.diskHelp ?? "Disk")
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .help([stats.sample.hostname, monitor.failure].compactMap { $0 }.joined(separator: " — "))
        } else {
            Text(monitor.failure ?? "Reading…")
                .font(.system(size: typography.secondary))
                .dimForeground()
                .lineLimit(1)
                .padding(.horizontal, 8)
        }
    }

    @ViewBuilder private var details: some View {
        if let failure = monitor.failure, monitor.stats == nil {
            Text(failure)
                .font(.system(size: typography.secondary))
                .dimForeground()
                .lineLimit(2)
                .padding(.horizontal, 8)
        } else if let stats = monitor.stats {
            VStack(alignment: .leading, spacing: 5) {
                meterButton(.cpu, value: Self.percentText(stats.cpuUsage)) {
                    SidebarMeter(label: "CPU", fraction: stats.cpuUsage,
                                 value: (stats.cpuUsage.map { "\(Int(($0 * 100).rounded()))%" } ?? "…")
                                     + (stats.sample.cpuCount.map { " / \($0) cores" } ?? ""))
                }
                ForEach(Array(stats.sample.gpus.enumerated()), id: \.element.id) { index, gpu in
                    meterButton(.gpu, gpu: gpu.id, value: Self.percentText(gpu.fraction)) {
                        SidebarMeter(label: stats.sample.gpus.count == 1 ? "GPU" : "GPU\(index)",
                                     fraction: gpu.fraction, value: "\(Int((gpu.fraction * 100).rounded()))%")
                    }
                    .help(gpu.name)
                }
                if let used = stats.sample.memoryUsed, let total = stats.sample.memoryTotal {
                    meterButton(.memory, value: "\(HostStats.bytesText(used)) of \(HostStats.bytesText(total))") {
                        SidebarMeter(label: "MEM", fraction: stats.memoryFraction,
                                     value: "\(HostStats.bytesText(used)) / \(HostStats.bytesText(total))")
                    }
                }
                if let free = stats.sample.diskFree {
                    meterButton(.disk, value: "\(HostStats.bytesText(free)) free") {
                        SidebarMeter(label: "DISK", fraction: stats.diskUsedFraction,
                                     value: "\(HostStats.bytesText(free)) free")
                    }
                    .help(stats.diskHelp ?? "Disk")
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 2)
        } else {
            Text("Reading…")
                .font(.system(size: typography.secondary))
                .dimForeground()
                .padding(.horizontal, 8)
        }
    }
}

/// A sidebar section's collapsing title row, shared by HOST and QUOTAS.
struct SidebarSectionToggle: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    let title: String
    let systemImage: String
    /// What the section shows, for the tooltip: "Show …" / "Hide …".
    let help: String
    @Binding var collapsed: Bool
    /// A problem with the section's data, marked beside its title even while collapsed.
    var warning: String? = nil
    /// Collapsed for want of room: a click would only change the saved choice unseen.
    var forced = false

    private var showsCollapsed: Bool { collapsed || forced }
    private var tallerHint: String { "Make the window taller to show \(help)" }

    var body: some View {
        Button {
            if !forced { collapsed.toggle() }
        } label: {
            // Chevron leading, like GITHUB, CREW STATUS and the session rows.
            HStack(spacing: 7) {
                Image(systemName: showsCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: typography.tiny, weight: .semibold))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: typography.secondary, weight: .semibold))
                    .tracking(0.7)
                Image(systemName: systemImage)
                    .font(.system(size: typography.secondary))
                if let warning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: typography.caption))
                        .foregroundStyle(theme.warning)
                        .help(warning)
                        .accessibilityLabel(warning)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.leading, 8)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showsCollapsed ? "Collapsed" : "Expanded")
        .accessibilityHint(forced ? tallerHint : "")
        .help(forced ? tallerHint : collapsed ? "Show \(help)" : "Hide \(help)")
    }
}

/// A labelled usage bar in the sidebar, turning amber at 75% and red at 90%.
struct SidebarMeter: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    let label: String
    let fraction: Double?
    let value: String
    var labelWidth: CGFloat = 38

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                Text(label)
                    .font(.system(size: typography.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: labelWidth, alignment: .leading)
                Spacer(minLength: 4)
                Text(value)
                    .font(.system(size: typography.secondary, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(Self.color(for: fraction ?? 0, theme: theme))
                        .frame(width: geometry.size.width * (fraction ?? 0))
                }
            }
            .frame(height: 4)
            .padding(.leading, labelWidth)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(value)")
    }

    static func color(for fraction: Double, theme: WoolooTheme) -> Color {
        fraction >= 0.9 ? theme.error : fraction >= 0.75 ? theme.warning : theme.accent
    }
}

/// A collapsed section's one-line bar: a label, a short bar filling the space it gets, and the
/// percentage.
struct SidebarMiniMeter: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    let label: String
    let fraction: Double?
    var minimumBarWidth: CGFloat? = nil

    private var percent: String { fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "–" }
    /// The unit a size smaller, so collapsed summaries still fit on one line.
    private var percentText: Text {
        guard let fraction else { return Text("–") }
        return Text("\(Int((fraction * 100).rounded()))")
            + Text("%").font(.system(size: typography.caption, design: .monospaced))
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: typography.caption, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(SidebarMeter.color(for: fraction ?? 0, theme: theme))
                        .frame(width: geometry.size.width * (fraction ?? 0))
                }
            }
            .frame(minWidth: minimumBarWidth, idealWidth: minimumBarWidth)
            .frame(height: 4)
            percentText
                .font(.system(size: typography.secondary, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .frame(minHeight: typography.metric(18))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fraction == nil ? label : "\(label) \(percent)")
    }
}
