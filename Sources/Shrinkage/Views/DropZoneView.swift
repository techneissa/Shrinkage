import SwiftUI

struct DropZoneView: View {
    let model: ShrinkageModel
    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Drop files or folders to shrink")
                .font(.title3.weight(.medium))
            Text("PDF · Images · Video · Audio · Office, iWork, OpenDocument, EPUB")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("Choose Files…", systemImage: "folder") {
                model.chooseFiles()
            }
            .keyboardShortcut("o")
            // The only control in the empty state becomes first responder on
            // launch, which would draw a focus ring around it. ⌘O still works.
            .focusEffectDisabled()
            .hoverTint()
            .padding(.top, 4)

            ForEach(model.unavailableBackends, id: \.backend.id) { entry in
                Label {
                    Text("\(entry.backend.displayName): \(entry.reason)")
                        .textSelection(.enabled)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.orange)
                }
                .font(.callout)
                .padding(.top, 8)
                .accessibilityLabel("\(entry.backend.displayName) unavailable. \(entry.reason)")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .foregroundStyle(.quaternary)
                .padding(theme == .standard ? 0 : 6)
        }
        // Liquid Glass and Frosted give the empty list the pane the list has.
        .modifier(DropZonePane(isShown: theme != .standard))
    }
}

private struct DropZonePane: ViewModifier {
    let isShown: Bool

    func body(content: Content) -> some View {
        if isShown {
            content.themedSurface(.list, cornerRadius: 8)
        } else {
            content
        }
    }
}
