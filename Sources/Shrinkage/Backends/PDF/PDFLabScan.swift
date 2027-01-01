import CoreGraphics
import Foundation

/// Finds out whether a PDF uses a `/Lab` color space anywhere: page
/// resources, images, soft masks, patterns, shadings, annotation
/// appearances, or as the base or alternate of another space.
///
/// Ghostscript's `pdfwrite` rewrites a Lab space as an ICC profile that
/// viewers read wrongly, so a neutral gray comes out orange. Converting to RGB
/// would fix the Lab but also moves every CMYK color, so such a file is kept
/// as it is instead.
///
/// The scan walks the objects reachable from each page. Color space arrays
/// often sit inside compressed object streams, so a search of the raw bytes
/// would miss them.
enum PDFLabScan {
    /// Objects visited before the scan gives up and reports no Lab.
    private static let visitLimit = 250_000
    /// Nesting beyond this is a malformed file.
    private static let depthLimit = 48
    /// Links that point back up or sideways, never at a color space.
    private static let skippedKeys: Set<String> = ["Parent", "P", "Prev", "Next", "First", "Last", "Dest", "D"]

    static func usesLab(_ file: URL) -> Bool {
        guard let document = CGPDFDocument(file as CFURL), !document.isEncrypted || document.isUnlocked else { return false }
        let scan = Scan()
        for number in 1...max(document.numberOfPages, 1) {
            guard let page = document.page(at: number), let dictionary = page.dictionary else { continue }
            scan.walk(dictionary: dictionary, depth: 0)
            if scan.foundLab || scan.visits > visitLimit { break }
        }
        withExtendedLifetime(document) {}
        return scan.foundLab
    }

    private final class Scan {
        var foundLab = false
        var visits = 0
        private var seen = Set<UInt>()

        func walk(dictionary: CGPDFDictionaryRef, depth: Int) {
            guard !foundLab, depth < PDFLabScan.depthLimit, visits < PDFLabScan.visitLimit,
                  seen.insert(unsafeBitCast(dictionary, to: UInt.self)).inserted else { return }
            visits += 1
            let context = Unmanaged.passUnretained(self)
            let box = Box(scan: context, depth: depth)
            withExtendedLifetime(box) {
                CGPDFDictionaryApplyFunction(dictionary, { key, value, info in
                    guard let info else { return }
                    let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
                    if PDFLabScan.skippedKeys.contains(String(cString: key)) { return }
                    box.scan.takeUnretainedValue().walk(object: value, depth: box.depth + 1)
                }, Unmanaged.passUnretained(box).toOpaque())
            }
        }

        func walk(object: CGPDFObjectRef, depth: Int) {
            guard !foundLab else { return }
            switch CGPDFObjectGetType(object) {
            case .dictionary:
                var dictionary: CGPDFDictionaryRef?
                if CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary {
                    walk(dictionary: dictionary, depth: depth)
                }
            case .stream:
                var stream: CGPDFStreamRef?
                if CGPDFObjectGetValue(object, .stream, &stream), let stream,
                   let dictionary = CGPDFStreamGetDictionary(stream) {
                    walk(dictionary: dictionary, depth: depth)
                }
            case .array:
                var array: CGPDFArrayRef?
                if CGPDFObjectGetValue(object, .array, &array), let array {
                    walk(array: array, depth: depth)
                }
            default:
                break
            }
        }

        func walk(array: CGPDFArrayRef, depth: Int) {
            guard !foundLab, depth < PDFLabScan.depthLimit, visits < PDFLabScan.visitLimit,
                  seen.insert(unsafeBitCast(array, to: UInt.self)).inserted else { return }
            visits += 1
            var first: UnsafePointer<CChar>?
            if CGPDFArrayGetName(array, 0, &first), let first, String(cString: first) == "Lab" {
                foundLab = true
                return
            }
            for index in 0..<CGPDFArrayGetCount(array) {
                var item: CGPDFObjectRef?
                if CGPDFArrayGetObject(array, index, &item), let item {
                    walk(object: item, depth: depth + 1)
                }
            }
        }
    }

    private final class Box {
        let scan: Unmanaged<Scan>
        let depth: Int

        init(scan: Unmanaged<Scan>, depth: Int) {
            self.scan = scan
            self.depth = depth
        }
    }
}
