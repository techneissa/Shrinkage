import Foundation
import PDFKit

/// The source's document information: title, author and the like, and when
/// it was made. Ghostscript writes a new, nearly empty set unless it is
/// handed the old one as a DOCINFO pdfmark. It always names itself as the
/// producer, whatever it is given, so `PDFInfoUpdate` puts the source's
/// producer back afterwards.
struct PDFDocumentInfo: Equatable, Sendable {
    var title: String?
    var author: String?
    var subject: String?
    var keywords: String?
    var creator: String?
    var producer: String?
    var created: Date?
    var modified: Date?

    init(title: String? = nil, author: String? = nil, subject: String? = nil, keywords: String? = nil,
         creator: String? = nil, producer: String? = nil, created: Date? = nil, modified: Date? = nil) {
        self.title = title
        self.author = author
        self.subject = subject
        self.keywords = keywords
        self.creator = creator
        self.producer = producer
        self.created = created
        self.modified = modified
    }

    /// Nil when the source has none of it.
    init?(_ attributes: [AnyHashable: Any]) {
        func text(_ key: PDFDocumentAttribute) -> String? {
            switch attributes[key] {
            case let value as String: value.isEmpty ? nil : value
            case let values as [String]: values.isEmpty ? nil : values.joined(separator: ", ")
            default: nil
            }
        }
        self.init(
            title: text(.titleAttribute),
            author: text(.authorAttribute),
            subject: text(.subjectAttribute),
            keywords: text(.keywordsAttribute),
            creator: text(.creatorAttribute),
            producer: text(.producerAttribute),
            created: attributes[PDFDocumentAttribute.creationDateAttribute] as? Date,
            modified: attributes[PDFDocumentAttribute.modificationDateAttribute] as? Date
        )
        if self == PDFDocumentInfo() { return nil }
    }

    /// PostScript that sets the result's document information.
    var pdfmark: String {
        var entries: [String] = []
        for (key, value) in [("Title", title), ("Author", author), ("Subject", subject),
                             ("Keywords", keywords), ("Creator", creator)] {
            if let value { entries.append("/\(key) \(Self.string(value))") }
        }
        if let created { entries.append("/CreationDate (\(Self.date(created)))") }
        if let modified { entries.append("/ModDate (\(Self.date(modified)))") }
        return "[ \(entries.joined(separator: " ")) /DOCINFO pdfmark"
    }

    /// The whole dictionary, producer included, for `PDFInfoUpdate`. It
    /// replaces Ghostscript's, so missing dates become `now` as Ghostscript's were.
    func entries(now: Date = Date()) -> [(key: String, value: String)] {
        var entries: [(key: String, value: String)] = []
        for (key, value) in [("Title", title), ("Author", author), ("Subject", subject),
                             ("Keywords", keywords), ("Creator", creator), ("Producer", producer)] {
            if let value { entries.append((key, Self.string(value))) }
        }
        entries.append(("CreationDate", "(\(Self.date(created ?? now)))"))
        entries.append(("ModDate", "(\(Self.date(modified ?? now)))"))
        return entries
    }

    /// UTF-16 with a byte order mark, in hex, so any character and any
    /// bracket or backslash in a title arrives intact.
    static func string(_ value: String) -> String {
        let hex = value.utf16.map { String(format: "%04X", $0) }.joined()
        return "<FEFF\(hex)>"
    }

    /// "D:20260830141206Z", in UTC.
    static func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return "D:\(formatter.string(from: date))Z"
    }
}
