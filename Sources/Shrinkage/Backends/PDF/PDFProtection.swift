import Foundation

enum PDFProtectionError: LocalizedError, Sendable, Equatable {
    case needsPassword
    case signed
    case unreadableRestrictions

    var errorDescription: String? {
        switch self {
        case .needsPassword:
            "Needs a password to open. Remove the password in Preview first."
        case .signed:
            "Is digitally signed. Shrinking would break the signature."
        case .unreadableRestrictions:
            "Has an owner password whose restrictions can't be read. Remove it in Preview first."
        }
    }
}

/// Restrictions such as no printing or no copying, set with an owner
/// password. Ghostscript reads such a PDF without asking but writes the
/// result unprotected, so the same flags are written back under a fresh
/// owner password. Nobody knows that password; the result opens without one.
struct PDFRestrictions: Equatable, Sendable {
    /// The permission flags as the PDF `/P` entry holds them, for revision 3.
    let permissions: Int32
    let ownerPassword: String

    /// Bits 3 print, 4 modify, 5 copy, 6 comment, 9 fill forms,
    /// 10 accessibility, 11 assemble and 12 print at full quality.
    static let meaningful: UInt32 = 0xF3C
    /// Bits 7, 8 and 13 to 32 are always set in revision 3; 1 and 2 never.
    static let required: UInt32 = 0xFFFF_F0C0

    /// `permissions` is the source's `/P` entry, written by security handler
    /// `revision`. Nil when it restricts nothing, so there is nothing to keep.
    init?(permissions: Int32, revision: Int, ownerPassword: String = Self.randomPassword()) {
        var bits = UInt32(bitPattern: permissions)
        if revision < 3 {
            // Revision 2 has only bits 3 to 6; each also covers the later
            // bit that revision 3 split off from it.
            bits &= 0x3C
            if bits & 1 << 5 != 0 { bits |= 1 << 8 }
            if bits & 1 << 4 != 0 { bits |= 1 << 9 }
            if bits & 1 << 3 != 0 { bits |= 1 << 10 }
            if bits & 1 << 2 != 0 { bits |= 1 << 11 }
        }
        bits &= Self.meaningful
        guard bits != Self.meaningful else { return nil }
        self.permissions = Int32(bitPattern: Self.required | bits)
        self.ownerPassword = ownerPassword
    }

    /// 32 hex digits. Longer owner passwords are cut to 32 bytes anyway.
    static func randomPassword() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }
}

