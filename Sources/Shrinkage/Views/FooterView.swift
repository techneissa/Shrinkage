import SwiftUI

struct FooterView: View {
    @Bindable var model: ShrinkageModel

    var body: some View {
        HStack(spacing: 12) {
            if let pending = model.besideRunToConfirm, !model.isCompressing {
                besideConfirmation(count: pending.count)
            } else {
                SummaryView(model: model)
                Spacer()
                buttons
            }
        }
        .controlSize(.large)
        .focusEffectDisabled()
    }

    @ViewBuilder
    private var buttons: some View {
        if model.isCompressing {
            Button("Cancel") { model.cancel() }
                .keyboardShortcut(.cancelAction)
                .focusEffectDisabled()
                .hoverTint()
            runningButton
        } else {
            Toggle("Reveal in Finder", isOn: $model.revealWhenFinished)
                .toggleStyle(.checkbox)
                .focusEffectDisabled()
                .help("Show the output folder in Finder when finished")
            Button("Clear") { model.removeAll() }
                .disabled(model.jobs.isEmpty)
                .buttonBorderShape(.capsule)
                .focusEffectDisabled()
                .hoverFill(.red) { Text("Clear") }
            Button { model.compress() } label: {
                Label(compressTitle, systemImage: Self.symbol)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canCompress)
            .buttonBorderShape(.capsule)
            .focusEffectDisabled()
            .themedProminentButton()
            .help("Originals are never modified. Results go to the output folder.")
        }
    }

    /// Asked inline before a large run that would write beside the
    /// originals, so nobody finds new files in every folder by surprise.
    @ViewBuilder
    private func besideConfirmation(count: Int) -> some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.yellow)
            .accessibilityHidden(true)
        Text("No output folder is set, so \(count) new files will be saved next to their originals, each named like \"photo\(OutputSettings.besideSuffix).jpg\".")
            .font(.callout)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        Button("Cancel") { model.cancelBesideRun() }
            .keyboardShortcut(.cancelAction)
            .buttonBorderShape(.capsule)
            .focusEffectDisabled()
            .hoverTint()
        Button { model.confirmBesideRun() } label: {
            Label("Shrink \(count) Files", systemImage: Self.symbol)
        }
        .keyboardShortcut(.defaultAction)
        .buttonBorderShape(.capsule)
        .focusEffectDisabled()
        .themedProminentButton()
        .help("Save the results beside the originals. Originals are never modified.")
    }

    private static let symbol = "arrow.down.circle"

    private var compressTitle: String {
        let count = model.jobs.count
        switch count {
        case 0: return "Shrink"
        case 1: return "Shrink 1 File"
        default: return "Shrink \(count) Files"
        }
    }

    /// The Shrink button during a run: a pale track that fills with the
    /// accent as files finish. It is the same button with its own label
    /// hidden, so it keeps the look and size of the one that was clicked.
    private var runningButton: some View {
        let title = "Shrinking \(model.completedCount) of \(model.runCount)"
        let fraction = model.runFraction
        let label = Label(title, systemImage: Self.symbol).monospacedDigit()
        return Button {} label: { label.hidden() }
            .buttonBorderShape(.capsule)
            .focusEffectDisabled()
            .tint(Color.accentColor.opacity(0.5))
            .themedProminentButton()
            .allowsHitTesting(false)
            .overlay {
                GeometryReader { proxy in
                    Color.accentColor
                        .frame(width: proxy.size.width * fraction)
                }
                .clipShape(Capsule())
                .animation(.easeOut(duration: 0.25), value: fraction)
            }
            .overlay { label.foregroundStyle(.white) }
            .accessibilityRepresentation {
                ProgressView(title, value: fraction)
            }
    }
}
