import AppKit
import QuickLook
import SwiftUI

struct FileListView: View {
    @Bindable var model: ShrinkageModel
    @FocusState private var isListFocused: Bool
    @State private var keyMonitor: Any?
    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            List(selection: $model.selection) {
                if model.grouping == .none {
                    rows(model.arrangedJobs)
                } else {
                    // Headers are rows of their own rather than section headers,
                    // which macOS spaces far apart. Without a tag they cannot be
                    // selected.
                    let groups = model.arrangedGroups
                    let firstGroupID = groups.first?.id
                    ForEach(groups) { group in
                        groupHeader(group)
                            .padding(.top, group.id == firstGroupID ? 0 : 6)
                            .listRowSeparator(.hidden)
                        if !model.collapsedGroups.contains(group.id) {
                            rows(group.jobs)
                        }
                    }
                }
            }
            .listStyle(.inset)
            // The themed surface below shows through instead of the list's own.
            .scrollContentBackground(theme == .standard ? .automatic : .hidden)
            // The menu receives the rows it applies to: the whole selection
            // when a selected row is clicked, the single row otherwise, or
            // nothing when the empty area below the rows is clicked.
            .contextMenu(forSelectionType: CompactJob.ID.self) { ids in
                if ids.isEmpty {
                    listMenu
                } else {
                    rowMenu(for: ids)
                }
            } primaryAction: { ids in
                model.quickLook(ids)
            }
            .quickLookPreview($model.quickLookItem, in: model.quickLookItems)
            .focused($isListFocused)
            .focusEffectDisabled()
            // Clicking a row selects it but does not always make the list key,
            // so focus follows selection to keep the Delete key working.
            .onChange(of: model.selection) { _, selection in
                if !selection.isEmpty { isListFocused = true }
            }
            .onDeleteCommand { model.removeSelected() }
            .onKeyPress(.delete) {
                guard !model.selection.isEmpty else { return .ignored }
                model.removeSelected()
                return .handled
            }
            .accessibilityLabel("Files to shrink")
        }
        // A monitor rather than a key handler on the list: once Quick Look
        // is open its panel has the keyboard, and Space must still close it.
        .onAppear {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [model] event in
                // Local monitors run on the main thread; the marker only
                // tells the compiler so.
                nonisolated(unsafe) let key = event
                let handled = MainActor.assumeIsolated { PreviewKeys.handle(key, model: model) }
                return handled ? nil : event
            }
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .themedSurface(.list, cornerRadius: 8)
    }

    private func rows(_ jobs: [CompactJob]) -> some View {
        ForEach(jobs) { job in
            let isSelected = model.selection.contains(job.id)
            JobRow(
                job: job,
                settings: model.settingsLine(for: job),
                isSelected: isSelected,
                // A selected row's button reveals the whole selection.
                onReveal: { model.revealOriginals(isSelected ? model.selection : [job.id]) },
                onRemove: { model.remove(job) }
            )
                .tag(job.id)
                .listRowSeparator(.visible)
        }
    }

    /// A section's header: a chevron, the group's icon, its title and how
    /// many files it holds. Clicking anywhere on it folds the group.
    private func groupHeader(_ group: JobGroup) -> some View {
        let isCollapsed = model.collapsedGroups.contains(group.id)
        return Button {
            withAnimation(.easeOut(duration: 0.2)) { model.toggleGroup(group.id) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .frame(width: 10)
                Image(systemName: group.symbol)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 16)
                Text(group.title)
                    .foregroundStyle(.primary)
                Text("\(group.jobs.count)")
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                Spacer(minLength: 0)
            }
            .font(.callout.weight(.semibold))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(isCollapsed ? "Show these files" : "Hide these files")
        .accessibilityLabel("\(group.title), \(group.jobs.count) file\(group.jobs.count == 1 ? "" : "s")")
        .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
    }

    @ViewBuilder
    private func rowMenu(for ids: Set<CompactJob.ID>) -> some View {
        let count = ids.count
        let plural = count == 1 ? "" : "s"
        let hasResults = model.hasResults(in: ids)
        let hasFailures = model.jobs.contains { ids.contains($0.id) && $0.isFailed }
        let hasCustomSettings = model.jobs.contains { ids.contains($0.id) && $0.hasCustomSettings }

        Button("Quick Look") { model.quickLook(ids) }
        Button("Open") { model.openOriginals(ids) }
        Button("Show in Finder") { model.revealOriginals(ids) }

        Divider()

        Button(hasFailures ? "Retry" : count == 1 ? "Shrink This File" : "Shrink These \(count) Files") {
            model.compress(only: ids)
        }
        .disabled(!model.canCompress)
        Button("Open Result") { model.openResults(ids) }
            .disabled(!hasResults)
        Button("Show Result in Finder") { model.revealResults(ids) }
            .disabled(!hasResults)

        Divider()

        Button(count == 1 ? "Edit Settings for This File" : "Edit Settings for These \(count) Files") {
            model.selection = ids
            model.editsSelection = true
        }
        .disabled(model.isCompressing)
        Button("Use Default Settings") { model.useDefaultSettings(ids) }
            .disabled(!hasCustomSettings || model.isCompressing)
        quickEditMenus(ids: ids)

        Divider()

        Button("Copy Path\(plural)") { model.copyPaths(ids) }
        if model.jobs.count > count {
            Button("Select Only These") { model.selection = ids }
            Button("Keep Only These") { model.keepOnly(ids) }
                .disabled(model.isCompressing)
        }

        Divider()

        Button("Remove\(count == 1 ? "" : " \(count) Files")", role: .destructive) { model.remove(ids) }
            .disabled(model.isCompressing)
    }

    /// The settings of the kinds among the rows. Rows of one kind get its
    /// settings right in the menu; mixed kinds get one submenu per kind. A
    /// choice applies to every row of the kind the menu was opened on.
    @ViewBuilder
    private func quickEditMenus(ids: Set<CompactJob.ID>) -> some View {
        let kinds = model.backends(in: ids)
        Group {
            if kinds.count == 1, let backend = kinds.first {
                quickEdits(backend, ids: ids)
            } else {
                ForEach(kinds) { backend in
                    Menu("\(backend.displayName) Settings") {
                        quickEdits(backend, ids: ids)
                    }
                }
            }
        }
        .disabled(model.isCompressing)
    }

    private func quickEdits(_ backend: AnyBackend, ids: Set<CompactJob.ID>) -> some View {
        ForEach(backend.quickEdits) { edit in
            if edit.isSwitch, let option = edit.options.first {
                quickEditToggle(option, isSwitch: true, backend: backend, ids: ids)
            } else {
                Menu(edit.title) {
                    ForEach(edit.options) { option in
                        quickEditToggle(option, isSwitch: false, backend: backend, ids: ids)
                    }
                }
            }
        }
    }

    /// A checkmark shows when every row of the kind already has the value.
    private func quickEditToggle(
        _ option: QuickEdit<BackendSettings>.Option, isSwitch: Bool, backend: AnyBackend, ids: Set<CompactJob.ID>
    ) -> some View {
        Toggle(option.label, isOn: Binding(
            get: { model.isOn(option, for: ids, kind: backend.id) },
            set: { _ in model.apply(option, isSwitch: isSwitch, to: ids, kind: backend.id) }
        ))
    }

    @ViewBuilder
    private var listMenu: some View {
        Button("Add Files…") { model.chooseFiles() }
        Button("Select All") { model.selectAll() }
        Divider()
        Button("Remove Finished") { model.removeFinished() }
            .disabled(!model.jobs.contains(where: \.isDone) || model.isCompressing)
        Button("Clear List", role: .destructive) { model.removeAll() }
            .disabled(model.isCompressing)
    }

    private var header: some View {
        HStack(spacing: JobRow.columnSpacing) {
            columnHeader("Name", .name, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            columnHeader("Info", .info).frame(width: JobRow.summaryWidth, alignment: .trailing)
            columnHeader("Original", .original).frame(width: JobRow.sizeWidth, alignment: .trailing)
            columnHeader("Result", .result).frame(width: JobRow.sizeWidth, alignment: .trailing)
            columnHeader("Saved", .saved).frame(width: JobRow.savedWidth, alignment: .trailing)
            Color.clear.frame(width: JobRow.revealWidth, height: 1)
            groupMenu.frame(width: JobRow.removeWidth)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.leading, 14 + 14 + JobRow.columnSpacing)
        .padding(.trailing, 14 + 16)
        .padding(.vertical, 5)
        .focusEffectDisabled()
    }

    /// Clicking cycles ascending, descending, then back to the order files
    /// were added. The arrow sits on the side away from the column's edge.
    private func columnHeader(_ title: String, _ column: JobColumn, alignment: HorizontalAlignment = .trailing) -> some View {
        let direction = model.sort?.column == column ? model.sort?.ascending : nil
        return Button {
            model.sort(by: column)
        } label: {
            HStack(spacing: 3) {
                if alignment == .trailing { arrow(direction) }
                Text(title)
                    .foregroundStyle(direction == nil ? .secondary : .primary)
                if alignment == .leading { arrow(direction) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help("Sort by \(title)")
        .accessibilityLabel("Sort by \(title)")
        .accessibilityValue(direction.map { $0 ? "Ascending" : "Descending" } ?? "Not sorted")
    }

    @ViewBuilder
    private func arrow(_ ascending: Bool?) -> some View {
        if let ascending {
            Image(systemName: ascending ? "chevron.up" : "chevron.down")
                .font(.system(size: 8, weight: .bold))
        }
    }

    private var groupMenu: some View {
        Menu {
            Picker("Group By", selection: $model.grouping) {
                ForEach(JobGrouping.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            if model.grouping != .none {
                Divider()
                Button("Collapse All Groups") { withAnimation { model.setAllGroups(collapsed: true) } }
                Button("Expand All Groups") { withAnimation { model.setAllGroups(collapsed: false) } }
            }
        } label: {
            Image(systemName: "rectangle.3.group")
                .foregroundStyle(model.grouping == .none ? Color.secondary : Color.accentColor)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .focusEffectDisabled()
        .fixedSize()
        .help("Group by \(model.grouping == .none ? "name, format, date or size" : model.grouping.label.lowercased())")
        .accessibilityLabel("Group by")
        .accessibilityValue(model.grouping.label)
    }
}
