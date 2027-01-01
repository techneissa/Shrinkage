import AppKit
import CoreGraphics
import Foundation
import os
import PDFKit
import Testing
@testable import Shrinkage

/// End-to-end runs of the PDF backend through Ghostscript.
struct PDFBackendTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ShrinkagePDF-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: PostScript

    /// An EPS comes out as one page the size of its bounding box.
    @Test(.enabled(if: Ghostscript.locate() != nil))
    func epsIsCroppedToItsDrawing() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let eps = dir.appending(path: "logo.eps")
        try PDFFixtures.writeEPS(to: eps)

        let backend = PDFBackend()
        #expect(try await backend.summary(of: eps) == "1 page")
        let out = dir.appending(path: "logo.pdf")
        try await backend.compact(eps, to: out, settings: PDFSettings())
        let page = try #require(PDFDocument(url: out)?.page(at: 0))
        let box = page.bounds(for: .mediaBox)
        #expect(abs(box.width - 200) < 2)
        #expect(abs(box.height - 100) < 2)
    }

    /// Highlights, underlines, notes and drawings made in Preview come
    /// through, in color and in grayscale.
    @Test(.enabled(if: Ghostscript.locate() != nil), arguments: ColorMode.allCases)
    func annotationsSurvive(_ colorMode: ColorMode) async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appending(path: "plain.pdf")
        let pdf = dir.appending(path: "annotated.pdf")
        PDFFixtures.writePhotoPDF(to: plain, pages: 2, imageWidth: 300, imageHeight: 400)
        // Written to a new file: PDFKit may still be reading the one it opened.
        let source = try #require(PDFDocument(url: plain))
        let page = try #require(source.page(at: 1))
        for type in [PDFAnnotationSubtype.highlight, .underline, .strikeOut, .text, .ink] {
            let annotation = PDFAnnotation(bounds: CGRect(x: 72, y: 600, width: 300, height: 24), forType: type, withProperties: nil)
            annotation.color = .yellow
            if type == .ink {
                let path = NSBezierPath()
                path.move(to: CGPoint(x: 0, y: 0))
                path.line(to: CGPoint(x: 200, y: 20))
                annotation.add(path)
            }
            page.addAnnotation(annotation)
        }
        #expect(source.write(to: pdf))

        var settings = PDFSettings()
        settings.colorMode = colorMode
        let out = dir.appending(path: "out.pdf")
        try await PDFBackend().compact(pdf, to: out, settings: settings) { _ in }
        let result = try #require(PDFDocument(url: out))
        // macOS 26 PDFKit pairs a Text note with a companion Popup annotation.
        let types = result.page(at: 1)?.annotations.compactMap(\.type).filter { $0 != "Popup" }.sorted()
        #expect(types == ["Highlight", "Ink", "StrikeOut", "Text", "Underline"])

        // Each appearance is drawn where its annotation is. Viewers other
        // than Preview use the box as written.
        // The document owns the dictionaries read from it, so it stays in scope.
        let written = try #require(CGPDFDocument(out as CFURL))
        let pageInfo = try #require(written.page(at: 2)?.dictionary)
        var annots: CGPDFArrayRef?
        #expect(CGPDFDictionaryGetArray(pageInfo, "Annots", &annots))
        for index in 0..<CGPDFArrayGetCount(try #require(annots)) {
            var annot: CGPDFDictionaryRef?
            var ap: CGPDFDictionaryRef?
            var normal: CGPDFStreamRef?
            guard CGPDFArrayGetDictionary(annots!, index, &annot),
                  CGPDFDictionaryGetDictionary(annot!, "AP", &ap),
                  CGPDFDictionaryGetStream(ap!, "N", &normal),
                  let form = CGPDFStreamGetDictionary(normal!) else { continue }
            let rect = try #require(Self.rect(annot!, "Rect"))
            let box = try #require(Self.rect(form, "BBox"))
            #expect(abs(box.width - rect.width) < 1 && abs(box.height - rect.height) < 1, "\(box) for \(rect)")
        }
        withExtendedLifetime(written) {}
    }

    private static func rect(_ dictionary: CGPDFDictionaryRef, _ key: String) -> CGRect? {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, key, &array), let array, CGPDFArrayGetCount(array) == 4 else { return nil }
        var values = [CGFloat](repeating: 0, count: 4)
        for index in 0..<4 {
            var value: CGPDFReal = 0
            guard CGPDFArrayGetNumber(array, index, &value) else { return nil }
            values[index] = value
        }
        return CGRect(x: values[0], y: values[1], width: values[2] - values[0], height: values[3] - values[1])
    }

    /// Title, author, the app that made it, the producer and when survive.
    @Test(.enabled(if: Ghostscript.locate() != nil))
    func documentInfoSurvives() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appending(path: "plain.pdf")
        let pdf = dir.appending(path: "info.pdf")
        PDFFixtures.writePhotoPDF(to: plain, pages: 1, imageWidth: 300, imageHeight: 400)
        let source = try #require(PDFDocument(url: plain))
        let created = Date(timeIntervalSince1970: 1_788_098_326)
        let expected = PDFDocumentInfo(
            title: "Bezoek (31) ü",
            author: "Eissa",
            creator: "Canon Scan",
            producer: "iText® 5.3.5 (Canon Inc.; licensed version)",
            created: created
        )
        source.documentAttributes = [
            PDFDocumentAttribute.titleAttribute: expected.title!,
            PDFDocumentAttribute.authorAttribute: expected.author!,
            PDFDocumentAttribute.creatorAttribute: expected.creator!,
            PDFDocumentAttribute.producerAttribute: expected.producer!,
            PDFDocumentAttribute.creationDateAttribute: created,
        ]
        #expect(source.write(to: pdf))
        // On macOS 15/26, PDFDocument.write overwrites Producer and CreationDate
        // with Quartz defaults; stamp the fixture so Shrinkage receives the real metadata.
        try PDFInfoUpdate.append(expected.entries(now: created), to: pdf)

        let out = dir.appending(path: "out.pdf")
        try await PDFBackend().compact(pdf, to: out, settings: PDFSettings()) { _ in }
        let attributes = try #require(PDFDocument(url: out)?.documentAttributes)
        #expect(attributes[PDFDocumentAttribute.titleAttribute] as? String == "Bezoek (31) ü")
        #expect(attributes[PDFDocumentAttribute.authorAttribute] as? String == "Eissa")
        #expect(attributes[PDFDocumentAttribute.creatorAttribute] as? String == "Canon Scan")
        #expect(attributes[PDFDocumentAttribute.producerAttribute] as? String == "iText® 5.3.5 (Canon Inc.; licensed version)")
        let written = try #require(attributes[PDFDocumentAttribute.creationDateAttribute] as? Date)
        #expect(abs(written.timeIntervalSince(created)) < 1)

        // The updated file still reads cleanly: shrinking it again works.
        let again = dir.appending(path: "again.pdf")
        try await PDFBackend().compact(out, to: again, settings: PDFSettings()) { _ in }
        #expect(PDFDocument(url: again)?.pageCount == 1)
    }

    @Test(.enabled(if: Ghostscript.locate() != nil))
    func targetSizeFits() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = dir.appending(path: "photo.pdf")
        PDFFixtures.writePhotoPDF(to: pdf, pages: 1, imageWidth: 1600, imageHeight: 2000)
        let backend = PDFBackend()

        var settings = PDFSettings()
        settings.dpi = 300
        let largest = dir.appending(path: "largest.pdf")
        try await backend.compact(pdf, to: largest, settings: settings)
        settings.dpi = 72
        let smallest = dir.appending(path: "smallest.pdf")
        try await backend.compact(pdf, to: smallest, settings: settings)
        let high = try largest.fileSize()
        let low = try smallest.fileSize()
        #expect(low < high / 2)

        settings.dpi = 300
        settings.targetSize = (low + high) / 2
        let out = dir.appending(path: "out.pdf")
        let reports = ProgressReports()
        try await backend.compact(pdf, to: out, settings: settings, progress: reports.record)
        #expect(try out.fileSize() <= settings.targetSize)
        #expect(try out.fileSize() > low)
        reports.expectMonotonicToOne(withSteps: true)
        #expect(try await backend.estimate(pdf, settings: settings) <= settings.targetSize)

        // Out of reach: the smallest try stands, without an error.
        settings.targetSize = 1_000
        try await backend.compact(pdf, to: out, settings: settings)
        #expect(try out.fileSize() <= low + low / 10)
    }
}