enum PDFProtection {
    /// A signature's dictionary records which bytes it covers in a
    /// `/ByteRange` entry, and any rewrite moves those bytes. Names stay
    /// readable in an encrypted file, and signers keep this dictionary out of
    /// compressed object streams, since they patch it in place.
    static func isSigned(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            find(Array("/ByteRange".utf8), in: bytes, backwards: false) != nil
        }
    }

    /// The `/P` and `/R` entries of the encryption dictionary, read from the
    /// file itself. PDFKit only offers its own reading of them, which does
    /// not map back: it reports commenting as permission to change the
    /// document. The dictionary is never inside a compressed object stream,
    /// and its numbers are not encrypted.
    static func permissions(in data: Data) -> (permissions: Int32, revision: Int)? {
        data.withUnsafeBytes { bytes -> (permissions: Int32, revision: Int)? in
            // The newest trailer comes last.
            guard let key = find(Array("/Encrypt".utf8), in: bytes, backwards: true) else { return nil }
            var scanner = Scanner(bytes: bytes, at: key + "/Encrypt".utf8.count)
            scanner.skipSpace()
            if !scanner.at("<<") {
                guard let number = scanner.integer(), let generation = scanner.integer() else { return nil }
                let header = Array("\(number) \(generation) obj".utf8)
                var end = bytes.count
                var found: Int?
                // The last definition wins; skip matches that are the tail of a longer number.
                while let start = find(header, in: UnsafeRawBufferPointer(rebasing: bytes[..<end]), backwards: true) {
                    if start == 0 || !(48...57).contains(bytes[start - 1]) {
                        found = start
                        break
                    }
                    end = start
                }
                guard let found else { return nil }
                scanner = Scanner(bytes: bytes, at: found + header.count)
                scanner.skipSpace()
                guard scanner.at("<<") else { return nil }
            }
            let entries = scanner.dictionaryIntegers(["P", "R"])
            guard let permissions = entries["P"], let revision = entries["R"],
                  let value = Int32(exactly: permissions)
            else { return nil }
            return (value, revision)
        }
    }

    /// The first or last start of `needle` in `bytes`.
    private static func find(_ needle: [UInt8], in bytes: UnsafeRawBufferPointer, backwards: Bool) -> Int? {
        guard let base = bytes.baseAddress, bytes.count >= needle.count else { return nil }
        if !backwards {
            return memmem(base, bytes.count, needle, needle.count).map { base.distance(to: UnsafeRawPointer($0)) }
        }
        var index = bytes.count - needle.count
        while index >= 0 {
            if bytes[index] == needle[0], memcmp(base + index, needle, needle.count) == 0 { return index }
            index -= 1
        }
        return nil
    }

    /// Just enough of the PDF syntax to read integers from one dictionary.
    private struct Scanner {
        let bytes: UnsafeRawBufferPointer
        var index: Int

        init(bytes: UnsafeRawBufferPointer, at index: Int) {
            self.bytes = bytes
            self.index = index
        }

        func at(_ token: String) -> Bool {
            let token = Array(token.utf8)
            guard index + token.count <= bytes.count else { return false }
            return token.indices.allSatisfy { bytes[index + $0] == token[$0] }
        }

        static func isSpace(_ byte: UInt8) -> Bool {
            [0, 9, 10, 12, 13, 32].contains(byte)
        }

        static func isDelimiter(_ byte: UInt8) -> Bool {
            isSpace(byte) || Array("()<>[]{}/%".utf8).contains(byte)
        }

        mutating func skipSpace() {
            while index < bytes.count {
                if bytes[index] == UInt8(ascii: "%") {
                    while index < bytes.count, bytes[index] != 10, bytes[index] != 13 { index += 1 }
                } else if Self.isSpace(bytes[index]) {
                    index += 1
                } else {
                    return
                }
            }
        }

        mutating func integer() -> Int? {
            skipSpace()
            var text = ""
            while index < bytes.count, !Self.isDelimiter(bytes[index]) {
                text.append(Character(UnicodeScalar(bytes[index])))
                index += 1
            }
            return Int(text)
        }

        /// Integer values of `keys` directly inside the dictionary that
        /// starts here. Strings are skipped, since their bytes can be anything.
        mutating func dictionaryIntegers(_ keys: Set<String>) -> [String: Int] {
            var found: [String: Int] = [:]
            var depth = 0
            while index < bytes.count {
                if at("<<") {
                    depth += 1
                    index += 2
                } else if at(">>") {
                    depth -= 1
                    index += 2
                    if depth == 0 { break }
                } else if bytes[index] == UInt8(ascii: "(") {
                    skipLiteralString()
                } else if bytes[index] == UInt8(ascii: "<") {
                    while index < bytes.count, bytes[index] != UInt8(ascii: ">") { index += 1 }
                    index += 1
                } else if bytes[index] == UInt8(ascii: "/") {
                    index += 1
                    var name = ""
                    while index < bytes.count, !Self.isDelimiter(bytes[index]) {
                        name.append(Character(UnicodeScalar(bytes[index])))
                        index += 1
                    }
                    if depth == 1, keys.contains(name) {
                        let start = index
                        if let value = integer() { found[name] = value } else { index = start }
                    }
                } else {
                    index += 1
                }
            }
            return found
        }

        /// Skips `( ... )`, which may nest and may escape a parenthesis.
        private mutating func skipLiteralString() {
            var depth = 0
            while index < bytes.count {
                switch bytes[index] {
                case UInt8(ascii: "\\"): index += 1
                case UInt8(ascii: "("): depth += 1
                case UInt8(ascii: ")"): depth -= 1
                default: break
                }
                index += 1
                if depth == 0 { return }
            }
        }
    }
}
