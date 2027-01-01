import Foundation
import os
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Re-encodes page images through Ghostscript's `pdfwrite` device.
/// PostScript and EPS go through the same device and come out as PDF.
struct PDFBackend: ShrinkageBackend {
    static let id = "pdf"
    static let displayName = "PDF"
    static let symbol = "doc.richtext"
    static let contentTypes: [UTType] = [.pdf, Ghostscript.postScript]
    static let defaultSettings = PDFSettings()

    let ghostscript = Ghostscript.locate()

    static func isAvailable() -> Availability {
        Ghostscript.locate() == nil
            ? .unavailable(reason: GhostscriptError.notInstalled.localizedDescription)
            : .available
    }

    static func estimateKey(_ settings: PDFSettings) -> String {
        "\(settings.dpi)-\(settings.colorMode.rawValue)-\(settings.targetSize)"
    }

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
        Ghostscript.arguments(
            source: source,
            destination: destination,
            settings: settings,
            firstPage: firstPage,
            lastPage: lastPage,
            reportsPages: reportsPages,
            restrictions: restrictions,
            info: info
        )
    }

    @MainActor static func settingsView(_ settings: Binding<PDFSettings>) -> PDFSettingsView {
        PDFSettingsView(settings: settings)
    }

    func summary(of file: URL) async throws -> String {
        guard let pages = try await Self.inspect(file).pages else { return "PostScript" }
        return pages == 1 ? "1 page" : "\(pages) pages"
    }

    func outputFileName(for file: URL, settings: PDFSettings) -> String {
        guard Ghostscript.isPostScript(file) else { return file.lastPathComponent }
        return file.deletingPathExtension().lastPathComponent + ".pdf"
    }

    /// Samples the first, middle and last page, averages them and extrapolates
    /// by page count. PostScript can only be read from the start, so it is
    /// converted whole and the estimate is the real size. With a target size,
    /// each resolution is tried in turn as `compact` does.
    func estimate(_ file: URL, settings: PDFSettings) async throws -> Int64 {
        guard let ghostscript else { throw GhostscriptError.notInstalled }
        if await Self.keepsOriginalColors(file, settings: settings) { return try file.fileSize() }
        let pages: Int? = if Ghostscript.isPostScript(file) { nil } else { try await Self.inspect(file).pages }
        var size: Int64 = 0
        for dpi in settings.attemptDPIs {
            var attempt = settings
            attempt.dpi = dpi
            if let pages {
                size = try await Self.sampledSize(file, pages: pages, settings: attempt, ghostscript: ghostscript)
            } else {
                size = try await Self.convertedSize(file, settings: attempt, ghostscript: ghostscript)
            }
            if settings.targetSize == TargetSize.off || size <= settings.targetSize { break }
        }
        return size
    }

    /// With a target size the chosen resolution is tried first, then each
    /// lower preset until the result fits. The last try stands even when it
    /// does not fit.
    func compact(
        _ file: URL,
        to destination: URL,
        settings: PDFSettings,
        progress: @escaping ProgressHandler
    ) async throws {
        guard let ghostscript else { throw GhostscriptError.notInstalled }
        let source = try await Self.inspect(file)
        if await Self.keepsOriginalColors(file, settings: settings) {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: file, to: destination)
            progress(1)
            return
        }
        let dpis = settings.attemptDPIs
        let attempts = AttemptProgress(count: dpis.count, report: progress)
        for (index, dpi) in dpis.enumerated() {
            var attempt = settings
            attempt.dpi = dpi
            try await Self.convert(
                file,
                to: destination,
                settings: attempt,
                pages: source.pages,
                restrictions: source.restrictions,
                info: settings.keepMetadata ? source.info : nil,
                ghostscript: ghostscript,
                progress: attempts.handler(for: index)
            )
            if try settings.targetSize == TargetSize.off || destination.fileSize() <= settings.targetSize { break }
        }
        progress(1)
    }

    /// A PDF with a Lab color space is not rewritten in color mode: Ghostscript
    /// turns Lab into an ICC profile that viewers misread, and converting
    /// everything to RGB instead would move the CMYK colors. The file is
    /// copied as it is, which keeps what it shows. Grayscale mode converts
    /// Lab correctly.
    private static func keepsOriginalColors(_ file: URL, settings: PDFSettings) async -> Bool {
        guard settings.colorMode == .color, !Ghostscript.isPostScript(file) else { return false }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: PDFLabScan.usesLab(file))
            }
        }
    }

    // MARK: - Ghostscript runs

    /// One full conversion, reporting pages done out of `pages` when known.
    private static func convert(
        _ file: URL,
        to destination: URL,
        settings: PDFSettings,
        pages: Int?,
        restrictions: PDFRestrictions?,
        info: PDFDocumentInfo?,
        ghostscript: Subprocess,
        progress: @escaping ProgressHandler
    ) async throws {
        let args = arguments(
            source: file, destination: destination, settings: settings, reportsPages: true,
            restrictions: restrictions, info: info
        )
        let done = OSAllocatedUnfairLock(initialState: 0)
        do {
            try await ghostscript.run(arguments: args) { line in
                guard let pages, Ghostscript.isPageLine(line) else { return }
                let count = done.withLock { count in
                    count += 1
                    return count
                }
                progress(Double(min(count, pages)) / Double(pages))
            }
        } catch SubprocessError.failed(let tool, let code, let message) {
            throw SubprocessError.failed(tool: tool, code: code, message: Ghostscript.errorText(message))
        }
        guard FileManager.default.fileExists(atPath: destination.path) else {
            throw GhostscriptError.missingOutput
        }
        // Ghostscript names itself as the producer. The source's is put
        // back, except in encrypted results. Only a label: a file whose end
        // cannot be read is left as Ghostscript wrote it.
        if let info, info.producer != nil, restrictions == nil {
            try? PDFInfoUpdate.append(info.entries(), to: destination)
        }
        progress(1)
    }

    private static func sampledSize(
        _ file: URL,
        pages: Int,
        settings: PDFSettings,
        ghostscript: Subprocess
    ) async throws -> Int64 {
        let samplePages: [Int] = pages <= 3
            ? Array(1...pages)
            : Array(Set([1, (pages + 1) / 2, pages])).sorted()

        let scratch = try URL.scratchDirectory(named: id)
        let total = try await withThrowingTaskGroup(of: Int64.self) { group in
            for page in samplePages {
                group.addTask {
                    try Task.checkCancellation()
                    let destination = scratch.appending(path: "sample-\(UUID().uuidString)-\(page).pdf")
                    defer { try? FileManager.default.removeItem(at: destination) }
                    let args = arguments(
                        source: file,
                        destination: destination,
                        settings: settings,
                        firstPage: page,
                        lastPage: page
                    )
                    try await ghostscript.run(arguments: args)
                    return try destination.fileSize()
                }
            }
            var sum: Int64 = 0
            for try await size in group { sum += size }
            return sum
        }

        let average = Double(total) / Double(samplePages.count)
        return Int64(average * Double(pages))
    }

    private static func convertedSize(_ file: URL, settings: PDFSettings, ghostscript: Subprocess) async throws -> Int64 {
        let scratch = try URL.scratchDirectory(named: id)
        let destination = scratch.appending(path: "estimate-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: destination) }
        try await ghostscript.run(arguments: arguments(source: file, destination: destination, settings: settings))
        return try destination.fileSize()
    }

    /// What the backend needs to know about a source before converting it.
    private struct Source {
        /// Nil for PostScript whose comments do not say.
        let pages: Int?
        let restrictions: PDFRestrictions?
        /// Title, author and dates to carry over. Nil for PostScript.
        var info: PDFDocumentInfo?
    }

    /// PDF pages come from PDFKit. PostScript has no index, so its count
    /// comes from the header comments, and is nil when they do not say.
    /// A PDF that needs a password or carries a signature is refused:
    /// Ghostscript turns the first into blank pages and breaks the second.
    /// Restrictions set with an owner password are read to be written back.
    private static func inspect(_ file: URL) async throws -> Source {
        if Ghostscript.isPostScript(file) {
            return Source(pages: try Ghostscript.postScriptPageCount(of: file), restrictions: nil)
        }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    guard let document = PDFDocument(url: file) else { throw GhostscriptError.emptyDocument }
                    if document.isLocked { throw PDFProtectionError.needsPassword }
                    let data = try Data(contentsOf: file, options: .alwaysMapped)
                    if PDFProtection.isSigned(data) { throw PDFProtectionError.signed }
                    guard document.pageCount > 0 else { throw GhostscriptError.emptyDocument }
                    // An owner password that allows everything leaves nothing to keep.
                    var restrictions: PDFRestrictions?
                    if document.isEncrypted, document.accessPermissions.rawValue & 0xFF != 0xFF {
                        guard let found = PDFProtection.permissions(in: data) else {
                            throw PDFProtectionError.unreadableRestrictions
                        }
                        restrictions = PDFRestrictions(permissions: found.permissions, revision: found.revision)
                    }
                    continuation.resume(returning: Source(
                        pages: document.pageCount,
                        restrictions: restrictions,
                        info: document.documentAttributes.flatMap(PDFDocumentInfo.init)
                    ))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