/// Collects progress reports from any thread.
final class ProgressReports: Sendable {
    private let values = OSAllocatedUnfairLock(initialState: [Double]())

    var all: [Double] { values.withLock { $0 } }

    var record: ProgressHandler {
        { value in self.values.withLock { $0.append(value) } }
    }

    /// Never runs backwards and ends at 1. `withSteps` also asks for at
    /// least one report part way.
    func expectMonotonicToOne(withSteps: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
        let all = all
        #expect(all.last == 1, sourceLocation: sourceLocation)
        #expect(zip(all, all.dropFirst()).allSatisfy { $0 <= $1 }, "\(all)", sourceLocation: sourceLocation)
        #expect(all.allSatisfy { (0...1).contains($0) }, sourceLocation: sourceLocation)
        if withSteps {
            #expect(all.contains { $0 > 0 && $0 < 1 }, "\(all)", sourceLocation: sourceLocation)
        }
    }
}

enum PDFFixtures {
    /// A 200 × 100 point drawing away from the origin.
    static func writeEPS(to url: URL) throws {
        try """
        %!PS-Adobe-3.0 EPSF-3.0
        %%BoundingBox: 50 50 250 150
        %%EndComments
        0.2 0.4 0.8 setrgbcolor
        50 50 200 100 rectfill
        %%EOF

        """.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Letter pages each filled with a noisy photo-like image, which
    /// compresses about in proportion to its pixels.
    static func writePhotoPDF(to url: URL, pages: Int, imageWidth: Int, imageHeight: Int) {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        let image = noiseImage(width: imageWidth, height: imageHeight)
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            context.draw(image, in: box)
            context.endPDFPage()
        }
        context.closePDF()
    }

    static func noiseImage(width: Int, height: Int, alpha: Bool = false) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        let pixels = context.data!.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var seed: UInt32 = 12_345
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Int(seed >> 26)
                let offset = (y * width + x) * 4
                // Opaque on the left half, clear on the right when there is alpha.
                let opaque = !alpha || x < width / 2
                pixels[offset] = opaque ? UInt8(clamping: x * 255 / width + noise) : 0
                pixels[offset + 1] = opaque ? UInt8(clamping: y * 255 / height + noise) : 0
                pixels[offset + 2] = opaque ? UInt8(clamping: 128 + noise * 2) : 0
                pixels[offset + 3] = opaque ? 255 : 0
            }
        }
        return context.makeImage()!
    }
}
