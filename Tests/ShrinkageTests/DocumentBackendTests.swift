import CoreGraphics
import Foundation
import ImageIO
import os
import Testing
import UniformTypeIdentifiers
@testable import Shrinkage

/// End-to-end runs of the document backend on OpenDocument, EPUB, iWork and
/// Office files built in the test.
struct DocumentBackendTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ShrinkageDocument-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// ODF and EPUB need `mimetype` first and uncompressed, or readers
    /// refuse the file. The source is zipped in any order to prove the
    /// rebuild puts it right.
    @Test(arguments: [
        ("odt", "application/vnd.oasis.opendocument.text", "org.oasis-open.opendocument.text"),
    ])
    func mimetypeComesFirstAndStored(ext: String, mimetype: String, uti: String) async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tree = dir.appending(path: "tree", directoryHint: .isDirectory)
        try DocumentFixtures.write([
            "mimetype": Data(mimetype.utf8),
            "META-INF/manifest.xml": Data("<manifest/>".utf8),
            "content.xml": Data(String(repeating: "<p>Hello</p>", count: 200).utf8),
        ], to: tree)
        try DocumentFixtures.writeJPEG(to: tree.appending(path: "Pictures/photo.jpg"), width: 2400, height: 1600)
        let source = dir.appending(path: "doc.\(ext)")
        try await DocumentFixtures.zip(tree, to: source)

        let backend = DocumentBackend()
        let type = try #require(BackendRegistry.contentType(of: source))
        #expect(type.identifier == uti)
        #expect(DocumentBackend.contentTypes.contains { type.conforms(to: $0) })
        #expect(try await backend.summary(of: source) == "1 image")

        let out = dir.appending(path: "out.\(ext)")
        try await backend.compact(source, to: out, settings: DocumentSettings())
        #expect(try out.fileSize() < source.fileSize())

        let entries = try await DocumentFixtures.entries(of: out)
        let first = try #require(entries.first)
        #expect(first.name == "mimetype")
        #expect(first.method == "stor")
        #expect(entries.contains { $0.name == "content.xml" && $0.method != "stor" })
        #expect(try out.resourceValues(forKeys: [.contentTypeKey]).contentType?.identifier == uti)
    }

    /// Screenshots and diagrams keep every pixel: PNG is never made lossy.
    @Test func embeddedPNGStaysLossless() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tree = dir.appending(path: "tree", directoryHint: .isDirectory)
        try DocumentFixtures.write([
            "mimetype": Data("application/vnd.oasis.opendocument.presentation".utf8),
            "content.xml": Data("<content/>".utf8),
        ], to: tree)
        let png = tree.appending(path: "Pictures/diagram.png")
        try DocumentFixtures.writeImage(PDFFixtures.noiseImage(width: 600, height: 400, alpha: true), as: .png, to: png)
        let before = try DocumentFixtures.pixels(of: png)
        let source = dir.appending(path: "slides.odp")
        try await DocumentFixtures.zip(tree, to: source)

        var settings = DocumentSettings()
        settings.quality = 0.3
        let out = dir.appending(path: "out.odp")
        try await DocumentBackend().compact(source, to: out, settings: settings)

        let unpacked = try await DocumentFixtures.unzip(out, in: dir)
        #expect(try DocumentFixtures.pixels(of: unpacked.appending(path: "Pictures/diagram.png")) == before)
    }

    /// A Keynote package folder comes back as a folder with the same layout.
    @Test func iWorkPackageStaysAFolder() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let package = dir.appending(path: "Deck.key", directoryHint: .isDirectory)
        let index = Data((0..<4_000).map { UInt8($0 % 251) })
        try DocumentFixtures.write([
            "Index.zip": index,
            "Metadata/Properties.plist": Data("<plist/>".utf8),
        ], to: package)
        try DocumentFixtures.writeJPEG(to: package.appending(path: "Data/photo-12.jpg"), width: 2400, height: 1600)
        try DocumentFixtures.writeJPEG(to: package.appending(path: "preview.jpg"), width: 1024, height: 768)

        let type = try #require(BackendRegistry.contentType(of: package))
        #expect(type.conforms(to: .package))
        #expect(DocumentBackend.contentTypes.contains { type.conforms(to: $0) })

        let backend = DocumentBackend()
        #expect(try await backend.summary(of: package) == "2 images")
        var settings = DocumentSettings()
        settings.maxDimension = 800
        let estimate = try await backend.estimate(package, settings: settings)

        let out = dir.appending(path: "out.key")
        let reports = ProgressReports()
        try await backend.compact(package, to: out, settings: settings, progress: reports.record)
        reports.expectMonotonicToOne(withSteps: true)
        #expect(DocumentBackend.isFolder(out))
        #expect(try ImageBackend.pixelSize(of: out.appending(path: "Data/photo-12.jpg")).width == 800)
        #expect(try Data(contentsOf: out.appending(path: "Index.zip")) == index)
        #expect(FileManager.default.fileExists(atPath: out.appending(path: "Metadata/Properties.plist").path))
        #expect(try out.fileSize() < package.fileSize())
        #expect(try out.fileSize() == estimate)
        // The original is untouched.
        #expect(try ImageBackend.pixelSize(of: package.appending(path: "Data/photo-12.jpg")).width == 2400)
    }

    /// Single-file iWork documents are rebuilt without compression, as iWork writes them.
    @Test func iWorkFileIsStored() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tree = dir.appending(path: "tree", directoryHint: .isDirectory)
        try DocumentFixtures.write([
            "Index/Document.iwa": Data(String(repeating: "abc", count: 2_000).utf8),
        ], to: tree)
        try DocumentFixtures.writeJPEG(to: tree.appending(path: "Data/image-1.jpeg"), width: 2400, height: 1600)
        let source = dir.appending(path: "Letter.pages")
        try await DocumentFixtures.zip(tree, to: source)

        let out = dir.appending(path: "out.pages")
        try await DocumentBackend().compact(source, to: out, settings: DocumentSettings())
        let entries = try await DocumentFixtures.entries(of: out)
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { $0.method == "stor" })
    }

    // MARK: Target size and progress

    @Test func targetSizeFits() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appending(path: "image1.jpeg")
        try DocumentFixtures.writeImage(PDFFixtures.noiseImage(width: 2400, height: 1600), as: .jpeg, to: photo)
        let docx = dir.appending(path: "memo.docx")
        try await Fixtures.writeDOCX(to: docx, image: photo)
        let backend = DocumentBackend()

        var settings = DocumentSettings()
        settings.quality = 1.0
        settings.maxDimension = 0
        let largest = try await backend.estimate(docx, settings: settings)
        let floor = try #require(settings.attempts(target: 1).last)
        let smallest = try await backend.estimate(docx, settings: floor)
        #expect(smallest < largest / 2)

        settings.targetSize = (smallest + largest) / 2
        let out = dir.appending(path: "out.docx")
        let reports = ProgressReports()
        try await backend.compact(docx, to: out, settings: settings, progress: reports.record)
        #expect(try out.fileSize() <= settings.targetSize)
        #expect(try out.fileSize() > smallest)
        #expect(try await backend.estimate(docx, settings: settings) == out.fileSize())
        reports.expectMonotonicToOne(withSteps: true)

        // Out of reach: the smallest try stands, without an error.
        settings.targetSize = 1_000
        try await backend.compact(docx, to: out, settings: settings)
        #expect(try out.fileSize() == smallest)
    }
}

