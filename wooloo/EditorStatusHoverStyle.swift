import AppKit
import SwiftUI

// The hover fill and the pointing-hand cursor of the status bar's controls (#481, N4). The rules are
// `EditorStatusHover` and `EditorStatusPointer`.

/// The bar's button style: a plain button that fills under the pointer.
struct EditorStatusButtonStyle: ButtonStyle {
    /// The plain style dims a disabled button; a custom style does not, so a disabled one (Mark Viewed with "Save first")
    /// would look enabled.
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? 1 : EditorStatusHover.disabledOpacity)
            .editorStatusHover(pressed: configuration.isPressed)
    }
}

extension View {
    /// The fill and the cursor, for a control that has no button style to take them from (a borderless `Menu`).
    func editorStatusHover(pressed: Bool = false) -> some View {
        modifier(EditorStatusHoverModifier(pressed: pressed))
    }
}

struct EditorStatusHoverModifier: ViewModifier {
    let pressed: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    @State private var pointer = EditorStatusPointer()

    private var fill: Double {
        EditorStatusHover.fillOpacity(hovering: hovering, pressed: pressed, enabled: isEnabled)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: EditorStatusHover.cornerRadius, style: .continuous)
    }

    func body(content: Content) -> some View {
        content
            .background { fillShape }
            .contentShape(shape)
            .onHover { inside in
                hovering = inside
                apply(pointer.update(hovering: inside, enabled: isEnabled))
            }
            .onChange(of: isEnabled) { _, enabled in
                apply(pointer.update(hovering: hovering, enabled: enabled))
            }
            .onDisappear {
                hovering = false
                apply(pointer.end())
            }
    }

    /// A background that reaches past the control's frame, so no item grows because of it.
    private var fillShape: some View {
        shape
            .fill(Color.primary.opacity(fill))
            .padding(.horizontal, -EditorStatusHover.horizontalReach)
            .padding(.vertical, -EditorStatusHover.verticalReach)
    }

    private func apply(_ action: EditorStatusPointer.Action?) {
        switch action {
        case .push?: NSCursor.pointingHand.push()
        case .pop?: NSCursor.pop()
        case nil: break
        }
    }
}
