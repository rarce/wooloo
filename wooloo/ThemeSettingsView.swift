import SwiftUI

/// Theme picker for Herdr's `[theme]` section with a color preview of each built-in theme. A
/// section of a grouped `Form`: the cards are its header, so that nothing boxes them.
struct ThemeSettingsView: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    @Binding var name: String
    @Binding var autoSwitch: Bool
    @Binding var lightName: String
    @Binding var darkName: String
    /// The card whose button has the keyboard.
    @FocusState private var focusedTheme: String?

    private let columns = [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 14)]

    private var selectedID: String { WoolooTheme.canonicalName(name) }

    /// The theme shown in the dark or light appearance while following macOS, as `ThemeStore`
    /// resolves it.
    static func followedID(dark: Bool, name: String, lightName: String, darkName: String) -> String {
        if let chosen = WoolooTheme.named(dark ? darkName : lightName) { return chosen.id }
        let base = WoolooTheme.named(name) ?? WoolooTheme.named(WoolooTheme.fallbackID)!
        if base.isDark != dark, let sibling = base.sibling { return sibling.id }
        return base.id
    }

    /// What the picker of an appearance says while it follows the other choice: the theme it
    /// resolves to, such as "Automatic (Catppuccin Latte)".
    static func automaticLabel(dark: Bool, name: String, lightName: String, darkName: String) -> String {
        let id = followedID(dark: dark, name: name, lightName: lightName, darkName: darkName)
        return "Automatic (\(WoolooTheme.named(id)?.name ?? id))"
    }

    /// Following macOS, the dark and the light choice are both marked.
    private func isSelected(_ card: WoolooTheme) -> Bool {
        autoSwitch ? card.id == Self.followedID(dark: card.isDark, name: name, lightName: lightName, darkName: darkName)
            : card.id == selectedID
    }

    /// Following macOS, a card sets the theme of its own appearance.
    private func choose(_ card: WoolooTheme) {
        if !autoSwitch { name = card.id }
        else if card.isDark { darkName = card.id }
        else { lightName = card.id }
    }

    var body: some View {
        Section {
            Toggle("Follow macOS light/dark appearance", isOn: $autoSwitch)
            if autoSwitch {
                picker("Light appearance", selection: $lightName, dark: false)
                picker("Dark appearance", selection: $darkName, dark: true)
            }
        } header: {
            Text("Color theme").font(.system(size: typography.body, weight: .semibold))
        } footer: {
            VStack(alignment: .leading, spacing: 14) {
                Text("Herdr switches when the host terminal's appearance changes; wooloo follows macOS. Shared with local Herdr.")
                    .font(.system(size: typography.secondary))
                    .foregroundStyle(theme.subtext)
                    .fixedSize(horizontal: false, vertical: true)
                // The cards go under the switch that decides what a click on one sets.
                gallery
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(autoSwitch ? "A dark card sets the theme for the dark appearance, a light card the one for the light appearance."
                 : "Choose a shared palette for the sidebar, tabs, editor, and terminals.")
                .font(.system(size: typography.secondary))
                .foregroundStyle(theme.subtext)
                .fixedSize(horizontal: false, vertical: true)

            section("Dark", themes: WoolooTheme.all.filter(\.isDark))
            section("Light", themes: WoolooTheme.all.filter { !$0.isDark })
        }
        .font(.system(size: typography.body))
        .foregroundStyle(theme.text)
        .textCase(nil)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 8)
    }

    private func section(_ title: String, themes: [WoolooTheme]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: typography.caption, weight: .semibold))
                .foregroundStyle(theme.subtext)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                ForEach(themes) { theme in
                    Button { choose(theme) } label: {
                        ThemeCard(theme: theme, isSelected: isSelected(theme), isFocused: focusedTheme == theme.id)
                    }
                    .buttonStyle(.plain)
                    .focused($focusedTheme, equals: theme.id)
                    // The card draws its own ring, which also shows on the selected card.
                    .focusEffectDisabled()
                    .help("Use \(theme.name) (\(theme.id))")
                    .accessibilityLabel(theme.name)
                    .accessibilityAddTraits(isSelected(theme) ? [.isSelected] : [])
                }
            }
        }
    }

    private func picker(_ title: String, selection: Binding<String>, dark: Bool) -> some View {
        Picker(title, selection: Binding(
            get: { selection.wrappedValue.isEmpty ? "" : WoolooTheme.canonicalName(selection.wrappedValue) },
            set: { selection.wrappedValue = $0 }
        )) {
            Text(Self.automaticLabel(dark: dark, name: name, lightName: lightName, darkName: darkName)).tag("")
            Divider()
            ForEach(WoolooTheme.all.filter { $0.isDark == dark }) { theme in Text(theme.name).tag(theme.id) }
        }
    }
}

