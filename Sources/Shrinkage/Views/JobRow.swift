import SwiftUI

struct JobRow: View {
    static let columnSpacing: CGFloat = 8
    static let summaryWidth: CGFloat = 104
    static let sizeWidth: CGFloat = 76
    static let savedWidth: CGFloat = 64
    static let revealWidth: CGFloat = 20
    static let removeWidth: CGFloat = 24

    let job: CompactJob
    /// What the file will get, shown under its name.
    let settings: [SettingsTag]
    var isSelected = false
    let onReveal: () -> Void
    let onRemove: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: Self.columnSpacing) {
            statusIcon
                .frame(width: 14)

            // Long names, settings and messages wrap and the row grows with
            // them, so nothing is cut off.
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(job.name)
                    if job.hasCustomSettings {
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .help("Uses its own settings")
                            .accessibilityLabel("Custom settings")
                    }
                }

                // A failure or a warning takes the place of the settings; it
                // matters more.
                if case .failed(let message) = job.status {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(Color.red)
                } else if job.isDone, let warning = job.warning {
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(Color.orange)
                } else if !settings.isEmpty {
                    settingsText
                        .font(.caption)
                        .accessibilityLabel("Settings: \(settings.map(\.text).joined(separator: ", "))")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(job.summary)
                .multilineTextAlignment(.trailing)
                .frame(width: Self.summaryWidth, alignment: .trailing)
                .foregroundStyle(.secondary)

            Text(ByteFormat.string(job.originalSize))
                .frame(width: Self.sizeWidth, alignment: .trailing)
                .foregroundStyle(.secondary)

            resultCell
                .frame(width: Self.sizeWidth, alignment: .trailing)

            savedCell
                .frame(width: Self.savedWidth, alignment: .trailing)

            Button {
                onReveal()
            } label: {
                Image(systemName: "magnifyingglass.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .focusEffectDisabled()
            .help("Show in Finder")
            .accessibilityLabel("Show \(job.name) in Finder")
            .frame(width: Self.revealWidth)

            Button {
                onRemove()
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .focusEffectDisabled()
            .help("Remove")
            .accessibilityLabel("Remove \(job.name)")
            .frame(width: Self.removeWidth)
        }
        .monospacedDigit()
        .padding(.vertical, 2)
        .background(alignment: .leading) { statusFill }
        .background { hoverTint }
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .animation(.easeOut(duration: 0.25), value: job.progress)
        .animation(.easeOut(duration: 0.4), value: job.status)
        .accessibilityElement(children: .combine)
    }

    /// "JPEG · 80% · 2048 px", with values the file changed from the
    /// defaults in the accent color.
    private var settingsText: Text {
        settings.enumerated().reduce(Text("")) { text, item in
            let separator = item.offset == 0 ? Text("") : Text(" · ").foregroundStyle(.tertiary)
            let word = Text(item.element.text)
                .foregroundStyle(item.element.isCustom ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            return text + separator + word
        }
    }

    /// The wash behind the row: the accent filling from the left while the
    /// file shrinks, then green when it is done, orange when it is done with
    /// a warning, and red when it failed. It covers the same area as the
    /// selection highlight. On a selected row the color would vanish into
    /// the highlight, so the wash is white there and the status icon carries
    /// the color.
    @ViewBuilder
    private var statusFill: some View {
        if let fill {
            GeometryReader { proxy in
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? Color.white.opacity(0.22) : fill.color.opacity(fill.opacity))
                    .frame(width: proxy.size.width * min(max(fill.fraction, 0), 1))
            }
            // The list insets rows by this much inside the highlight.
            .padding(.horizontal, -6)
            .padding(.vertical, -4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// A light wash of the selection color under the pointer, over the same
    /// area as the highlight. Selected rows have the highlight already.
    private var hoverTint: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color.accentColor.opacity(isHovering && !isSelected ? 0.10 : 0))
            .padding(.horizontal, -6)
            .padding(.vertical, -4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Finished rows stay tinted, so a little lighter than a running one.
    private var fill: (color: Color, fraction: Double, opacity: Double)? {
        switch job.status {
        case .running: job.progress.map { (Color.accentColor, $0, 0.14) }
        case .done: (job.warning == nil ? Color.green : Color.orange, 1, 0.11)
        case .failed: (Color.red, 1, 0.11)
        case .queued, .estimating: nil
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch job.status {
        case .queued:
            Image(systemName: "circle.dashed")
                .foregroundStyle(.tertiary)
                .accessibilityLabel("Queued")
        case .running:
            if let progress = job.progress {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .accessibilityLabel("Shrinking, \(Int((progress * 100).rounded())) percent")
            } else {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityLabel("Shrinking")
            }
        case .estimating:
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel("Estimating")
        case .done:
            if job.warning == nil {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Done")
            } else {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(Color.orange)
                    .accessibilityLabel("Done, with a warning")
            }
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.red)
                .accessibilityLabel("Failed")
        }
    }

    @ViewBuilder
    private var resultCell: some View {
        if job.isFailed {
            Text("–")
                .foregroundStyle(.tertiary)
        } else if let actual = job.actualSize {
            Text(ByteFormat.string(actual))
                .foregroundStyle(compressedColor)
        } else if let estimated = job.estimatedSize {
            Text("~").foregroundStyle(.tertiary)
                + Text(ByteFormat.string(estimated)).foregroundStyle(compressedColor)
        } else {
            Text("–")
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private var savedCell: some View {
        if let reductionPercent {
            Text(ByteFormat.savingsCell(reduction: reductionPercent, estimated: job.actualSize == nil))
                .foregroundStyle(compressedColor)
                .fontWeight(.semibold)
                .multilineTextAlignment(.trailing)
                .help(reductionPercent < 0 ? "The result would be larger than the original. Try lower quality or a smaller size." : "")
        } else {
            Text("–")
                .foregroundStyle(.tertiary)
        }
    }

    /// Nothing for a failed file: an estimate left from before would read as
    /// a success.
    private var reductionPercent: Int? {
        guard !job.isFailed, let basis = job.actualSize ?? job.estimatedSize else { return nil }
        return ByteFormat.reduction(from: job.originalSize, to: basis)
    }

    private var compressedColor: Color {
        SavingsPalette.color(forReduction: reductionPercent ?? 0, scheme: colorScheme)
    }
}
