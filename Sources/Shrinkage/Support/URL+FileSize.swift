import Foundation

extension URL {
    /// Bytes on disk. A folder, such as a Keynote package, counts everything
    /// inside it.
    func fileSize() throws -> Int64 {
        let fileManager = FileManager.default
        let attributes = try fileManager.attributesOfItem(atPath: path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            return (attributes[.size] as? NSNumber)?.int64Value ?? 0
        }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        guard let items = fileManager.enumerator(at: self, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in items {
            let values = try item.resourceValues(forKeys: keys)
            if values.isRegularFile == true { total += Int64(values.fileSize ?? 0) }
        }
        return total
    }

    /// Scratch space for sample renders; each backend gets its own subfolder.
    static func scratchDirectory(named name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "Shrinkage", directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
