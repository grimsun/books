import Foundation

enum BookFormat: String, Codable, Sendable, CaseIterable {
    case epub
    case pdf
    case fb2
    case fb2zip

    init?(fileName: String) {
        let name = fileName.lowercased()
        if name.hasSuffix(".fb2.zip") { self = .fb2zip }
        else if name.hasSuffix(".epub") { self = .epub }
        else if name.hasSuffix(".pdf") { self = .pdf }
        else if name.hasSuffix(".fb2") { self = .fb2 }
        else { return nil }
    }

    /// The type of the original file.
    var mediaType: String {
        switch self {
        case .epub: return "application/epub+zip"
        case .pdf: return "application/pdf"
        case .fb2: return "application/x-fictionbook+xml"
        case .fb2zip: return "application/x-zip-compressed-fb2"
        }
    }

    /// FictionBook files are served to Readium clients as converted EPUBs.
    var isFictionBook: Bool { self == .fb2 || self == .fb2zip }

    /// Komga's media profile: what kind of reader a client needs.
    var mediaProfile: String { self == .pdf ? "PDF" : "EPUB" }
}

struct BookMetadata: Codable, Sendable, Equatable {
    var title: String
    var subtitle: String?
    var authors: [String] = []
    var language: String?
    var summary: String?
    var publisher: String?
    /// As found in the file: a year, or an ISO date.
    var published: String?
    var isbn: String?
    var series: String?
    var seriesIndex: Double?
    var subjects: [String] = []
    var pageCount: Int?
}

struct Library: Sendable, Equatable {
    let id: String
    var name: String
    var root: URL
}

struct Book: Sendable, Equatable {
    let id: String
    var libraryID: String
    var relativePath: String
    var format: BookFormat
    var sizeBytes: Int64
    var fileModified: Date
    var metadata: BookMetadata
    /// KOReader's partial MD5, which KOReader and Readest use to name the document when syncing.
    var koreaderHash: String
    var addedAt: Date
    var updatedAt: Date

    var fileName: String { (relativePath as NSString).lastPathComponent }
}

struct User: Sendable, Equatable {
    let id: String
    let username: String
    let isAdmin: Bool
}

/// A Readium position, written by the app or any OPDS Progression client.
/// A highlight, underline or note in a book. `id` comes from the client, so offline edits can sync later.
struct Annotation: Sendable, Equatable {
    let id: String
    let userID: String
    let bookID: String
    /// The Readium Locator as the client sent it; nil once deleted.
    var locator: Data?
    /// 0...1 through the book, from the locator, for ordering.
    var progression: Double
    var style: String?
    var color: String?
    var note: String?
    let created: Date
    var modified: Date
    var deleted: Bool
    var deviceID: String?
    var deviceName: String?
    /// When the server received this version; what `since` queries compare against.
    var serverUpdated: Date
}

struct ReadingPosition: Sendable, Equatable {
    let bookID: String
    let userID: String
    /// The Readium Locator, stored as the client sent it.
    var locator: Data?
    /// 0...1 through the whole book.
    var progression: Double
    var completed: Bool
    var deviceID: String?
    var deviceName: String?
    var modified: Date
}

/// A KOReader sync record. `document` is KOReader's partial MD5 (or a filename hash).
struct KOReaderPosition: Sendable, Equatable, Codable {
    var document: String
    var progress: String
    var percentage: Double
    var device: String
    var deviceID: String
    var timestamp: Int64
}

enum ReadStatus: String, Sendable, CaseIterable {
    case unread = "UNREAD"
    case inProgress = "IN_PROGRESS"
    case read = "READ"
}

struct BookQuery: Sendable, Equatable {
    enum Sort: String, Sendable {
        case title, added, lastRead, seriesIndex
    }

    var libraryID: String?
    var search: String?
    /// Exact author name, as `authors()` lists it.
    var author: String?
    /// Exact series name, as `series()` lists it.
    var series: String?
    var readStatus: ReadStatus?
    var sort: Sort = .title
    var ascending = true
    var page = 0
    var size = 50
}

/// An author or series with how many books it has; for series, the first book's id gives the cover.
struct BookGroup: Sendable, Equatable {
    let name: String
    let bookCount: Int
    let coverBookID: String
}

struct BookPage: Sendable {
    let books: [Book]
    let positions: [String: ReadingPosition]
    let total: Int
    let page: Int
    let size: Int

    var totalPages: Int { size > 0 ? (total + size - 1) / size : 0 }
}
