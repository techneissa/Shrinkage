import Foundation

extension URL {
    /// Two paths that name the same file on a Mac volume share this key. APFS
    /// and HFS+ ignore case and Unicode normalization by default, so
    /// "Photo.JPG" and "photo.jpg" collide. On a case-sensitive volume the
    /// worst case is an unneeded " 2".
    var collisionKey: String {
        standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Appends " 2", " 3", … to the file name until its `collisionKey` is not
    /// in `taken`. Without this, two same-named sources aimed at one root
    /// folder would silently overwrite each other.
    func uniquified(avoiding taken: Set<String>) -> URL {
        guard taken.contains(collisionKey) else { return self }

        let ext = pathExtension
        let stem = deletingPathExtension().lastPathComponent
        let directory = deletingLastPathComponent()
        var index = 2

        while true {
            let name = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            let candidate = directory.appending(path: name)
            if !taken.contains(candidate.collisionKey) { return candidate }
            index += 1
        }
    }
}
