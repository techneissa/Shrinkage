import Foundation
import os

/// Finds documents that must not be rebuilt: those locked with a password,
/// signed, or under DRM. Their images are encrypted, so nothing would
/// shrink, and a rebuild would break a signature. The checks read entry
/// names and at most two small entries, never the whole archive.
enum DocumentProtection {
    /// Font obfuscation, which EPUB allows without DRM. The fonts stay as
    /// they are, so these entries are harmless.
    static let fontObfuscation: Set<String> = [
        "http://www.idpf.org/2008/embedding",
        "http://ns.adobe.com/pdf/enc#RC",
    ]

    /// Throws the reason `file` cannot be shrunk, or `unreadable` when it
    /// is not a document archive at all. Returns the entry names.
    @discardableResult
    static func check(_ file: URL) async throws -> [String] {
        let isFolder = DocumentBackend.isFolder(file)
        if !isFolder {
            try checkCompoundFile(file)
        }
        let names = try await entryNames(of: file, isFolder: isFolder)
        try await check(names: names) { name in
            try await entry(name, of: file, isFolder: isFolder)
        }
        return names
    }

    /// The checks on names alone, then on the one or two small entries
    /// that say more. `read` returns an entry's text.
    static func check(names: [String], read: (String) async throws -> String) async throws {
        let set = Set(names)
        // iWork writes a password verifier, and often a hint, at the top.
        if names.contains(where: { [".iwpv2", ".iwph"].contains(($0 as NSString).lastPathComponent) }) {
            throw DocumentError.needsPassword
        }
        // Office Open XML keeps signatures in their own part, ODF in one entry.
        if names.contains(where: { $0.hasPrefix("_xmlsignatures/") }) || set.contains("META-INF/documentsignatures.xml") {
            throw DocumentError.signed
        }
        // Adobe's EPUB DRM leaves a rights file; Apple's a `sinf.xml`.
        if set.contains("META-INF/rights.xml") || set.contains("META-INF/sinf.xml") {
            throw DocumentError.copyProtected
        }
        if set.contains("META-INF/manifest.xml"), try await read("META-INF/manifest.xml").contains("encryption-data") {
            throw DocumentError.needsPassword
        }
        if set.contains("META-INF/encryption.xml") {
            let algorithms = encryptionAlgorithms(in: try await read("META-INF/encryption.xml"))
            if !algorithms.isSubset(of: fontObfuscation) { throw DocumentError.copyProtected }
        }
    }

    /// The `Algorithm` of every `EncryptionMethod` in an EPUB `encryption.xml`.
    static func encryptionAlgorithms(in xml: String) -> Set<String> {
        let pattern = /EncryptionMethod[^>]*?Algorithm\s*=\s*["']([^"']*)["']/
        return Set(xml.matches(of: pattern).map { String($0.output.1) })
    }

    // MARK: - Office files with a password

    /// A password-protected Office Open XML file is not a zip but a
    /// compound file, as the old binary formats were, holding an
    /// `EncryptedPackage` stream. Directory names are UTF-16.
    private static func checkCompoundFile(_ file: URL) throws {
        let handle = try FileHandle(forReadingFrom: file)
        let magic = try handle.read(upToCount: 8)
        try handle.close()
        guard magic == Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) else { return }
        let marker = Array("EncryptedPackage".utf16).flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        let data = try Data(contentsOf: file, options: .alwaysMapped)
        let encrypted = data.withUnsafeBytes { bytes in
            bytes.baseAddress.map { memmem($0, bytes.count, marker, marker.count) != nil } ?? false
        }
        throw encrypted ? DocumentError.needsPassword : DocumentError.legacyOffice
    }

    // MARK: - Reading

    /// Paths relative to the root: listed for a package folder, read from
    /// an archive's index otherwise.
    static func entryNames(of file: URL, isFolder: Bool) async throws -> [String] {
        if isFolder {
            let root = file.standardizedFileURL.path + "/"
            let files = FileManager.default.enumerator(at: file, includingPropertiesForKeys: [.isRegularFileKey])
            var names: [String] = []
            while let url = files?.nextObject() as? URL {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                let path = url.standardizedFileURL.path
                names.append(path.hasPrefix(root) ? String(path.dropFirst(root.count)) : url.lastPathComponent)
            }
            return names
        }
        let names = OSAllocatedUnfairLock(initialState: [String]())
        do {
            try await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/zipinfo"))
                .run(arguments: ["-1", file.path]) { line in
                    names.withLock { $0.append(line) }
                }
        } catch is SubprocessError {
            throw DocumentError.unreadable
        }
        return names.withLock { $0 }
    }

    /// The text of one entry. `unzip` reads the name as a pattern, which
    /// the fixed names asked for here never are.
    private static func entry(_ name: String, of file: URL, isFolder: Bool) async throws -> String {
        if isFolder {
            return try String(decoding: Data(contentsOf: file.appending(path: name)), as: UTF8.self)
        }
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        do {
            try await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/unzip"))
                .run(arguments: ["-p", file.path, name]) { line in
                    lines.withLock { $0.append(line) }
                }
        } catch is SubprocessError {
            throw DocumentError.unreadable
        }
        return lines.withLock { $0 }.joined(separator: "\n")
    }
}
