import Foundation

enum CompactError: LocalizedError, Sendable {
    case noBackend
    case wouldOverwriteOriginal
    case destinationIsFolder
    case outputNotWritable(String)

    var errorDescription: String? {
        switch self {
        case .noBackend: "No backend handles this file type."
        case .wouldOverwriteOriginal: "Output would overwrite the original file."
        case .destinationIsFolder: "A folder with the result's name is in the way."
        case .outputNotWritable(let folder): "Can't write to \(folder). Choose another Location under Output."
        }
    }
}
