import Foundation

// The home books server (server/ in this repo): wire types and the app-side values made from them.

/// A signed-in session on one server. The token lives in the Keychain in the app.
nonisolated struct BooksServerSession: Codable, Equatable, Sendable {
    let baseURL: URL
    let username: String
    let token: String
}

nonisolated protocol BooksServerSessionStore: Sendable {
    func load() -> BooksServerSession?
    func save(_ session: BooksServerSession?)
}

nonisolated final class InMemoryBooksServerSessionStore: BooksServerSessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var session: BooksServerSession?

    init(_ session: BooksServerSession? = nil) { self.session = session }

    func load() -> BooksServerSession? { lock.withLock { session } }
    func save(_ session: BooksServerSession?) { lock.withLock { self.session = session } }
}

nonisolated struct ServerHealth: Decodable, Equatable, Sendable {
    let status: String
    let version: String
}

nonisolated struct ServerUser: Decodable, Equatable, Sendable {
    let id: String
    let username: String
    let roles: [String]

    var isAdmin: Bool { roles.contains("ADMIN") }
}

nonisolated struct ServerLibrary: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

nonisolated struct ServerReadProgress: Codable, Hashable, Sendable {
    let completed: Bool
    /// 0...1 through the book.
    let totalProgression: Double
    let readDate: Date
    let deviceId: String?
    let deviceName: String?
}

/// A book on the server, as the screens use it.
nonisolated struct RemoteBook: Identifiable, Hashable, Sendable {
    var id: String { book.id }
    let book: Book
    let progress: ServerReadProgress?

    var serverID: String { book.server?.serverID ?? "" }
}

nonisolated struct ServerPage<Item: Sendable>: Sendable {
    let items: [Item]
    let page: Int
    let totalItems: Int
    let totalPages: Int
    let isLast: Bool
}

/// A reading position as OPDS Progression stores it.
nonisolated struct ServerProgression: Equatable, Sendable {
    let modified: Date
    let deviceID: String?
    let deviceName: String?
    /// The Readium `Locator` as JSON (Readium's `Locator.jsonString`), stored by the server as sent.
    let locatorJSON: String
    /// `locations.totalProgression` from the locator, when present.
    let totalProgression: Double?
}

nonisolated struct ServerBookQuery: Equatable, Sendable {
    enum ReadStatus: String, Sendable { case unread = "UNREAD", inProgress = "IN_PROGRESS", read = "READ" }
    enum Sort: String, Sendable {
        case title = "metadata.title", added = "created", lastRead = "readProgress.readDate"
        /// Series order; use with `series`.
        case seriesIndex = "metadata.numberSort"
    }

    var search: String?
    var libraryID: String?
    /// An author's name exactly as `authors()` lists it.
    var author: String?
    /// A series name exactly as `series()` lists it.
    var series: String?
    var readStatus: ReadStatus?
    var sort: Sort = .title
    var ascending = true
    var page = 0
    var size = 50

    static let continueReading = ServerBookQuery(readStatus: .inProgress, sort: .lastRead, ascending: false, size: 20)
    static let recentlyAdded = ServerBookQuery(sort: .added, ascending: false, size: 20)

    static func books(by author: String) -> ServerBookQuery { ServerBookQuery(author: author, size: 200) }
    static func books(inSeries series: String) -> ServerBookQuery {
        ServerBookQuery(series: series, sort: .seriesIndex, size: 200)
    }

    var queryItems: [URLQueryItem] {
        var items = [
            URLQueryItem(name: "sort", value: sort.rawValue + (ascending ? ",asc" : ",desc")),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "size", value: String(size)),
        ]
        if let search = search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            items.append(URLQueryItem(name: "search", value: search))
        }
        if let libraryID { items.append(URLQueryItem(name: "library_id", value: libraryID)) }
        if let author { items.append(URLQueryItem(name: "author", value: author)) }
        if let series { items.append(URLQueryItem(name: "series", value: series)) }
        if let readStatus { items.append(URLQueryItem(name: "read_status", value: readStatus.rawValue)) }
        return items
    }
}

/// An author or series on the home library. List its books with `ServerBookQuery.books(by:)` or
/// `.books(inSeries:)`.
nonisolated struct ServerBookGroup: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let bookCount: Int
    /// The first book's cover (series order, then title).
    let coverURL: URL?
}

