import AppKit
import SwiftUI

/// A wash of colour over a control while the pointer is on it. Bordered
/// macOS buttons give no hover feedback of their own, so this adds some.
///
/// By default the wash is masked by the control's own rendering, so it
/// follows the bezel exactly whatever shape the system draws. Because the
/// bezel is translucent that wash stays soft; `HoverFill` draws a solid
/// capsule instead. Nothing is drawn while the control is disabled.
struct HoverTint: ViewModifier {
    var color: Color = .accentColor
    /// Opacity of the wash at full hover.
    var strength: Double = 0.45
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .overlay {
                color
                    .mask { content }
                    .opacity(isHovering && isEnabled ? strength : 0)
                    .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .onHover { isHovering = $0 }
    }
}

/// A solid capsule of colour over a button on hover, with the label drawn
/// again on top in white so the fill does not tint it. The button should
/// use `.buttonBorderShape(.capsule)` so the two shapes match.
struct HoverFill<Label: View>: ViewModifier {
    var color: Color
    var strength: Double
    @ViewBuilder var label: Label
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .overlay {
                ZStack {
                    Capsule().fill(color)
                    label.foregroundStyle(.white)
                }
                .opacity(isHovering && isEnabled ? strength : 0)
                .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .onHover { isHovering = $0 }
    }
}

/// A prominent button turns a deeper, fuller shade of the accent while the
/// pointer is on it. Changing the tint recolours the bezel alone, so the
/// label stays crisp white; a wash over the whole control would dull it.
struct HoverVivid: ViewModifier {
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .tint(isHovering && isEnabled ? Self.vividAccent : Color.accentColor)
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .onHover { isHovering = $0 }
    }

    /// The accent with more saturation and a little less brightness. Grey
    /// accents gain no saturation, which would give them a random hue.
    static var vividAccent: Color {
        guard let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return .accentColor }
        let saturation = accent.saturationComponent
        return Color(
            hue: accent.hueComponent,
            saturation: saturation < 0.1 ? saturation : min(1, saturation + 0.12),
            brightness: accent.brightnessComponent * 0.9
        )
    }
}

extension View {
    /// Tints the view with the given colour on hover, following its shape.
    func hoverTint(_ color: Color = .accentColor, strength: Double = 0.45) -> some View {
        modifier(HoverTint(color: color, strength: strength))
    }

    /// Fills the button with a solid capsule of colour on hover and keeps
    /// the given label white above it. Pass the same label the button shows.
    func hoverFill<Label: View>(
        _ color: Color,
        strength: Double = 1,
        @ViewBuilder label: () -> Label
    ) -> some View {
        modifier(HoverFill(color: color, strength: strength, label: label))
    }

    /// Deepens a prominent, already coloured button on hover.
    func hoverVivid() -> some View {
        modifier(HoverVivid())
    }
}
