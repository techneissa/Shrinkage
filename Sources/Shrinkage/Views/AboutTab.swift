import SwiftUI

/// Settings › About: who made the app, where it lives, and its updates.
struct AboutTab: View {
    @Bindable var updates: UpdateController

    var body: some View {
        VStack(spacing: 16) {
            header
            links
            updatesCard
        }
        .padding(20)
        .frame(width: 440)
        .focusEffectDisabled()
    }

    private var updatesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(title: "Updates", symbol: "arrow.down.circle")
                .frame(height: 22)
            UpdateStatusLine(updates: updates)
            Divider()
            HStack(alignment: .top, spacing: 12) {
                Toggle("Check automatically", isOn: $updates.checkAutomatically)
                    .toggleStyle(.checkbox)
                    .focusEffectDisabled()
                    .frame(height: 22, alignment: .leading)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    actionButton
                        .frame(height: 22)
                    LastChecked(date: updates.lastChecked)
                        .frame(height: 14, alignment: .trailing)
                }
            }
        }
        .foldingCard()
        .fixedSize(horizontal: false, vertical: true)
        .transaction { $0.animation = nil }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch updates.state {
        case .available:
            Button {
                updates.install()
            } label: {
                Text("Update").frame(minWidth: 76)
            }
            .focusEffectDisabled()
            .themedProminentButton()
        case .downloading:
            Button {
                updates.cancelDownload()
            } label: {
                Text("Cancel").frame(minWidth: 76)
            }
            .focusEffectDisabled()
        case .idle, .checking, .upToDate, .installing, .failed:
            Button {
                if case .failed = updates.state {
                    updates.retry()
                } else {
                    updates.check(userInitiated: true)
                }
            } label: {
                Text("Check Now").frame(minWidth: 76)
            }
            .focusEffectDisabled()
            .disabled(updates.state == .checking || updates.state == .installing)
        }
    }

    private var header: some View {
        VStack(spacing: 4) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 72, height: 72)
                .accessibilityHidden(true)
            Text("Shrinkage")
                .font(.title2.weight(.semibold))
            Text(AppInfo.versionLine)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text(AppInfo.copyright)
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private var links: some View {
        HStack(spacing: 14) {
            LinkIcon(url: AppLinks.repository, help: "Shrinkage on GitHub") {
                Image("GitHubMark")
                    .resizable()
                    .foregroundStyle(.primary)
                    .frame(width: 22, height: 22)
            }
            LinkIcon(url: AppLinks.kofi, help: "Support on Ko-fi") {
                Image("KoFiMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
            }
        }
    }
}

/// Version and copyright read from the bundle.
enum AppInfo {
    /// "Version 1.1.2".
    static var versionLine: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        return "Version \(version)"
    }

    static var copyright: String {
        Bundle.main.infoDictionary?["NSHumanReadableCopyright"] as? String ?? ""
    }
}

/// A small icon that opens a page in the browser.
private struct LinkIcon<Icon: View>: View {
    let url: URL
    let help: String
    @ViewBuilder let icon: Icon
    @Environment(\.openURL) private var openURL
    @State private var isHovering = false

    var body: some View {
        Button { openURL(url) } label: {
            icon
                .padding(6)
                .background(.quaternary.opacity(isHovering ? 1 : 0), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(.isLink)
    }
}

/// One fixed-height line showing update status so the card never shifts size.
struct UpdateStatusLine: View {
    @Bindable var updates: UpdateController

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            leadingIcon
                .frame(width: 16, height: 16)
            statusContent
                .frame(maxWidth: .infinity, alignment: .leading)
            if showsReleaseNotes {
                Button("Release Notes") {
                    updates.openReleasePage()
                }
                .buttonStyle(.link)
                .font(.caption)
                .focusEffectDisabled()
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private var showsReleaseNotes: Bool {
        switch updates.state {
        case .downloading, .installing: false
        case .idle, .checking, .upToDate, .available, .failed: true
        }
    }

    @ViewBuilder
    private var leadingIcon: some View {
        switch updates.state {
        case .idle:
            icon("checkmark.circle", .secondary)
        case .checking, .installing:
            ProgressView()
                .controlSize(.small)
        case .upToDate:
            icon("checkmark.circle.fill", .green)
        case .available:
            icon("arrow.down.circle.fill", .accentColor)
        case .downloading:
            icon("arrow.down.circle", .accentColor)
        case .failed:
            icon("exclamationmark.triangle.fill", .orange)
        }
    }

    @ViewBuilder
    private var statusContent: some View {
        switch updates.state {
        case .idle:
            Text(updates.lastChecked == nil ? "Not checked yet" : "No new version")
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .checking:
            Text("Checking…")
                .lineLimit(1)
        case .upToDate:
            Text("Up to date")
                .lineLimit(1)
        case .available(let release):
            Text("Version \(release.version?.description ?? release.tagName) available")
                .lineLimit(1)
        case .downloading:
            ProgressView(updates.downloadProgress)
                .progressViewStyle(.linear)
                .labelsHidden()
        case .installing:
            Text("Installing…")
                .lineLimit(1)
        case .failed(let message):
            Text(message)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(message)
        }
    }

    private func icon(_ name: String, _ tint: Color) -> some View {
        Image(systemName: name)
            .foregroundStyle(tint)
            .accessibilityHidden(true)
    }
}

/// "Last checked 5 minutes ago", kept current while the window is open.
private struct LastChecked: View {
    let date: Date?

    var body: some View {
        Group {
            if let date {
                TimelineView(.everyMinute) { _ in
                    Text("Last checked \(date.formatted(.relative(presentation: .named)))")
                }
            } else {
                Text(" ")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}
