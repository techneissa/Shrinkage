import SwiftUI

/// A segmented control drawn with plain SwiftUI. The system segmented picker
/// re-measures itself on every click inside a card row and visibly jitters;
/// this one has fixed geometry, so the segments never move.
struct SegmentedChoice<Option: Hashable>: View {
    @Binding var selection: Option
    let options: [Option]
    let label: (Option) -> String
    /// SF Symbol drawn before each label, when given.
    var symbol: ((Option) -> String)? = nil
    var accessibilityLabel: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button {
                    selection = option
                } label: {
                    Group {
                        if let symbol {
                            Label(label(option), systemImage: symbol(option))
                        } else {
                            Text(label(option))
                        }
                    }
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .background {
                    if isSelected {
                        SelectionPill(cornerRadius: 5)
                    }
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .themedSurface(.well, cornerRadius: 7)
        // Drawn by hand, so it fades itself when disabled as system controls do.
        .opacity(isEnabled ? 1 : 0.5)
        .focusEffectDisabled()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}
