import Foundation

enum ColorMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case color
    case grayscale

    var id: String { rawValue }

    var label: String {
        switch self {
        case .color: "Color"
        case .grayscale: "Grayscale"
        }
    }

    var symbol: String {
        switch self {
        case .color: "paintpalette"
        case .grayscale: "circle.lefthalf.filled"
        }
    }
}