nonisolated struct ServerBookGroupDTO: Decodable, Sendable {
    let name: String
    let booksCount: Int
    let coverBookId: String

    func group(baseURL: URL) -> ServerBookGroup {
        ServerBookGroup(name: name, bookCount: booksCount,
                        coverURL: baseURL.appendingPathComponent("api/v1/books/\(coverBookId)/thumbnail"))
    }
}

/// One pull of annotation changes. Keep `serverTime` and pass it as the next `since`.
nonisolated struct ServerAnnotationChanges: Equatable, Sendable {
    let annotations: [BookAnnotation]
    let serverTime: String
}

nonisolated enum AnnotationPushResult: Equatable, Sendable {
    /// Stored; carries what the server now has.
    case saved(BookAnnotation)
    /// Another device changed it later; carries the server's copy, which should replace the local one.
    case newerOnServer(BookAnnotation)
}

nonisolated enum BooksServerError: LocalizedError, Equatable, Sendable {
    case invalidServerURL
    case notSignedIn
    case invalidCredentials
    case unreachable
    case notFound
    case forbidden
    /// The server already has a newer reading position; fetch it before writing again.
    case newerProgressionOnServer
    case invalidLocator
    case invalidResponse
    case server(status: Int, message: String?)

    var errorDescription: String? {
        switch self {
        case .invalidServerURL: return "Enter the server's address, like http://192.168.1.57:7080."
        case .notSignedIn: return "Sign in to your home library to continue."
        case .invalidCredentials: return "That username and password didn't work."
        case .unreachable: return "Can't reach your home library. Check that you're on the home network."
        case .notFound: return "This book is no longer in your library."
        case .forbidden: return "Your account isn't allowed to do that."
        case .newerProgressionOnServer: return "You've read further on another device."
        case .invalidLocator: return "This reading position couldn't be saved."
        case .invalidResponse: return "Your home library sent an unexpected response."
        case let .server(status, message): return message ?? "Your home library returned an error (\(status))."
        }
    }
}

// MARK: Wire format (Komga-shaped)

nonisolated struct ServerBookDTO: Decodable, Sendable {
    struct Metadata: Decodable, Sendable {
        struct Author: Decodable, Sendable { let name: String; let role: String? }
        let title: String
        let subtitle: String?
        let summary: String?
        let authors: [Author]
        let language: String?
        let publisher: String?
        let releaseDate: String?
        let isbn: String?
        let series: String?
        let seriesIndex: Double?
        let tags: [String]?
    }

    struct Media: Decodable, Sendable {
        let mediaType: String
        let mediaProfile: String
        let pagesCount: Int?
    }

    let id: String
    let created: Date?
    let fileLastModified: Date?
    let sizeBytes: Int64
    let metadata: Metadata
    let media: Media
    let readProgress: ServerReadProgress?
    let files: [ServerBookInfo.File]

    func remoteBook(baseURL: URL) -> RemoteBook {
        var coverURL = baseURL.appendingPathComponent("api/v1/books/\(id)/thumbnail")
        if let modified = fileLastModified {
            // A changed file gets a new cover URL, so caches never show a stale cover.
            coverURL = URL(string: coverURL.absoluteString + "?v=\(Int64(modified.timeIntervalSince1970))") ?? coverURL
        }
        let digits = (metadata.isbn ?? "").filter { $0.isNumber || $0 == "X" }
        let year = metadata.releaseDate.flatMap { Int($0.prefix(4)) }
        let book = Book(
            id: "server:" + id,
            title: metadata.title,
            subtitle: metadata.subtitle,
            authors: metadata.authors.filter { ($0.role ?? "writer") == "writer" }.map { Author(id: "name:" + $0.name, name: $0.name) },
            genres: GenreCatalog.genres(for: metadata.tags ?? []),
            description: metadata.summary,
            coverURL: coverURL,
            pageCount: media.pagesCount,
            publicationYear: year,
            isbn10: digits.count == 10 ? digits : nil,
            isbn13: digits.count == 13 ? digits : nil,
            server: ServerBookInfo(
                serverID: id, mediaProfile: ServerBookInfo.MediaProfile(rawValue: media.mediaProfile) ?? .epub,
                mediaType: media.mediaType, sizeBytes: sizeBytes, files: files, language: metadata.language,
                series: metadata.series, seriesIndex: metadata.seriesIndex, addedAt: created,
                tags: metadata.tags ?? []))
        return RemoteBook(book: book, progress: readProgress)
    }
}

nonisolated struct ServerPageDTO<Item: Decodable & Sendable>: Decodable, Sendable {
    let content: [Item]
    let number: Int
    let totalElements: Int
    let totalPages: Int
    let last: Bool
}
