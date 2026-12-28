import AppKit
import SwiftUI

/// The listening ports of a Space, as one small tag at the end of its sidebar row: the port
/// when there is one, otherwise how many, with a menu of them. Opening one forwards it to this
/// Mac first when the Space runs on an SSH machine. The tag's color says what is forwarded.
struct SpacePortTags: View {
    @ObservedObject private var forwards = PortForwards.shared
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    let ports: [ListeningPort]
    /// The Space's machine; nil is this Mac.
    let machine: HerdrMachineProfile?

    static func title(_ ports: [ListeningPort]) -> String {
        ports.count == 1 ? ":\(String(ports[0].port))" : "\(ports.count) ports"
    }

    /// Every port with its process, one to a line.
    static func list(_ ports: [ListeningPort]) -> String {
        ports.map { ":\(String($0.port))" + ($0.process.isEmpty ? "" : " · \($0.process)") }
            .joined(separator: "\n")
    }

    /// The state that most needs attention among the ports' forwards.
    static func summary(_ states: [PortForwards.State?]) -> PortForwards.State? {
        let known = states.compactMap { $0 }
        let failed = known.first { state in
            if case .failed = state { return true }
            return false
        }
        return failed ?? known.first { $0 == .starting } ?? known.first
    }

    private var color: Color {
        switch Self.summary(ports.map { state(of: $0) }) {
        case .active: theme.success
        case .starting: theme.warning
        case .failed: theme.error
        case nil: .secondary
        }
    }

    /// The state's color as the tag's text; `color` stays for its fill and outline (#584).
    private var textColor: Color {
        switch Self.summary(ports.map { state(of: $0) }) {
        case .active: theme.successText
        case .starting: theme.warningText
        case .failed: theme.errorText
        case nil: .secondary
        }
    }

    var body: some View {
        if ports.count == 1, let port = ports.first {
            Button { SpacePortActions.open(port, machine: machine) } label: { tag }
                .buttonStyle(.plain)
                .help(tooltip(port))
                .accessibilityLabel(tooltip(port))
                .contextMenu { actions(port) }
                .fixedSize()
        } else if !ports.isEmpty {
            Menu {
                ForEach(ports) { port in
                    Menu(":\(String(port.port))" + (port.process.isEmpty ? "" : " · \(port.process)")) {
                        actions(port)
                    }
                }
            } label: { tag }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help(Self.list(ports))
                .accessibilityLabel("\(ports.count) listening ports")
                .accessibilityValue(Self.list(ports))
                .fixedSize()
        }
    }

    private var tag: some View {
        Text(Self.title(ports))
            .font(.system(size: typography.caption, weight: .semibold, design: .monospaced))
            .foregroundStyle(textColor)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            // The tint is over the panel's color, not over that of a selected or hovered row, where the text would not read.
            .background(color.opacity(0.14), in: Capsule())
            .background(theme.sidebarBackground, in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(Self.summary(ports.map { state(of: $0) }) == nil ? 0.25 : 0.6),
                                            lineWidth: 0.5))
            .contentShape(Capsule())
    }

    @ViewBuilder private func actions(_ port: ListeningPort) -> some View {
        Button("Open in Browser", systemImage: "safari") { SpacePortActions.open(port, machine: machine) }
        if let url = SpacePortActions.url(port, machine: machine, forwardedPort: forwardedPort(port)) {
            Button("Copy URL", systemImage: "doc.on.doc") { AppActions.copy(url.absoluteString) }
        }
        if let machine {
            Divider()
            PortForwardActions(port: port, machine: machine)
        }
    }

    private func state(of port: ListeningPort) -> PortForwards.State? {
        machine.flatMap { forwards.state(PortForwards.key(machine: $0, port: port)) }
    }

    private func forwardedPort(_ port: ListeningPort) -> Int? {
        if case .active(let local) = state(of: port) { return local }
        return nil
    }

    private func tooltip(_ listening: ListeningPort) -> String {
        let port = String(listening.port)
        let process = listening.process.isEmpty ? "" : " · \(listening.process)"
        guard let machine else {
            return "localhost:\(port)\(process)\nClick to open in the browser"
        }
        switch state(of: listening) {
        case .active(let local):
            return "Port \(port) on \(machine.label) → localhost:\(String(local))\(process)\nForwarded · click to open"
        case .starting:
            return "Port \(port) on \(machine.label)\(process)\nForwarding…"
        case .failed(let reason):
            return "Port \(port) on \(machine.label)\(process)\nForward failed: \(reason)\nClick to try again"
        case nil:
            return "Port \(port) on \(machine.label)\(process)\nNot forwarded · click to forward to this Mac and open"
        }
    }
}

struct PortForwardActions: View {
    let port: ListeningPort
    let machine: HerdrMachineProfile
    @ObservedObject private var forwards = PortForwards.shared

    var body: some View {
        let key = PortForwards.key(machine: machine, port: port)
        switch forwards.state(key) {
        case .active(let local):
            Button("Copy localhost:\(String(local))", systemImage: "doc.on.doc") {
                AppActions.copy("localhost:\(local)")
            }
            Button("Stop Forwarding", systemImage: "xmark.circle") { forwards.stop(key) }
        case .starting:
            Button("Cancel Forwarding", systemImage: "xmark.circle") { forwards.stop(key) }
        case .failed, nil:
            Button("Forward Port to This Mac", systemImage: "arrow.left.arrow.right") {
                Task { _ = await forwards.forward(port, on: machine) }
            }
        }
    }
}

@MainActor
enum SpacePortActions {
    /// Where the browser reaches `port`: directly on this Mac, or through its forward.
    static func url(_ port: ListeningPort, machine: HerdrMachineProfile?, forwardedPort: Int?) -> URL? {
        if machine == nil { return URL(string: "http://\(port.bind.host):\(port.port)/") }
        return forwardedPort.flatMap { URL(string: "http://127.0.0.1:\($0)/") }
    }

    static func open(_ port: ListeningPort, machine: HerdrMachineProfile?) {
        guard let machine else {
            if let url = url(port, machine: nil, forwardedPort: nil) { NSWorkspace.shared.open(url) }
            return
        }
        Task {
            guard let local = await PortForwards.shared.forward(port, on: machine),
                  let url = url(port, machine: machine, forwardedPort: local) else { return }
            NSWorkspace.shared.open(url)
        }
    }
}
