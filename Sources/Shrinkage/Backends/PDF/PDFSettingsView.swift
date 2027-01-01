import SwiftUI

struct PDFSettingsView: View {
    @Binding var settings: PDFSettings

    var body: some View {
        TargetSizeField(
            bytes: $settings.targetSize,
            presets: PDFSettings.targetPresets,
            method: "Lowers Resolution until it fits."
        )

        SettingField(
            title: "Resolution",
            symbol: "dot.squareshape.split.2x2",
            info: "Detail kept in images and scans. Text stays sharp. 150 DPI suits screens, 300 DPI printing."
        ) {
            HStack(spacing: 8) {
                Slider(
                    value: dpi,
                    in: Double(PDFSettings.dpiRange.lowerBound)...Double(PDFSettings.dpiRange.upperBound),
                    step: 1
                )
                .accessibilityLabel("Resolution")
                .accessibilityValue("\(settings.dpi) DPI")

                Menu {
                    ForEach(PDFSettings.dpiPresets, id: \.self) { preset in
                        Button("\(preset) DPI") { settings.dpi = preset }
                    }
                } label: {
                    // Fixed width so 72, 100 and 300 DPI all take the same room.
                    Text("\(settings.dpi) DPI")
                        .monospacedDigit()
                        .frame(width: 60, alignment: .trailing)
                }
                .frame(width: 96)
                .focusEffectDisabled()
                .accessibilityLabel("Resolution presets")
            }
        }
        .help(resolutionHelp)

        SettingField(
            title: "Color",
            symbol: "paintpalette",
            info: "Grayscale is about half the size of color."
        ) {
            SegmentedChoice(
                selection: $settings.colorMode,
                options: ColorMode.allCases,
                label: \.label,
                accessibilityLabel: "Color"
            )
        }
        .help("Grayscale is about half the size of color.")

        KeepMetadataField(isOn: $settings.keepMetadata, help: "Title, author, the app that made it and when.")
    }

    private var resolutionHelp: String {
        settings.targetSize == TargetSize.off
            ? "Lower is smaller. 150 DPI keeps tickets and barcodes readable; use 200 DPI if a code will not scan."
            : "The highest resolution to try. Target size lowers it as needed."
    }

    private var dpi: Binding<Double> {
        Binding(
            get: { Double(settings.dpi) },
            set: { settings.dpi = Int($0.rounded()) }
        )
    }
}
