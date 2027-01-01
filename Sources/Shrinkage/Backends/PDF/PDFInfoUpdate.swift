import Foundation

/// Gives a written PDF a new document information dictionary by appending
/// an incremental update, the way editors save changes: nothing already in
/// the file is touched. Ghostscript always names itself as the producer and
/// ignores any other, so this is how the source's producer is kept.
enum PDFInfoUpdate {
    enum Failure: Error {
        /// The end of the file does not look like a PDF trailer.
        case unreadableTrailer
        /// Encrypted files need their strings encrypted too; left alone.
        case encrypted
    }

    /// `entries` are complete PDF values keyed by name without the slash,
    /// such as `["Producer": "<FEFF0041>"]`.
    static func append(_ entries: [(key: String, value: String)], to url: URL) throws {
        let data = try Data(contentsOf: url)
        let update = try self.update(for: data, entries: entries)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: update)
    }

    /// The bytes to append to `data`.
    static func update(for data: Data, entries: [(key: String, value: String)]) throws -> Data {
        let text = String(decoding: data.suffix(1024), as: Unicode.ASCII.self)
        guard let marker = text.range(of: "startxref", options: .backwards),
              let previous = Int(text[marker.upperBound...].split(whereSeparator: \.isWhitespace).first ?? ""),
              previous > 0, previous < data.count else {
            throw Failure.unreadableTrailer
        }

        // The last section: a classic table and its trailer, or a stream.
        let section = String(decoding: data[previous...], as: Unicode.ASCII.self)
        let isTable = section.hasPrefix("xref")
        let dictionary: Substring
        if isTable {
            guard let trailer = section.range(of: "trailer") else { throw Failure.unreadableTrailer }
            dictionary = section[trailer.upperBound...]
        } else {
            guard let stream = section.range(of: "stream") else { throw Failure.unreadableTrailer }
            dictionary = section[..<stream.lowerBound]
        }
        if dictionary.contains("/Encrypt") { throw Failure.encrypted }
        guard let size = Int(value(of: "Size", in: dictionary, pattern: #"\d+"#) ?? ""),
              let root = value(of: "Root", in: dictionary, pattern: #"\d+\s+\d+\s+R"#) else {
            throw Failure.unreadableTrailer
        }
        let id = value(of: "ID", in: dictionary, pattern: #"\[[^\]]*\]"#)

        let infoNumber = size
        let infoOffset = data.count + 1
        var out = "\n\(infoNumber) 0 obj\n<< "
        out += entries.map { "/\($0.key) \($0.value)" }.joined(separator: " ")
        out += " >>\nendobj\n"
        let sectionOffset = infoOffset + out.utf8.count - 1
        var tail = " /Root \(root) /Info \(infoNumber) 0 R"
        if let id { tail += " /ID \(id)" }
        tail += " /Prev \(previous)"

        var bytes = Data(out.utf8)
        if isTable {
            bytes.append(Data((
                "xref\n\(infoNumber) 1\n" + String(format: "%010d 00000 n \n", infoOffset)
                + "trailer\n<< /Size \(size + 1)\(tail) >>\nstartxref\n\(sectionOffset)\n%%EOF\n"
            ).utf8))
        } else {
            // A cross-reference stream listing the new dictionary and itself:
            // type 1, a four-byte offset and a two-byte generation each.
            var entries = Data()
            for offset in [infoOffset, sectionOffset] {
                entries.append(1)
                entries.append(contentsOf: withUnsafeBytes(of: UInt32(offset).bigEndian, Array.init))
                entries.append(contentsOf: [0, 0])
            }
            bytes.append(Data((
                "\(infoNumber + 1) 0 obj\n<< /Type /XRef /Size \(size + 2) /Index [\(infoNumber) 2] /W [1 4 2]"
                + "\(tail) /Length \(entries.count) >>\nstream\n"
            ).utf8))
            bytes.append(entries)
            bytes.append(Data("\nendstream\nendobj\nstartxref\n\(sectionOffset)\n%%EOF\n".utf8))
        }
        return bytes
    }

    /// The value after `/key` in a dictionary, when it matches `pattern`.
    private static func value(of key: String, in dictionary: Substring, pattern: String) -> String? {
        let regex = try? NSRegularExpression(pattern: "/\(key)\\s*(\(pattern))")
        let string = String(dictionary)
        guard let match = regex?.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)),
              let range = Range(match.range(at: 1), in: string) else { return nil }
        return String(string[range])
    }
}