extension DocumentSettings {
    /// These settings with a target, for reading the search's steps.
    func attempts(target: Int64) -> [DocumentSettings] {
        var settings = self
        settings.targetSize = target
        return settings.attempts.map {
            var step = $0
            step.targetSize = TargetSize.off
            return step
        }
    }
}

enum DocumentFixtures {
    struct Entry {
        let name: String
        let method: String
    }

    static func write(_ files: [String: Data], to root: URL) throws {
        for (path, data) in files {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
    }

    static func writeJPEG(to url: URL, width: Int, height: Int) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Fixtures.writeJPEG(to: url, width: width, height: height)
    }

    static func writeImage(_ image: CGImage, as type: UTType, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// A plain zip of `root` in whatever order `zip` walks it.
    static func zip(_ root: URL, to url: URL) async throws {
        try await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/zip"))
            .run(arguments: ["-q", "-r", "-X", url.path, "."], currentDirectory: root)
    }

    static func unzip(_ archive: URL, in dir: URL) async throws -> URL {
        let folder = dir.appending(path: "unpacked-\(UUID().uuidString)", directoryHint: .isDirectory)
        try await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/ditto"))
            .run(arguments: ["-x", "-k", archive.path, folder.path])
        return folder
    }

    /// Entries in archive order with their compression method, read from
    /// `zipinfo` lines such as `-rw-r--r--  3.0 unx  20 b- stor 26-Sep-23 08:12 mimetype`.
    static func entries(of archive: URL) async throws -> [Entry] {
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        try await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/zipinfo"))
            .run(arguments: [archive.path]) { line in lines.withLock { $0.append(line) } }
        return lines.withLock { $0 }.compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true)
            guard fields.count == 9, fields[0].count == 10 else { return nil }
            return Entry(name: String(fields[8]), method: String(fields[5]))
        }
    }

    /// RGBA pixels drawn into sRGB, so two files compare by what they show.
    static func pixels(of url: URL) throws -> Data {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let context = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try #require(context.data), count: image.width * image.height * 4)
    }
}
