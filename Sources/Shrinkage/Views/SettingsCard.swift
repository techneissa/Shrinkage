import SwiftUI

/// A rounded panel with a header row and settings underneath. Two of them sit
/// side by side under the file list: the file kind tabs with that kind's
/// settings, and the shared output settings. They fold together, down to
/// their headers. A locked card disables everything but folding.
struct SettingsCard<Header: View, Content: View>: View {
    let isExpanded: Bool
    var isLocked = false
    @ViewBuilder let header: Header
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
                .frame(height: Fold.headerHeight)
            if isExpanded {
                VStack(alignment: .leading, spacing: 14) {
                    content
                }
                .disabled(isLocked)
            }
        }
        .foldingCard()
    }
}

extension SettingsCard where Header == CardTitle {
    /// A card with a plain centered title that does not fold.
    init(title: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.init(isExpanded: true, header: { CardTitle(title: title, symbol: symbol) }, content: content)
    }
}

/// What the settings cards and the log share, so they look and move alike:
/// each is a bar that keeps its place and opens under its header, and the
/// arrow at the end of the header points right when closed and down when open.
enum Fold {
    static let headerHeight: CGFloat = 26
    static let animation = Animation.easeInOut(duration: 0.2)
}

struct FoldChevron: View {
    let isExpanded: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .frame(width: 20, height: Fold.headerHeight)
    }
}

extension View {
    /// The surface, corners and margins of a bar that folds.
    func foldingCard() -> some View {
        padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // What fades out as the card folds stays inside it.
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .themedSurface(.card, cornerRadius: 10)
    }
}

/// The centered title used by cards without tabs.
struct CardTitle: View {
    let title: String
    let symbol: String

    var body: some View {
        Label {
            Text(title)
                .font(.headline)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(Color.accentColor)
        }
        .labelStyle(.titleAndIcon)
        .frame(maxWidth: .infinity)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Shared sizes for settings rows.
enum SettingLayout {
    /// Width of sliders and other wide inline controls, so rows line up.
    static let controlWidth: CGFloat = 220
    /// Width of inline segmented choices such as Color or Codec.
    static let segmentWidth: CGFloat = 200
}

/// One setting inside a card: a small captioned label with an icon, and the
/// control underneath at full width. `inline` puts the control on the same
/// line, which suits switches and other short controls. `info` explains the
/// setting in a popover from an (i) after the label.
struct SettingField<Control: View>: View {
    let title: String
    let symbol: String
    var inline = false
    var info: String? = nil
    @ViewBuilder let control: Control

    var body: some View {
        if inline {
            HStack(alignment: .center, spacing: 8) {
                label
                    .fixedSize()
                Spacer(minLength: 12)
                control
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                label
                control
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var label: some View {
        HStack(spacing: 4) {
            Label(title, systemImage: symbol)
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
                .accessibilityHidden(true)
            if let info {
                InfoButton(title: title, text: info)
            }
        }
    }
}

/// The (i) after a setting's name. Clicking it explains the setting in a
/// popover headed by the setting's name.
struct InfoButton: View {
    let title: String
    let text: String
    @State private var isShown = false

    var body: some View {
        Button {
            isShown.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .focusEffectDisabled()
        .accessibilityLabel("About \(title)")
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.headline)
                Text(text)
                    .font(.callout)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .frame(width: 240, alignment: .leading)
        }
    }
}

/// "Keep metadata", the same switch in every kind that has one. `help`
/// names what that kind keeps.
struct KeepMetadataField: View {
    @Binding var isOn: Bool
    let help: String

    var body: some View {
        SettingField(
            title: "Keep metadata",
            symbol: "tag",
            inline: true,
            info: help
        ) {
            Toggle("Keep metadata", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .help(help + " Also the file's created and modified dates.")
    }
}
