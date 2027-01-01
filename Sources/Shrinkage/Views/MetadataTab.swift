import SwiftUI

/// Settings › Metadata: whether results keep the original's metadata and
/// file dates, for every kind at once or kind by kind. These are the
/// defaults; a file with its own settings keeps its own choice.
struct MetadataTab: View {
    @Bindable var model: ShrinkageModel

    private struct Kind: Identifiable {
        let id: String
        let name: String
        let symbol: String
        let kept: String
        let isOn: Binding<Bool>
    }

    private var kinds: [Kind] {
        [
            Kind(id: ImageBackend.id, name: "Images", symbol: ImageBackend.symbol,
                 kept: "Camera, date, location and captions", isOn: $model.backendSettings.image.keepMetadata),
            Kind(id: VideoBackend.id, name: "Video", symbol: VideoBackend.symbol,
                 kept: "Recording date, location, camera and title", isOn: $model.backendSettings.video.keepMetadata),
            Kind(id: AudioBackend.id, name: "Audio", symbol: AudioBackend.symbol,
                 kept: "Title, artist, album, cover art and chapters", isOn: $model.backendSettings.audio.keepMetadata),
            Kind(id: PDFBackend.id, name: "PDF", symbol: PDFBackend.symbol,
                 kept: "Title, author, producer and dates", isOn: $model.backendSettings.pdf.keepMetadata),
        ]
    }

    var body: some View {
        SettingsCard(title: "Metadata", symbol: "tag") {
            HStack {
                Text("Keep metadata for every kind")
                    .font(.callout.weight(.medium))
                Spacer(minLength: 12)
                Toggle("Keep metadata for every kind", sources: kinds.map(\.isOn), isOn: \.self)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            .help("Turns every kind below on or off")

            Divider()

            ForEach(kinds) { kind in
                HStack(spacing: 10) {
                    Image(systemName: kind.symbol)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(kind.name)
                            .font(.callout.weight(.medium))
                        Text(kind.kept)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Toggle("Keep \(kind.name) metadata", isOn: kind.isOn)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                }
                .accessibilityElement(children: .combine)
            }

            Text("Results also take the original's created and modified dates. Office, iWork and EPUB documents always keep theirs. A file with its own settings keeps its own choice.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 440)
        .focusEffectDisabled()
    }
}
