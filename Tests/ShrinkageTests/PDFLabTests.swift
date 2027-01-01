import CoreGraphics
import Foundation
import Testing
@testable import Shrinkage

/// Ghostscript writes a Lab color space as an ICC profile that viewers
/// read wrongly, so a neutral gray comes out orange. A PDF with Lab is kept
/// as it is in color mode, and an RGB-converting fix is no option: it moves
/// every CMYK color. Pixel numbers are what Apple's PDF renderer draws,
/// in sRGB, at 72 dpi.
struct PDFLabTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ShrinkagePDFLab-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static let lab = "[/Lab << /WhitePoint [0.9505 1 1.089] /Range [-128 127 -128 127] >>]"

    /// Two Lab images side by side: neutral L50 gray on the left, orange
    /// (L75 a60 b60) on the right.
    private static func labImagesPDF() -> Data {
        pdf(
            resources: "/XObject << /Im1 5 0 R /Im2 6 0 R >>",
            content: "q 80 0 0 80 10 60 cm /Im1 Do Q q 80 0 0 80 110 60 cm /Im2 Do Q",
            extra: [
                5: stream("/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace \(lab) /BitsPerComponent 8",
                          Data([128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])),
                6: stream("/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace \(lab) /BitsPerComponent 8",
                          Data([191, 188, 188, 191, 188, 188, 191, 188, 188, 191, 188, 188])),
            ]
        )
    }

    /// A red square through a luminosity soft mask whose group is 50% gray,
    /// so it shows half red: (255, 127, 127) on white.
    private static func softMaskPDF() -> Data {
        pdf(
            resources: "/ExtGState << /GS1 5 0 R >>",
            content: "q /GS1 gs 1 0 0 rg 20 20 160 160 re f Q",
            extra: [
                5: Data("<< /Type /ExtGState /SMask << /S /Luminosity /G 6 0 R >> >>".utf8),
                6: stream("/Type /XObject /Subtype /Form /BBox [0 0 200 200] /Group << /S /Transparency /CS /DeviceGray >> /Resources << >>",
                          Data("0.5 g 0 0 200 200 re f".utf8)),
            ]
        )
    }

    /// A 200 by 200 pt page. `extra` holds objects 5 and up.
    private static func pdf(resources: String, content: String, extra: [Int: Data]) -> Data {
        var objects: [Int: Data] = [
            1: Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            2: Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
            3: Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Contents 4 0 R /Resources << \(resources) >> >>".utf8),
            4: stream("", Data(content.utf8)),
        ]
        objects.merge(extra) { $1 }
        var file = Data("%PDF-1.5\n".utf8)
        var offsets: [Int: Int] = [:]
        for number in objects.keys.sorted() {
            offsets[number] = file.count
            file.append(Data("\(number) 0 obj\n".utf8))
            file.append(objects[number]!)
            file.append(Data("\nendobj\n".utf8))
        }
        let size = (objects.keys.max() ?? 0) + 1
        let xref = file.count
        var table = "xref\n0 \(size)\n0000000000 65535 f \n"
        for number in 1..<size {
            table += String(format: "%010d 00000 n \n", offsets[number] ?? 0)
        }
        table += "trailer\n<< /Size \(size) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        file.append(Data(table.utf8))
        return file
    }

    private static func stream(_ dictionary: String, _ body: Data) -> Data {
        var data = Data("<< \(dictionary) /Length \(body.count) >>\nstream\n".utf8)
        data.append(body)
        data.append(Data("\nendstream".utf8))
        return data
    }

    /// sRGB values of the first page drawn at 72 dpi on white, at points
    /// measured from the top left.
    private static func pixels(of file: URL, at points: [(x: Int, y: Int)]) throws -> [[Int]] {
        let document = try #require(CGPDFDocument(file as CFURL))
        let page = try #require(document.page(at: 1))
        let box = page.getBoxRect(.mediaBox)
        let width = Int(box.width), height = Int(box.height)
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let context = try #require(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.drawPDFPage(page)
        return points.map { point in
            let offset = (point.y * width + point.x) * 4
            return [Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2])]
        }
    }

    private static let samples = [(x: 50, y: 100), (x: 150, y: 100)]

    private func expect(
        _ actual: [[Int]], matches expected: [[Int]], within tolerance: Int,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(actual.count == expected.count, sourceLocation: sourceLocation)
        for (a, e) in zip(actual, expected) {
            #expect(zip(a, e).allSatisfy { abs($0 - $1) <= tolerance }, "\(a) differs from \(e)", sourceLocation: sourceLocation)
        }
    }

    // MARK: Shrinking

    /// Left to Ghostscript, the neutral gray is drawn as (1, 129, 129), a teal,
    /// and the orange is off too. The original's colors stay.
    @Test(.enabled(if: Ghostscript.locate() != nil))
    func labColorsSurviveInColorMode() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "lab.pdf")
        try Self.labImagesPDF().write(to: source)
        let before = try Self.pixels(of: source, at: Self.samples)
        // Neutral L50 is mid gray, and L75 a60 b60 is a light orange.
        try #require(before[0].allSatisfy { abs($0 - 119) <= 4 })
        try #require(before[1][0] > 240 && before[1][2] < 100)

        let out = dir.appending(path: "out.pdf")
        var settings = PDFSettings()
        settings.colorMode = .color
        try await PDFBackend().compact(source, to: out, settings: settings) { _ in }
        expect(try Self.pixels(of: out, at: Self.samples), matches: before, within: 3)
        #expect(try await PDFBackend().estimate(source, settings: settings) == source.fileSize())
    }

    /// A soft mask goes through Ghostscript unchanged. An sRGB conversion
    /// strategy, the fix for Lab that was tried, turns this half red into
    /// full red (255, 0, 0).
    @Test(.enabled(if: Ghostscript.locate() != nil))
    func softMaskKeepsItsOpacity() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "mask.pdf")
        try Self.softMaskPDF().write(to: source)
        let point = [(x: 100, y: 100)]
        let before = try Self.pixels(of: source, at: point)
        try #require(before[0][0] == 255 && abs(before[0][1] - 127) <= 2)

        let out = dir.appending(path: "out.pdf")
        try await PDFBackend().compact(source, to: out, settings: PDFSettings()) { _ in }
        #expect(try Data(contentsOf: out) != Data(contentsOf: source))
        expect(try Self.pixels(of: out, at: point), matches: before, within: 3)
    }
}
