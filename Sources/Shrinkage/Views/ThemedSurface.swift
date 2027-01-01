import AppKit
import SwiftUI

/// The kinds of surface the theme draws.
enum SurfaceKind {
    /// A raised panel holding controls: settings cards, the activity log.
    case card
    /// The file list's frame, which must stay easy to read.
    case list
    /// A sunken track, such as behind a segmented choice.
    case well
}

/// Fills and edges a surface in the current theme. Standard is the look the
/// app always had. Liquid Glass uses the system's glass on macOS 26 and
/// later, and a translucent pane with a bright rim before that. Frosted
/// draws frosted-glass panes, and falls back to Standard with Reduce
/// Transparency on.
struct ThemedSurface: ViewModifier {
    let kind: SurfaceKind
    let cornerRadius: CGFloat
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.allowsSystemGlass) private var allowsSystemGlass

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius) }
    private var dark: Bool { scheme == .dark }
    private var effective: AppTheme { theme == .frosted && reduceTransparency ? .standard : theme }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), allowsSystemGlass, effective == .liquidGlass, kind != .well {
            // The system adapts glass to Reduce Transparency and Increase
            // Contrast by itself. The list is tinted so rows stay easy to read.
            content.glassEffect(
                kind == .list ? .regular.tint(Color(nsColor: .controlBackgroundColor).opacity(0.35)) : .regular,
                in: shape
            )
        } else {
            content
                .background {
                    // The shadow belongs to the pane, not to the text on it.
                    fill.shadow(color: shadowColor, radius: shadowRadius, y: shadowRadius / 2)
                }
                .overlay { edge.allowsHitTesting(false) }
        }
    }

    // MARK: Fill

    @ViewBuilder
    private var fill: some View {
        switch (effective, kind) {
        case (.standard, .card): shape.fill(.quaternary.opacity(0.5))
        case (.standard, .list): shape.fill(.background)
        case (.standard, .well): shape.fill(.quaternary)

        // Before macOS 26: glass imitated with a thin material.
        case (.liquidGlass, .card): shape.fill(.ultraThinMaterial)
        case (.liquidGlass, .list): shape.fill(.thinMaterial)

        case (.frosted, .card): shape.fill(.thinMaterial)
        case (.frosted, .list): shape.fill(.regularMaterial)

        case (.liquidGlass, .well), (.frosted, .well):
            shape.fill(Color.primary.opacity(dark ? 0.10 : 0.06))
        }
    }

    // MARK: Edge

    @ViewBuilder
    private var edge: some View {
        let width: CGFloat = contrast == .increased ? 1.5 : 1
        switch (effective, kind) {
        case (.standard, .well):
            EmptyView()
        case (.standard, _):
            shape.strokeBorder(.quaternary, lineWidth: width)

        case (.liquidGlass, .well):
            EmptyView()
        case (.liquidGlass, _):
            // Light catching the top-left rim and, fainter, the opposite one.
            shape.strokeBorder(LiquidPalette.rim(dark: dark), lineWidth: width)

        case (.frosted, .well):
            shape.strokeBorder(.white.opacity(dark ? 0.08 : 0.35), lineWidth: width)
        case (.frosted, _):
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(dark ? 0.22 : 0.75), .white.opacity(dark ? 0.06 : 0.30)],
                    startPoint: .top, endPoint: .bottom
                ),
                lineWidth: width
            )
        }
    }

    // MARK: Shadow

    private var shadowColor: Color {
        switch (effective, kind) {
        case (.standard, _), (_, .well): .clear
        case (.liquidGlass, _): .black.opacity(dark ? 0.35 : 0.10)
        case (.frosted, _): .black.opacity(dark ? 0.30 : 0.07)
        }
    }

    private var shadowRadius: CGFloat {
        effective == .standard ? 0 : 10
    }
}

