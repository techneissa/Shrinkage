import Foundation
import UniformTypeIdentifiers

/// The words a row shows when its result will be in another format than
/// the original, such as "MP3 → M4A". Results keep their format wherever
/// the Mac can write it; this marks the files where it cannot.
enum FormatChange {
    /// Nil when the result keeps the format. Two spellings of one format,
    /// such as .jpg and .jpeg, are the same format.
    static func token(from file: URL, to outputExtension: String) -> String? {
        let source = file.pathExtension
        guard !source.isEmpty, source.lowercased() != outputExtension.lowercased() else { return nil }
        if let from = UTType(filenameExtension: source), let to = UTType(filenameExtension: outputExtension), from == to {
            return nil
        }
        return "\(source.uppercased()) → \(outputExtension.uppercased())"
    }
}
