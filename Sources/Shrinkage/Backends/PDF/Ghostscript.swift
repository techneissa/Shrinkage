import Foundation
import UniformTypeIdentifiers

enum GhostscriptError: LocalizedError, Sendable {
    case notInstalled
    case emptyDocument
    case notPostScript
    case missingOutput

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            "Ghostscript is not installed. Install it with: brew install ghostscript"
        case .emptyDocument:
            "The PDF has no pages."
        case .notPostScript:
            "The file is not PostScript."
        case .missingOutput:
            "Ghostscript did not write an output file."
        }
    }
}

enum Ghostscript {
    static let postScript = UTType("com.adobe.postscript") ?? .data
    static let encapsulatedPostScript = UTType("com.adobe.encapsulated-postscript") ?? .data

    static func locate() -> Subprocess? {
        Subprocess.locate("gs")
    }

    static func isPostScript(_ file: URL) -> Bool {
        BackendRegistry.contentType(of: file)?.conforms(to: postScript) == true
    }

    /// Prints a "Page" line as each page is finished. Ghostscript reports
    /// pages of a PDF by itself but stays silent on PostScript.
    static let pageHook = "<< /EndPage { exch pop 2 ne dup { (Page) = flush } if } bind >> setpagedevice"

    /// The only place that maps `PDFSettings` onto Ghostscript flags.
    /// `reportsPages` keeps the per-page lines that drive progress.
    /// `restrictions` encrypts the result with the source's permissions.
    /// `info` carries the source's title, author and dates over.
    static func arguments(
        source: URL,
        destination: URL,
        settings: PDFSettings,
        firstPage: Int? = nil,
        lastPage: Int? = nil,
        reportsPages: Bool = false,
        restrictions: PDFRestrictions? = nil,
        info: PDFDocumentInfo? = nil
    ) -> [String] {
        var args = [
            "-sDEVICE=pdfwrite",
            "-dCompatibilityLevel=1.5",
            // pdfwrite works at 720 dpi by default and writes annotation
            // appearances (highlights, underlines, notes) at ten times their
            // size without a matrix to undo it. Preview scales them back;
            // PDF Expert and others draw them off the page. At 72 dpi they
            // match the page's own units. Page content is unaffected.
            "-r72",
            "-dNOPAUSE",
        ]
        if !reportsPages {
            args.append("-dQUIET")
        }
        args.append("-dBATCH")
        if let firstPage {
            args.append("-dFirstPage=\(firstPage)")
        }
        if let lastPage {
            args.append("-dLastPage=\(lastPage)")
        }
        args.append("-sOutputFile=\(outputFilePath(destination))")
        args.append(contentsOf: [
            "-dDownsampleColorImages=true",
            "-dColorImageResolution=\(settings.dpi)",
            "-dColorImageDownsampleThreshold=1.0",
            "-dDownsampleGrayImages=true",
            "-dGrayImageResolution=\(settings.dpi)",
            "-dGrayImageDownsampleThreshold=1.0",
        ])
        if settings.colorMode == .grayscale {
            args.append(contentsOf: [
                "-sColorConversionStrategy=Gray",
                "-dProcessColorModel=/DeviceGray",
            ])
        }
        if let restrictions {
            // Revision 3 is the newest pdfwrite can write. Without a user
            // password the result still opens for anyone.
            args.append(contentsOf: [
                "-sOwnerPassword=\(restrictions.ownerPassword)",
                "-dEncryptionR=3",
                "-dKeyLength=128",
                "-dPermissions=\(restrictions.permissions)",
            ])
        }
        if let info {
            args.append(contentsOf: ["-c", info.pdfmark, "-f"])
        }
        if isPostScript(source) {
            // An EPS gets a page the size of its drawing instead of Letter.
            args.append("-dEPSCrop")
            if reportsPages {
                args.append(contentsOf: ["-c", pageHook, "-f"])
            }
        }
        args.append(source.path)
        return args
    }

    /// Ghostscript reads `%d` and the like in the output name as a page
    /// number pattern, so "Sale 20% off.pdf" would be written as
    /// "Sale 201ff.pdf". Doubling each `%` makes it literal.
    static func outputFilePath(_ url: URL) -> String {
        url.path.replacingOccurrences(of: "%", with: "%%")
    }

    /// Output without the banner and page lines that a run with progress
    /// prints, so an error shows only what went wrong.
    static func errorText(_ output: String) -> String {
        let noise = ["GPL Ghostscript", "Copyright (C)", "This software is supplied", "see the file COPYING", "Processing pages"]
        return output
            .split(whereSeparator: \.isNewline)
            .filter { line in !isPageLine(String(line)) && !noise.contains { line.hasPrefix($0) } }
            .joined(separator: "\n")
    }

    /// "Page 3" from Ghostscript's own PDF reporting, or "Page" from `pageHook`.
    static func isPageLine(_ line: String) -> Bool {
        line == "Page" || (line.hasPrefix("Page ") && Int(line.dropFirst(5)) != nil)
    }

    // MARK: - PostScript

    /// Page count from the document structuring comments, when the file
    /// has them. An EPS is always one page.
    static func postScriptPageCount(of file: URL) throws -> Int? {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 64 * 1024) ?? Data()
        // DOS EPS files start with a binary header, and printer drivers
        // often put a job header, before the PostScript.
        let dosEPS = head.starts(with: [0xC5, 0xD0, 0xD3, 0xC6])
        let text = String(decoding: head, as: UTF8.self)
        guard dosEPS || text.contains("%!") else {
            throw GhostscriptError.notPostScript
        }
        let isEPS = BackendRegistry.contentType(of: file)?.conforms(to: encapsulatedPostScript) == true
        if dosEPS || isEPS || text.prefix(while: { !$0.isNewline }).contains("EPSF") {
            return 1
        }
        if let pages = pagesComment(in: text) {
            return pages
        }
        // "%%Pages: (atend)" puts the count in the trailer.
        let end = try handle.seekToEnd()
        try handle.seek(toOffset: end > 64 * 1024 ? end - 64 * 1024 : 0)
        let tail = try handle.readToEnd() ?? Data()
        return pagesComment(in: String(decoding: tail, as: UTF8.self))
    }

    /// The last "%%Pages: N" line. Older files add the page order after N.
    private static func pagesComment(in text: String) -> Int? {
        let values = text
            .split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("%%Pages:") }
            .compactMap { $0.dropFirst("%%Pages:".count).split(separator: " ").first.flatMap { Int($0) } }
        return values.last.flatMap { $0 > 0 ? $0 : nil }
    }
}