/// The colours Liquid Glass is laid over, and its imitation before macOS 26.
enum LiquidPalette {
    static func rim(dark: Bool) -> LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .white.opacity(dark ? 0.45 : 0.95), location: 0),
                .init(color: .white.opacity(dark ? 0.06 : 0.20), location: 0.45),
                .init(color: .white.opacity(dark ? 0.18 : 0.55), location: 1),
            ],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }

    /// Light across the top of a prominent control, for the imitation.
    static let band = LinearGradient(
        stops: [
            .init(color: .white.opacity(0.38), location: 0),
            .init(color: .white.opacity(0.08), location: 0.5),
            .init(color: .clear, location: 0.55),
        ],
        startPoint: .top, endPoint: .bottom
    )

    static let teal = Color(red: 0.20, green: 0.74, blue: 0.80)
    static let violet = Color(red: 0.72, green: 0.44, blue: 0.96)
}

/// A soft wash of colour for glass to bend and catch light from. Plain
/// window grey would leave the glass with nothing to show.
struct LiquidBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let strength = scheme == .dark ? 0.50 : 0.45
        Color(nsColor: .windowBackgroundColor)
            .overlay {
                GeometryReader { proxy in
                    let size = max(proxy.size.width, proxy.size.height)
                    ZStack {
                        blob(Color.accentColor, strength, at: .topLeading, radius: size * 0.75)
                        blob(LiquidPalette.violet, strength * 0.8, at: .topTrailing, radius: size * 0.6)
                        blob(LiquidPalette.teal, strength * 0.8, at: .bottomTrailing, radius: size * 0.7)
                    }
                }
            }
    }

    private func blob(_ color: Color, _ opacity: Double, at center: UnitPoint, radius: CGFloat) -> some View {
        RadialGradient(colors: [color.opacity(opacity), .clear], center: center, startRadius: 0, endRadius: radius)
    }
}

/// The prominent button of a view: Shrink, Install and Relaunch. Liquid
/// Glass gets the system's glass button on macOS 26 and later, with its own
/// hover and press feedback; everywhere else the button turns a richer
/// shade of the accent on hover.
struct ThemedProminentButton: ViewModifier {
    @Environment(\.appTheme) private var theme
    @Environment(\.allowsSystemGlass) private var allowsSystemGlass

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), allowsSystemGlass, theme == .liquidGlass {
            content.buttonStyle(.glassProminent)
        } else if theme == .liquidGlass {
            let styled = content.buttonStyle(.borderedProminent)
            styled
                .overlay {
                    LiquidPalette.band
                        .mask { styled }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .hoverVivid()
        } else {
            content.buttonStyle(.borderedProminent).hoverVivid()
        }
    }
}

/// The chosen segment of a hand-drawn segmented choice: accent colour, or
/// tinted glass in Liquid Glass.
struct SelectionPill: View {
    let cornerRadius: CGFloat
    @Environment(\.appTheme) private var theme
    @Environment(\.allowsSystemGlass) private var allowsSystemGlass

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        if #available(macOS 26.0, *), allowsSystemGlass, theme == .liquidGlass {
            Color.clear.glassEffect(.regular.tint(.accentColor), in: shape)
        } else {
            shape.fill(Color.accentColor)
                .overlay {
                    if theme == .liquidGlass {
                        LiquidPalette.band.clipShape(shape)
                    }
                }
        }
    }
}

/// What sits behind a window's content, under the title bar too.
struct ThemedWindowBackground: View {
    @Environment(\.appTheme) private var theme

    var body: some View {
        switch theme {
        case .standard:
            Color.clear
        case .liquidGlass:
            LiquidBackdrop()
        case .frosted:
            // The popover material lets colour through and keeps text
            // readable in light and dark. Reduce Transparency makes the view
            // opaque by itself.
            VisualEffectBackground(material: .popover, blending: .behindWindow)
        }
    }
}

/// An `NSVisualEffectView`, kept active so the frost does not turn grey
/// when the window loses focus.
struct VisualEffectBackground: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blending: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
    }
}

extension View {
    /// Fills and edges the view as the current theme draws that surface.
    func themedSurface(_ kind: SurfaceKind, cornerRadius: CGFloat) -> some View {
        modifier(ThemedSurface(kind: kind, cornerRadius: cornerRadius))
    }

    /// Styles the view's prominent button for the current theme.
    func themedProminentButton() -> some View {
        modifier(ThemedProminentButton())
    }

    /// The theme's window background, reaching under the title bar.
    func themedWindowBackground() -> some View {
        background { ThemedWindowBackground().ignoresSafeArea() }
    }
}
