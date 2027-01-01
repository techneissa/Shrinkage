import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageFormat: String, CaseIterable, Identifiable, Sendable, Codable {
    case original
    case jpeg
    case heic
    case avif
    case png

    var id: String { rawValue }

    var label: String {
        switch self {
        case .original: "Same"
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        case .avif: "AVIF"
        case .png: "PNG"
        }
    }

    /// AVIF has no built-in `UTType` constant, but the system declares it.
    static let avifType = UTType("public.avif") ?? .heic

    /// Types ImageIO can write and "Same" keeps. Other sources become HEIC
    /// when they are HEIF, PNG when they have transparency, and JPEG otherwise.
    static let writable: [UTType] = [.jpeg, .png, .heic, avifType, .tiff, .gif, .bmp]

    /// The choices offered in the settings, dropping any this Mac cannot encode.
    static let available: [ImageFormat] = {
        let encodable = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        return allCases.filter { format in
            switch format {
            case .original: true
            default: encodable.contains(format.outputType(for: .jpeg).identifier)
            }
        }
    }()

    /// `hasAlpha` is read only when a "Same" source cannot be written back as itself.
    func outputType(for source: UTType, hasAlpha: @autoclosure () -> Bool = false) -> UTType {
        switch self {
        case .original:
            Self.writable.first { source.conforms(to: $0) }
                ?? (source.conforms(to: .heif) ? .heic : hasAlpha() ? .png : .jpeg)
        case .jpeg: .jpeg
        case .heic: .heic
        case .avif: Self.avifType
        case .png: .png
        }
    }
}
