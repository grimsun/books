import Foundation
import Hummingbird

// Response bodies shaped like Komga's (https://komga.org), so Komga-aware clients feel at home,
// with additions where a plain-books library needs them (`files`, `readProgress.totalProgression`).

struct UserDTO: ResponseEncodable {
    let id: String
    let username: String
    let roles: [String]

    init(_ user: User) {
        id = user.id
        username = user.username
        roles = user.isAdmin ? ["ADMIN", "USER"] : ["USER"]
    }
}

struct SessionDTO: ResponseEncodable {
    let token: String
    let user: UserDTO
}

struct LibraryDTO: ResponseEncodable {
    let id: String
    let name: String
}

struct AuthorDTO: Codable, Sendable {
    let name: String
    let role: String
}

struct BookMetadataDTO: Codable, Sendable {
    let title: String
    let subtitle: String?
    let summary: String?
    let authors: [AuthorDTO]
    let language: String?
    let publisher: String?
    let releaseDate: String?
    let isbn: String?
    let series: String?
    let seriesIndex: Double?
    let tags: [String]
}

struct MediaDTO: Codable, Sendable {
    let status: String
    let mediaType: String
    let mediaProfile: String
    let pagesCount: Int?
}

struct ReadProgressDTO: Codable, Sendable {
    let completed: Bool
    /// 0...1 through the book.
    let totalProgression: Double
    let readDate: Date
    let deviceId: String?
    let deviceName: String?
}

struct BookFileDTO: Codable, Sendable {
    /// `original`, or `epub` for the file a Readium client should open.
    let rel: String
    let href: String
    let mediaType: String
}

struct BookDTO: ResponseEncodable, Sendable {
    let id: String
    let libraryId: String
    let name: String
    let url: String
    let created: Date
    let lastModified: Date
    let fileLastModified: Date
    let sizeBytes: Int64
    let size: String
    let fileHash: String
    let metadata: BookMetadataDTO
    let media: MediaDTO
    let readProgress: ReadProgressDTO?
    let files: [BookFileDTO]

    init(_ book: Book, position: ReadingPosition?) {
        id = book.id
        libraryId = book.libraryID
        name = book.metadata.title
        url = book.relativePath
        created = book.addedAt
        lastModified = book.updatedAt
        fileLastModified = book.fileModified
        sizeBytes = book.sizeBytes
        size = ByteCountFormatter.string(fromByteCount: book.sizeBytes, countStyle: .file)
        fileHash = book.koreaderHash
        let metadata = book.metadata
        self.metadata = BookMetadataDTO(
            title: metadata.title, subtitle: metadata.subtitle, summary: metadata.summary,
            authors: metadata.authors.map { AuthorDTO(name: $0, role: "writer") }, language: metadata.language,
            publisher: metadata.publisher, releaseDate: metadata.published, isbn: metadata.isbn,
            series: metadata.series, seriesIndex: metadata.seriesIndex, tags: metadata.subjects)
        media = MediaDTO(status: "READY", mediaType: book.format.mediaType, mediaProfile: book.format.mediaProfile,
                         pagesCount: metadata.pageCount)
        readProgress = position.map {
            ReadProgressDTO(completed: $0.completed, totalProgression: $0.progression, readDate: $0.modified,
                            deviceId: $0.deviceID, deviceName: $0.deviceName)
        }
        var files = [BookFileDTO(rel: "original", href: "/api/v1/books/\(book.id)/file", mediaType: book.format.mediaType)]
        if book.format != .pdf {
            files.append(BookFileDTO(rel: "epub", href: "/api/v1/books/\(book.id)/file/epub", mediaType: "application/epub+zip"))
        }
        self.files = files
    }
}

/// Komga's `Page<T>`, trimmed to what clients use.
struct PageDTO<Item: Encodable & Sendable>: ResponseEncodable, Sendable {
    let content: [Item]
    let number: Int
    let size: Int
    let numberOfElements: Int
    let totalElements: Int
    let totalPages: Int
    let first: Bool
    let last: Bool
    let empty: Bool

    init(content: [Item], page: Int, size: Int, total: Int) {
        self.content = content
        number = page
        self.size = size
        numberOfElements = content.count
        totalElements = total
        totalPages = size > 0 ? (total + size - 1) / size : 0
        first = page == 0
        last = (page + 1) * size >= total
        empty = content.isEmpty
    }
}

/// OPDS Progression / Readium progression document.
struct ProgressionDTO: Codable, ResponseEncodable, Sendable {
    struct Device: Codable, Sendable {
        let id: String?
        let name: String?
    }

    let modified: Date?
    let device: Device?
    let locator: JSONValue
}

/// An author or series in `/api/v1/authors` and `/api/v1/series`. List its books with
/// `/api/v1/books?author=` or `?series=` and the same name.
struct BookGroupDTO: ResponseEncodable {
    let name: String
    let booksCount: Int
    /// The first book (by series order, then title), whose thumbnail can stand for the group.
    let coverBookId: String

    init(_ group: BookGroup) {
        name = group.name
        booksCount = group.bookCount
        coverBookId = group.coverBookID
    }
}

struct HealthDTO: ResponseEncodable {
    let status: String
    let version: String
}
