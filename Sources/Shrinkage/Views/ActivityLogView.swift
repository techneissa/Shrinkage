import SwiftUI

/// The activity log under the settings, never a modal. It is always there
/// and always in the same place. Closed it is one line: how many files
/// finished, warned and failed, then what the finished files add up to per
/// kind. Open it lists every entry of the session under that line.
struct ActivityLogView: View {
    let entries: [LogEntry]
    @Binding var isExpanded: Bool
    let onClear: () -> Void

    private var counts: LogCounts { LogCounts(entries) }

    /// The open list is as tall as its entries, up to about six lines, and
    /// gives way down to one in a small window. Then it scrolls.
    private static let listHeight: ClosedRange<CGFloat> = 21...130

    var body: some View {
        VStack(spacing: 4) {
            header
            if isExpanded {
                Divider()
                list
            }
        }
        .foldingCard()
        .focusEffectDisabled()
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    tally(.success, counts.success)
                    tally(.warning, counts.warning)
                    tally(.error, counts.error)
                    headline
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: Fold.headerHeight)
                .contentShape(Rectangle())
            }
            .focusEffectDisabled()
            .accessibilityLabel(accessibilitySummary)
            .accessibilityHint(isExpanded ? "Hides the log" : "Shows the full log")

            // Always there, so nothing shifts when the log opens.
            Button("Clear Log", action: onClear)
                .buttonStyle(.borderless)
                .controlSize(.small)
                .focusEffectDisabled()
                .disabled(entries.isEmpty)

            Button(action: toggle) {
                FoldChevron(isExpanded: isExpanded)
                    .contentShape(Rectangle())
            }
            .focusEffectDisabled()
            .help(isExpanded ? "Hide the log" : "Show the full log")
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .font(.callout)
    }

    private func toggle() {
        withAnimation(Fold.animation) { isExpanded.toggle() }
    }

    /// What the finished files add up to, in the longest wording that fits
    /// on the line; the shortest wraps. Before any file finished, the latest
    /// entry.
    @ViewBuilder
    private var headline: some View {
        let totals = LogTotals(entries)
        if !totals.isEmpty {
            ViewThatFits(in: .horizontal) {
                Text(totals.full).lineLimit(1)
                Text(totals.compact).lineLimit(1)
                Text(totals.total)
            }
            .help(totals.full)
        } else {
            // The open log lists it in full right below.
            Text(isExpanded ? "" : entries.last?.text ?? Self.emptyText)
        }
    }

    private static let emptyText = "Files you shrink are listed here."

    /// A count with its icon. Zero stays in place, faded, so the three
    /// counts never shift.
    private func tally(_ kind: LogEntry.Kind, _ count: Int) -> some View {
        HStack(spacing: 4) {
            Self.icon(kind)
            Text("\(count)")
                .monospacedDigit()
                .foregroundStyle(count == 0 ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
        }
        .opacity(count == 0 ? 0.45 : 1)
        .fixedSize()
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(entries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Self.icon(entry.kind)
                                .font(.caption)
                            Text(entry.date, format: .dateTime.hour().minute().second())
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.tertiary)
                            Text(entry.text)
                                .font(.callout)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .id(entry.id)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(minHeight: Self.listHeight.lowerBound, maxHeight: Self.listHeight.upperBound)
            .overlay {
                if entries.isEmpty {
                    Text(Self.emptyText)
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            // The newest entry stays in view as a run adds more.
            .onAppear { proxy.scrollTo(entries.last?.id, anchor: .bottom) }
            .onChange(of: entries.last?.id) { _, last in
                withAnimation { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    /// The same icons and colors as the rows.
    @ViewBuilder
    static func icon(_ kind: LogEntry.Kind) -> some View {
        switch kind {
        case .success:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .warning:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }

    private var accessibilitySummary: String {
        func plural(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
        let totals = LogTotals(entries)
        let base = "Activity: \(counts.success) done, \(plural(counts.warning, "warning")), \(plural(counts.error, "error"))"
        return totals.isEmpty ? base : "\(base). \(totals.full)"
    }
}
