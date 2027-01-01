import SwiftUI

/// Two cards side by side: one tab per file kind with that kind's settings,
/// and where results go. They fold together, down to their headers.
struct SettingsPanel: View {
    @Bindable var model: ShrinkageModel
    /// Whether the cards show their settings, remembered between launches.
    @AppStorage("settingsExpanded") private var isExpanded = true
    @State private var isRootTargeted = false

    /// Which rows the settings card edits.
    private enum Scope: String, CaseIterable, Identifiable {
        case selected, defaults
        var id: String { rawValue }
    }

    var body: some View {
        SettingsPanelLayout {
            // Settings are locked during a run; folding is not.
            SettingsCard(isExpanded: isExpanded, isLocked: model.isCompressing) {
                kindMenu
                    .disabled(model.isCompressing)
            } content: {
                scopeRow
                    .frame(height: 24)
                // Every kind's settings are laid out on top of each other and
                // only the shown one is visible, so the card is always as tall
                // as the tallest kind and never resizes when the kind changes.
                let activeID = model.activeBackend.id
                ZStack(alignment: .top) {
                    ForEach(model.registry.backends) { backend in
                        let isShown = backend.id == activeID
                        VStack(alignment: .leading, spacing: 14) {
                            backend.settingsView($model.editedSettings)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .opacity(isShown ? 1 : 0)
                        .allowsHitTesting(isShown)
                        .accessibilityHidden(!isShown)
                    }
                }
            }
            .focusEffectDisabled()

            SettingsCard(isExpanded: isExpanded, isLocked: model.isCompressing) {
                outputHeader
                    .focusEffectDisabled()
            } content: {
                SettingField(
                    title: "Folder name",
                    symbol: "folder.badge.plus",
                    info: "Name of the folder results go into. Leave it empty to save each result in the same folder, with \"\(OutputSettings.besideSuffix)\" added to its name. A file already there is never replaced."
                ) {
                    TextField("None", text: $model.output.outputFolderName)
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .accessibilityLabel("Output folder name")
                }
                .help("Created inside each file's own folder, or inside the location below. Empty saves results without a folder.")

                SettingField(
                    title: "Subfolder per type",
                    symbol: "folder.badge.gearshape",
                    inline: true,
                    info: "One subfolder per file type, like pdf/ and jpg/."
                ) {
                    Toggle("Subfolder per type", isOn: $model.output.groupsByType)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .focusEffectDisabled()
                }
                // Type folders sort inside the output folder, so they need one.
                .disabled(model.output.writesWithoutSubfolder)
                .help(typeFolderHelp)

                SettingField(title: "Location", symbol: "folder", info: locationInfo) {
                    locationRow
                        .focusEffectDisabled()
                }
            }
        }
    }

    private struct Tab: Hashable, Identifiable {
        let id: String
        let name: String
        let symbol: String
    }

    private var tabs: [Tab] {
        model.registry.backends.map { Tab(id: $0.id, name: $0.displayName, symbol: $0.symbol) }
    }

    private var tab: Binding<Tab> {
        Binding(
            get: {
                let active = model.activeBackend
                return Tab(id: active.id, name: active.displayName, symbol: active.symbol)
            },
            set: {
                model.showSettings(for: $0.id)
                // Picking a kind while folded is asking to see its settings.
                if !isExpanded {
                    withAnimation(Fold.animation) { isExpanded = true }
                }
            }
        )
    }

    /// Folds both cards. At the right edge, like the log's arrow below it.
    private var outputHeader: some View {
        Button {
            withAnimation(Fold.animation) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 0) {
                // As wide as the arrow, so the title stays centered.
                Color.clear.frame(width: 20, height: 1)
                CardTitle(title: "Output", symbol: "tray.and.arrow.down")
                FoldChevron(isExpanded: isExpanded)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityLabel(isExpanded ? "Hide settings" : "Show settings")
        .help(isExpanded ? "Hide the settings to make room for the files" : "Show the settings")
    }

    /// The card header: one segment per file kind, the shown one highlighted.
    private var kindMenu: some View {
        SegmentedChoice(
            selection: tab,
            options: tabs,
            label: \.name,
            symbol: \.symbol,
            accessibilityLabel: "File kind"
        )
        .accessibilityAddTraits(.isHeader)
        .help("Settings for one kind of file. Pick another kind to edit its settings.")
    }

    private var scope: Binding<Scope> {
        Binding(
            get: { model.editsSelection ? .selected : .defaults },
            set: { model.editsSelection = $0 == .selected }
        )
    }

    /// Says whether edits go to the selected rows or to every file of this
    /// kind, and offers the switch when both are possible.
    @ViewBuilder
    private var scopeRow: some View {
        let editable = model.editableJobs
        let customized = model.customizedJobCount
        HStack(spacing: 8) {
            if !editable.isEmpty {
                SegmentedChoice(
                    selection: scope,
                    options: Scope.allCases,
                    label: { $0 == .selected ? selectedLabel(count: editable.count) : "Defaults" },
                    accessibilityLabel: "Settings apply to"
                )
                .frame(width: 200)
            }
            Text(scopeDescription(editable: editable.count, customized: customized))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if model.isEditingSelection, editable.contains(where: \.hasCustomSettings) {
                Button("Use Defaults") {
                    model.useDefaultSettings(Set(editable.map(\.id)))
                }
                .controlSize(.small)
                .focusEffectDisabled()
                .hoverTint()
                .help("Drop these files' own settings and follow the defaults again")
            }
        }
    }

    private func selectedLabel(count: Int) -> String {
        count == 1 ? "This file" : "\(count) selected"
    }

    private func scopeDescription(editable: Int, customized: Int) -> String {
        if model.isEditingSelection {
            return editable == 1
                ? "Changes apply to the selected file only."
                : "Changes apply to the \(editable) selected files only."
        }
        let name = model.activeBackend.displayName
        // "PDF" stays as it is; "Image" and the rest read better in lowercase.
        let kind = name == name.uppercased() ? name : name.lowercased()
        let base = "Applies to every \(kind) file without its own settings."
        guard customized > 0 else { return base }
        return base + " \(customized) keep\(customized == 1 ? "s" : "") their own."
    }

    private var locationRow: some View {
        HStack(spacing: 8) {
            Button(rootTitle, systemImage: model.output.rootFolder == nil ? "folder" : "folder.fill") {
                model.chooseRootFolder()
            }
            .focusEffectDisabled()
            .hoverTint()
            .accessibilityLabel("Choose location")
            .help("Where results are written. None writes beside each original. Drop a folder here to set it.")

            if model.output.rootFolder != nil {
                Button {
                    model.output.rootFolder = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .focusEffectDisabled()
                .accessibilityLabel("Write beside each original again")
                .help("Write beside each original again")
            }
        }
        .padding(4)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .opacity(isRootTargeted ? 1 : 0)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let folder = urls.first(where: Self.isDirectory) else { return false }
            model.output.rootFolder = folder
            return true
        } isTargeted: { isRootTargeted = $0 }
    }

    private var typeFolderHelp: String {
        guard let folder = model.output.sanitizedFolderName else {
            return "Needs a folder name to sort results into."
        }
        return "Sorts results into \(folder)/pdf/, \(folder)/jpg/ and so on."
    }

    /// Where results go, for the info popover.
    private var locationInfo: String {
        model.output.rootFolder == nil
            ? "None puts results beside each original. Pick a folder to collect them in one place."
            : "All results go into this folder."
    }

    private var rootTitle: String {
        model.output.rootFolder?.lastPathComponent ?? "None"
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}

/// The file kind card and the Output card side by side at the same height.
struct SettingsPanelLayout: Layout {
    var spacing: CGFloat = 12
    /// Only a name and a location live in the Output card, so it takes less
    /// room: this much, or what its rows need if that is more.
    var outputWidth: CGFloat = 220

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (size, widths) = arrange(width: bounds.width, subviews)
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: size.height))
            x += width + spacing
        }
    }

    private func arrange(width: CGFloat?, _ subviews: Subviews) -> (size: CGSize, widths: [CGFloat]) {
        guard subviews.count == 2 else { return (.zero, []) }
        let kind = subviews[0]
        let output = subviews[1].sizeThatFits(ProposedViewSize(width: outputWidth, height: nil))
        let right = max(outputWidth, output.width)
        let left = max(0, width.map { $0 - spacing - right } ?? kind.sizeThatFits(.unspecified).width)
        let height = max(output.height, kind.sizeThatFits(ProposedViewSize(width: left, height: nil)).height)
        return (CGSize(width: left + spacing + right, height: height), [left, right])
    }
}
