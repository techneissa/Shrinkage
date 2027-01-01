import SwiftUI

/// Inline strip for an update found by the daily check and its
/// installation. Checks started by hand answer in Settings › About.
/// Nothing here is modal.
struct UpdateBanner: View {
    @Bindable var updates: UpdateController

    var body: some View {
        if updates.showsInBanner {
            strip
        }
    }

    @ViewBuilder
    private var strip: some View {
        switch updates.state {
        case .idle:
            EmptyView()
        case .checking:
            row(icon: "arrow.triangle.2.circlepath", tint: .secondary) {
                Text("Checking for updates…")
                ProgressView().controlSize(.small)
            }
        case .upToDate:
            row(icon: "checkmark.circle", tint: .green) {
                Text("Shrinkage is up to date.")
                Spacer()
                dismissButton
            }
        case .available(let release):
            row(icon: "arrow.down.circle.fill", tint: .accentColor) {
                Text("Shrinkage \(release.version?.description ?? release.tagName) is available.")
                Spacer()
                Button("Release Notes") { updates.openReleasePage() }
                    .buttonStyle(.borderless)
                    .focusEffectDisabled()
                Button("Skip This Version") { updates.skipAvailableVersion() }
                    .buttonStyle(.borderless)
                    .focusEffectDisabled()
                Button("Install and Relaunch") { updates.install() }
                    .focusEffectDisabled()
                    .themedProminentButton()
                    .controlSize(.small)
            }
        case .downloading:
            row(icon: "arrow.down.circle", tint: .accentColor) {
                Text("Downloading update…")
                ProgressView(updates.downloadProgress)
                    .progressViewStyle(.linear)
                    .labelsHidden()
                    .frame(maxWidth: 200)
                Spacer()
                Button("Cancel") { updates.cancelDownload() }
                    .buttonStyle(.borderless)
                    .focusEffectDisabled()
            }
        case .installing:
            row(icon: "arrow.down.circle", tint: .accentColor) {
                Text("Installing… Shrinkage will relaunch.")
                ProgressView().controlSize(.small)
            }
        case .failed(let message):
            row(icon: "exclamationmark.triangle.fill", tint: .orange) {
                Text(message).textSelection(.enabled)
                Spacer()
                Button("Open Releases") { NSWorkspace.shared.open(AppLinks.releases) }
                    .buttonStyle(.borderless)
                    .focusEffectDisabled()
                Button("Retry") { updates.retry() }
                    .buttonStyle(.borderless)
                    .focusEffectDisabled()
                dismissButton
            }
        }
    }

    private var dismissButton: some View {
        Button("Dismiss", systemImage: "xmark") { updates.dismiss() }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .focusEffectDisabled()
            .accessibilityLabel("Dismiss update message")
    }

    private func row<Content: View>(
        icon: String,
        tint: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            content()
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        .focusEffectDisabled()
        .accessibilityElement(children: .contain)
    }
}
