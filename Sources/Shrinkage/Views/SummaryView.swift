import SwiftUI

struct SummaryView: View {
    let model: ShrinkageModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            if let actual = model.totalActualSize {
                Text("\(ByteFormat.string(model.totalOriginalSize)) → \(ByteFormat.string(actual))")
                    .monospacedDigit()
                if let reduction = ByteFormat.reduction(from: model.totalOriginalSize, to: actual) {
                    percentTag(ByteFormat.savingsLabel(reduction: reduction, estimated: false), reduction: reduction)
                }
            } else if let estimated = model.totalEstimatedSize {
                Text("\(ByteFormat.string(model.totalOriginalSize)) → ~\(ByteFormat.string(estimated))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if let reduction = ByteFormat.reduction(from: model.totalOriginalSize, to: estimated) {
                    percentTag(ByteFormat.savingsLabel(reduction: reduction, estimated: true), reduction: reduction)
                }
            } else if !model.jobs.isEmpty {
                Text("\(model.jobs.count) file\(model.jobs.count == 1 ? "" : "s")")
                    .foregroundStyle(.secondary)
            }

            if model.isEstimating {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Estimating")
            }
        }
    }

    private func percentTag(_ text: String, reduction: Int) -> some View {
        let color = SavingsPalette.color(forReduction: reduction, scheme: colorScheme)
        return Text(text)
            .font(.callout.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}
