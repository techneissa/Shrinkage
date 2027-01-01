import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import Shrinkage

/// Files locked with a password, restricted, signed or under DRM: each one
/// is either shrunk with its protection intact or refused when it is added.
@Suite(.timeLimit(.minutes(1)))
struct ProtectedFilesTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ShrinkageProtected-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: PDF passwords

    /// PDFKit counts the pages of a locked PDF, and Ghostscript turns it
    /// into a blank page without an error, so the lock must be caught first.
    @Test func pdfWithOpenPasswordIsRefused() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = dir.appending(path: "locked.pdf")
        ProtectedFixtures.writePDF(to: pdf, auxiliaryInfo: [
            kCGPDFContextUserPassword: "open sesame",
            kCGPDFContextOwnerPassword: "owner",
        ])
        #expect(PDFDocument(url: pdf)?.isLocked == true)

        await #expect(throws: PDFProtectionError.needsPassword) { try await PDFBackend().summary(of: pdf) }
        #expect(PDFProtectionError.needsPassword.localizedDescription.contains("password"))
        guard Ghostscript.locate() != nil else { return }
        await #expect(throws: PDFProtectionError.needsPassword) {
            try await PDFBackend().compact(pdf, to: dir.appending(path: "out.pdf"), settings: PDFSettings())
        }
    }

    /// Raw `PDFAccessPermissions` bits: 1 and 2 print, 4 change, 8 assemble,
    /// 16 copy, 32 accessibility, 64 comment, 128 fill forms.
    static let restrictionSets: [UInt] = [1 | 32]

    /// An owner password only restricts what readers may do. The result
    /// opens without a password and keeps the same restrictions, at almost
    /// the size of an unprotected result.
    @Test(.enabled(if: Ghostscript.locate() != nil), arguments: restrictionSets)
    func pdfRestrictionsSurvive(_ access: UInt) async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appending(path: "plain.pdf")
        PDFFixtures.writePhotoPDF(to: plain, pages: 3, imageWidth: 600, imageHeight: 800)
        let restricted = dir.appending(path: "restricted.pdf")
        let document = try #require(PDFDocument(url: plain))
        #expect(document.write(to: restricted, withOptions: [
            .ownerPasswordOption: "owner",
            .accessPermissionsOption: access,
        ]))
        let source = try #require(PDFDocument(url: restricted))
        #expect(source.isEncrypted && !source.isLocked)

        let backend = PDFBackend()
        #expect(try await backend.summary(of: restricted) == "3 pages")
        let out = dir.appending(path: "out.pdf")
        try await backend.compact(restricted, to: out, settings: PDFSettings())
        let result = try #require(PDFDocument(url: out))
        #expect(!result.isLocked)
        #expect(result.isEncrypted)
        #expect(result.pageCount == 3)
        #expect(result.accessPermissions.rawValue == source.accessPermissions.rawValue)
        let before = try #require(PDFProtection.permissions(in: Data(contentsOf: restricted)))
        let after = try #require(PDFProtection.permissions(in: Data(contentsOf: out)))
        #expect(after.permissions == before.permissions)
        #expect(after.revision == 3)

        let bare = dir.appending(path: "bare.pdf")
        try await backend.compact(plain, to: bare, settings: PDFSettings())
        #expect(PDFDocument(url: bare)?.isEncrypted == false)
        #expect(try out.fileSize() <= bare.fileSize() + max(bare.fileSize() / 50, 1_024))
    }

    /// AES-256 from Acrobat and similar tools, which PDFKit cannot write.
    @Test(.enabled(if: Ghostscript.locate() != nil && Subprocess.locate("qpdf") != nil))
    func aes256RestrictionsSurvive() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appending(path: "plain.pdf")
        PDFFixtures.writePhotoPDF(to: plain, pages: 2, imageWidth: 400, imageHeight: 500)
        let restricted = dir.appending(path: "restricted.pdf")
        try await #require(Subprocess.locate("qpdf")).run(arguments: [
            "--encrypt", "", "owner", "256", "--print=low", "--extract=n", "--modify=none", "--",
            plain.path, restricted.path,
        ])
        let before = try #require(PDFProtection.permissions(in: Data(contentsOf: restricted)))
        #expect(before.revision == 6)

        let out = dir.appending(path: "out.pdf")
        try await PDFBackend().compact(restricted, to: out, settings: PDFSettings())
        let after = try #require(PDFProtection.permissions(in: Data(contentsOf: out)))
        #expect(after.permissions == before.permissions)
        let source = try #require(PDFDocument(url: restricted))
        let result = try #require(PDFDocument(url: out))
        #expect(!result.isLocked)
        #expect(result.accessPermissions.rawValue == source.accessPermissions.rawValue)
        #expect(!result.allowsCopying && result.allowsPrinting)
    }

    /// The numbers come from the last encryption dictionary, never from
    /// inside its strings.
    @Test func permissionsAreReadFromTheFile() {
        let file = """
        %PDF-1.4
        12 0 obj
        << /Filter /Standard /V 2 /R 3 /Length 128 /O (x\\) /P 1 \\(y) /U <2F50203120>
        /CF << /StdCF << /P 7 >> >> /P -3904 >>
        endobj
        112 0 obj << /P -4 /R 3 >> endobj
        trailer << /Root 1 0 R /Encrypt 12 0 R >>
        %%EOF
        """
        let found = PDFProtection.permissions(in: Data(file.utf8))
        #expect(found?.permissions == -3904)
        #expect(found?.revision == 3)

        let direct = "trailer << /Encrypt << /R 2 /P -60 >> >>"
        #expect(PDFProtection.permissions(in: Data(direct.utf8))?.permissions == -60)
        #expect(PDFProtection.permissions(in: Data("%PDF-1.4\ntrailer << >>".utf8)) == nil)
    }

    // MARK: PDF signatures

    @Test func signedPDFIsRefused() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = dir.appending(path: "signed.pdf")
        try ProtectedFixtures.writeSignaturePDF(to: pdf, signed: true)
        #expect(PDFDocument(url: pdf)?.pageCount == 1)
        await #expect(throws: PDFProtectionError.signed) { try await PDFBackend().summary(of: pdf) }
    }

    // MARK: Office

    @Test func encryptedOfficeFileIsRefused() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let docx = dir.appending(path: "secret.docx")
        try ProtectedFixtures.compoundFile(streams: ["EncryptionInfo", "EncryptedPackage"]).write(to: docx)
        await #expect(throws: DocumentError.needsPassword) { try await DocumentBackend().summary(of: docx) }
        await #expect(throws: DocumentError.needsPassword) {
            try await DocumentBackend().compact(docx, to: dir.appending(path: "out.docx"), settings: DocumentSettings())
        }

        // An old binary file under a new name is a compound file too.
        let xlsx = dir.appending(path: "old.xlsx")
        try ProtectedFixtures.compoundFile(streams: ["Workbook"]).write(to: xlsx)
        await #expect(throws: DocumentError.legacyOffice) { try await DocumentBackend().summary(of: xlsx) }
    }

    @Test func signedOfficeFileIsRefused() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tree = dir.appending(path: "tree", directoryHint: .isDirectory)
        try DocumentFixtures.write([
            "[Content_Types].xml": Data("<Types/>".utf8),
            "word/document.xml": Data("<w:document/>".utf8),
            "_xmlsignatures/origin.sigs": Data(),
            "_xmlsignatures/sig1.xml": Data("<Signature/>".utf8),
        ], to: tree)
        let docx = dir.appending(path: "signed.docx")
        try await DocumentFixtures.zip(tree, to: docx)
        await #expect(throws: DocumentError.signed) { try await DocumentBackend().summary(of: docx) }
    }

    // MARK: OpenDocument

    @Test func openDocumentWithPasswordIsRefused() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let odt = dir.appending(path: "secret.odt")
        try await ProtectedFixtures.writeODT(to: odt, in: dir, manifestEntry: """
        <manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml" manifest:size="120">\
        <manifest:encryption-data manifest:checksum-type="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0#sha256-1k" \
        manifest:checksum="abc="><manifest:algorithm manifest:algorithm-name="http://www.w3.org/2001/04/xmlenc#aes256-cbc" \
        manifest:initialisation-vector="abc="/></manifest:encryption-data></manifest:file-entry>
        """)
        await #expect(throws: DocumentError.needsPassword) { try await DocumentBackend().summary(of: odt) }

        let plain = dir.appending(path: "plain.odt")
        try await ProtectedFixtures.writeODT(to: plain, in: dir, manifestEntry: """
        <manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>
        """)
        #expect(try await DocumentBackend().summary(of: plain) == "1 image")
    }

    @Test func signedOpenDocumentIsRefused() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let odt = dir.appending(path: "signed.odt")
        try await ProtectedFixtures.writeODT(to: odt, in: dir, manifestEntry: "", extra: [
            "META-INF/documentsignatures.xml": Data("<document-signatures/>".utf8),
        ])
        await #expect(throws: DocumentError.signed) { try await DocumentBackend().summary(of: odt) }
    }

    // MARK: EPUB

    @Test func epubWithDRMIsRefused() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let backend = DocumentBackend()

        let fonts = dir.appending(path: "fonts.epub")
        try await ProtectedFixtures.writeEPUB(to: fonts, in: dir, extra: [
            "META-INF/encryption.xml": ProtectedFixtures.encryptionXML([
                "http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC",
            ]),
        ])
        #expect(try await backend.summary(of: fonts) == "1 image")

        let drm = dir.appending(path: "drm.epub")
        try await ProtectedFixtures.writeEPUB(to: drm, in: dir, extra: [
            "META-INF/encryption.xml": ProtectedFixtures.encryptionXML([
                "http://www.idpf.org/2008/embedding", "http://www.w3.org/2001/04/xmlenc#aes128-cbc",
            ]),
        ])
        await #expect(throws: DocumentError.copyProtected) { try await backend.summary(of: drm) }

        let rights = dir.appending(path: "rights.epub")
        try await ProtectedFixtures.writeEPUB(to: rights, in: dir, extra: [
            "META-INF/rights.xml": Data("<rights/>".utf8),
        ])
        await #expect(throws: DocumentError.copyProtected) { try await backend.summary(of: rights) }
    }

    // MARK: iWork

    @Test func iWorkWithPasswordIsRefused() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let backend = DocumentBackend()

        let package = dir.appending(path: "Locked.key", directoryHint: .isDirectory)
        try DocumentFixtures.write([
            "Index.zip": Data([1, 2, 3]),
            ".iwpv2": Data([4, 5, 6]),
            ".iwph": Data("hint".utf8),
        ], to: package)
        await #expect(throws: DocumentError.needsPassword) { try await backend.summary(of: package) }

        let tree = dir.appending(path: "tree", directoryHint: .isDirectory)
        try DocumentFixtures.write([
            "Index/Document.iwa": Data([1, 2, 3]),
            ".iwpv2": Data([4, 5, 6]),
        ], to: tree)
        let file = dir.appending(path: "Locked.pages")
        try await DocumentFixtures.zip(tree, to: file)
        await #expect(throws: DocumentError.needsPassword) { try await backend.summary(of: file) }
    }
}

