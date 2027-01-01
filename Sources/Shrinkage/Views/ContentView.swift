import SwiftUI

struct ContentView: View {
    @Environment(ShrinkageModel.self) private var model
    @Environment(UpdateController.self) private var updates
    @State private var isDropTargeted = false
    /// Whether the activity log is open, remembered between launches.
    @AppStorage("activityLogExpanded") private var isLogExpanded = false

    var body: some View {
        @Bindable var model = model

        MainLayout {
            UpdateBanner(updates: updates)
            fileArea
                .layoutValue(key: MainLayout.Part.self, value: .files)
            SettingsPanel(model: model)
            ActivityLogView(entries: model.log, isExpanded: $isLogExpanded, onClear: model.clearLog)
                .layoutValue(key: MainLayout.Part.self, value: .log)
            FooterView(model: model)
        }
        .padding(12)
        // The least height comes from the layout, so the window is never too
        // small for the settings that are open.
        .frame(minWidth: 760)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedWindowBackground()
        .onReceive(NotificationCenter.default.publisher(for: .openFiles)) { _ in
            openPending()
        }
        .task {
            openPending()
            updates.checkIfDue()
        }
    }

    private func openPending() {
        let pending = PendingOpen.drain()
        model.add(urls: pending.add)
        model.add(urls: pending.shrink, thenShrink: true)
    }

    /// The drop target is the file area alone, so the highlight frames that
    /// box and not the whole window.
    private var fileArea: some View {
        Group {
            if model.jobs.isEmpty {
                DropZoneView(model: model)
            } else {
                FileListView(model: model)
            }
        }
        // At least five rows stay visible; the window's minimum size
        // follows, since it is sized to its content.
        .frame(maxWidth: .infinity, minHeight: 190, maxHeight: .infinity)
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .opacity(isDropTargeted ? 1 : 0)
                .allowsHitTesting(false)
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls: urls)
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
    }
}

/// The window's parts from top to bottom. Everything keeps its own height
/// except the files, which take the rest. In a small window the open log
/// gives way before the files do, so opening it does not grow the window.
private struct MainLayout: Layout {
    enum Role { case files, log, other }
    struct Part: LayoutValueKey { static let defaultValue = Role.other }

    var spacing: CGFloat = 12
    var minimumHeight: CGFloat = 516

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let heights = heights(width: width, height: proposal.height, subviews)
        return CGSize(width: width, height: heights.reduce(spacing * CGFloat(max(0, subviews.count - 1)), +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (subview, height) in zip(subviews, heights(width: bounds.width, height: bounds.height, subviews)) {
            subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height + spacing
        }
    }

    private func heights(width: CGFloat, height: CGFloat?, _ subviews: Subviews) -> [CGFloat] {
        func natural(_ subview: LayoutSubview, _ height: CGFloat?) -> CGFloat {
            subview.sizeThatFits(ProposedViewSize(width: width, height: height)).height
        }
        // The least each part needs; the log and the files then share the rest.
        var heights = subviews.map { natural($0, $0[Part.self] == .other ? nil : 0) }
        var spare = max(height ?? 0, minimumHeight) - heights.reduce(spacing * CGFloat(max(0, subviews.count - 1)), +)
        for (index, subview) in subviews.enumerated() where subview[Part.self] == .log {
            let wanted = natural(subview, nil) - heights[index]
            let given = height == nil ? wanted : min(max(0, spare), max(0, wanted))
            heights[index] += given
            spare -= given
        }
        if let files = subviews.firstIndex(where: { $0[Part.self] == .files }), spare > 0 {
            heights[files] += spare
        }
        return heights
    }
}