/// A small mock of the app in a theme's colors: title bar, sidebar, and terminal output.
struct ThemeCard: View {
    let theme: WoolooTheme
    let isSelected: Bool
    /// The card's button has the keyboard: it gets a ring outside the card.
    var isFocused = false

    private func c(_ hex: UInt32, _ opacity: Double = 1) -> Color { WoolooTheme.color(hex, opacity: opacity) }

    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var interfaceTheme
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            preview
                .frame(height: 112)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            HStack(spacing: 8) {
                Text(theme.name)
                    .font(.system(size: typography.secondary,
                                  weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? interfaceTheme.accent : interfaceTheme.subtext.opacity(0.5))
                    .font(.system(size: typography.body))
            }
        }
        .padding(10)
        .background(isSelected ? interfaceTheme.accent.opacity(0.1) : interfaceTheme.contentBackground,
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke(isSelected ? interfaceTheme.accent : interfaceTheme.text.opacity(isHovered ? 0.3 : 0.12),
                    lineWidth: isSelected ? 2 : 1))
        // The keyboard focus is a ring outside the card, so it shows on a selected one too.
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(interfaceTheme.accent, lineWidth: 2)
            .padding(-3).opacity(isFocused ? 1 : 0))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onHover { isHovered = $0 }
    }

    private var preview: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach([theme.herdr.red, theme.herdr.yellow, theme.herdr.green], id: \.self) { hex in
                    Circle().fill(c(hex)).frame(width: 5, height: 5)
                }
                Spacer(minLength: 6)
                RoundedRectangle(cornerRadius: 2).fill(c(theme.herdr.surface0)).frame(width: 30, height: 7)
                RoundedRectangle(cornerRadius: 2).fill(c(theme.herdr.accent, 0.35)).frame(width: 30, height: 7)
            }
            .padding(.horizontal, 6)
            .frame(height: 14)
            .background(c(theme.herdr.panel))

            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    sidebarRow(active: true, dot: theme.herdr.yellow)
                    sidebarRow(active: false, dot: theme.herdr.green)
                    sidebarRow(active: false, dot: theme.herdr.blue)
                    Spacer(minLength: 0)
                }
                .padding(5)
                .frame(width: 44)
                .frame(maxHeight: .infinity)
                .background(c(theme.herdr.panel))

                VStack(alignment: .leading, spacing: 3) {
                    terminalLine([("❯ ", theme.herdr.accent), ("git status", theme.foreground)])
                    terminalLine([("modified: ", theme.ansi[3]), ("app.swift", theme.foreground)])
                    terminalLine([("+ added ", theme.ansi[2]), ("- removed", theme.ansi[1])])
                    Spacer(minLength: 0)
                    swatches(Array(theme.ansi[0..<8]))
                    swatches(Array(theme.ansi[8..<16]))
                }
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(c(theme.background))
            }
        }
    }

    private func sidebarRow(active: Bool, dot: UInt32) -> some View {
        HStack(spacing: 3) {
            Circle().fill(c(dot)).frame(width: 4, height: 4)
            RoundedRectangle(cornerRadius: 1).fill(c(theme.herdr.text, active ? 0.8 : 0.35)).frame(height: 3)
        }
        .padding(.horizontal, 3)
        .frame(height: 9)
        .background(active ? c(theme.herdr.surface0) : .clear, in: RoundedRectangle(cornerRadius: 2))
    }

    private func terminalLine(_ parts: [(String, UInt32)]) -> some View {
        parts.reduce(Text("")) { $0 + Text($1.0).foregroundColor(c($1.1)) }
            .font(.system(size: 8, design: .monospaced))
            .lineLimit(1)
    }

    private func swatches(_ colors: [UInt32]) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(colors.enumerated()), id: \.offset) { _, hex in
                RoundedRectangle(cornerRadius: 1.5).fill(c(hex)).frame(height: 7)
            }
        }
    }
}