enum ProtectedFixtures {
    /// One page of text, written by Core Graphics with the given
    /// password and permission options.
    static func writePDF(to url: URL, auxiliaryInfo: [CFString: Any]) {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(url as CFURL, mediaBox: &box, auxiliaryInfo as CFDictionary)!
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 72, y: 72, width: 300, height: 200))
        context.endPDFPage()
        context.closePDF()
    }

    /// A one-page PDF with a signature field, written by hand so the offsets
    /// in the cross-reference table are right. `signed` fills the field with
    /// a signature dictionary; its bytes are not a real signature.
    static func writeSignaturePDF(to url: URL, signed: Bool) throws {
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] /SigFlags 3 >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [4 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /FT /Sig /T (Signature1) /Rect [0 0 0 0] /F 132 /P 3 0 R"
                + (signed ? " /V 5 0 R >>" : " >>"),
        ]
        if signed {
            let contents = String(repeating: "0", count: 512)
            objects.append(
                "<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /adbe.pkcs7.detached "
                    + "/ByteRange [0 100 700 100] /Contents <\(contents)> /M (D:20260101000000Z) >>"
            )
        }
        var pdf = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets {
            pdf += String(format: "%010d 00000 n \n", offset)
        }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        try Data(pdf.utf8).write(to: url)
    }

    /// A compound file as Office writes: the signature, then padding, then
    /// directory entries whose names are UTF-16.
    static func compoundFile(streams: [String]) -> Data {
        var data = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        data.append(Data(count: 504))
        for name in ["Root Entry"] + streams {
            var entry = Data(name.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
            entry.append(Data(count: 128 - entry.count))
            data.append(entry)
        }
        return data
    }

    /// An ODF text document with one picture and a manifest holding
    /// `manifestEntry`.
    static func writeODT(to url: URL, in dir: URL, manifestEntry: String, extra: [String: Data] = [:]) async throws {
        let tree = dir.appending(path: "odt-\(UUID().uuidString)", directoryHint: .isDirectory)
        var files: [String: Data] = [
            "mimetype": Data("application/vnd.oasis.opendocument.text".utf8),
            "content.xml": Data("<office:document-content/>".utf8),
            "META-INF/manifest.xml": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.3">
            <manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.text"/>
            \(manifestEntry)
            </manifest:manifest>
            """.utf8),
        ]
        files.merge(extra) { $1 }
        try DocumentFixtures.write(files, to: tree)
        try DocumentFixtures.writeJPEG(to: tree.appending(path: "Pictures/1.jpg"), width: 200, height: 100)
        try await DocumentFixtures.zip(tree, to: url)
    }

    static func writeEPUB(to url: URL, in dir: URL, extra: [String: Data]) async throws {
        let tree = dir.appending(path: "epub-\(UUID().uuidString)", directoryHint: .isDirectory)
        var files: [String: Data] = [
            "mimetype": Data("application/epub+zip".utf8),
            "META-INF/container.xml": Data("<container/>".utf8),
            "OEBPS/content.opf": Data("<package/>".utf8),
        ]
        files.merge(extra) { $1 }
        try DocumentFixtures.write(files, to: tree)
        try DocumentFixtures.writeJPEG(to: tree.appending(path: "OEBPS/images/cover.jpg"), width: 200, height: 300)
        try await DocumentFixtures.zip(tree, to: url)
    }

    static func encryptionXML(_ algorithms: [String]) -> Data {
        let entries = algorithms.enumerated().map { index, algorithm in
            """
            <enc:EncryptedData><enc:EncryptionMethod Algorithm="\(algorithm)"/>\
            <enc:CipherData><enc:CipherReference URI="OEBPS/file\(index)"/></enc:CipherData></enc:EncryptedData>
            """
        }
        return Data("""
        <?xml version="1.0"?>
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
        \(entries.joined(separator: "\n"))
        </encryption>
        """.utf8)
    }
}
