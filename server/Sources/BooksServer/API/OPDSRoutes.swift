import Foundation
import Hummingbird

/// OPDS 2.0 catalog (https://drafts.opds.io/opds-2.0) at `/opds/v2/catalog`, with HTTP Basic auth.
/// Publications link to OPDS Progression, so Readium-based readers sync positions with the app.
enum OPDSRoutes {
    static let feedType = "application/opds+json"
    static let publicationType = "application/opds-publication+json"
    static let progressionRel = "http://www.cantook.com/api/progression"
    static let pageSize = 50

    struct Link: Encodable {
        var rel: String?
        var href: String
        var type: String?
        var title: String?
        var templated: Bool?
    }

    struct Contributor: Encodable { let name: String }

    struct SeriesEntry: Encodable {
        let name: String
        let position: Double?
    }

    struct BelongsTo: Encodable { let series: [SeriesEntry] }

    struct PublicationMetadata: Encodable {
        let type = "http://schema.org/Book"
        let identifier: String
        let title: String
        let subtitle: String?
        let author: [Contributor]
        let language: String?
        let publisher: String?
        let published: String?
        let description: String?
        let modified: Date
        let numberOfPages: Int?
        let belongsTo: BelongsTo?

        enum CodingKeys: String, CodingKey {
            case type = "@type"
            case identifier, title, subtitle, author, language, publisher, published, description, modified,
                 numberOfPages, belongsTo
        }
    }

    struct Publication: Encodable {
        let metadata: PublicationMetadata
        let links: [Link]
        let images: [Link]
    }

    struct FeedMetadata: Encodable {
        let title: String
        var numberOfItems: Int?
        var itemsPerPage: Int?
        var currentPage: Int?
    }

    struct Feed: Encodable {
        let metadata: FeedMetadata
        let links: [Link]
        var navigation: [Link]?
        var publications: [Publication]?
    }

    static func add(to router: Router<BooksContext>, services: ServerServices) {
        let opds = router.group("opds/v2").add(middleware: RequireUser(authenticator: services.authenticator))
        let store = services.store

        opds.get("catalog") { _, context -> Response in
            var navigation = [
                Link(rel: "http://opds-spec.org/sort/new", href: "/opds/v2/books?sort=added", type: feedType, title: "Recently added"),
                Link(href: "/opds/v2/books?status=reading", type: feedType, title: "Continue reading"),
                Link(href: "/opds/v2/books", type: feedType, title: "All books"),
            ]
            let libraries = try await store.libraries()
            if libraries.count > 1 {
                navigation += libraries.map { Link(href: "/opds/v2/books?library=\($0.id)", type: feedType, title: $0.name) }
            }
            return try respond(Feed(metadata: FeedMetadata(title: "Books"), links: rootLinks(self: "/opds/v2/catalog"),
                                    navigation: navigation), type: feedType, context: context)
        }

        opds.get("books") { request, context -> Response in
            let parameters = request.uri.queryParameters
            var query = BookQuery()
            query.size = pageSize
            query.page = max((parameters.get("page").flatMap { Int($0) } ?? 1) - 1, 0)
            query.libraryID = parameters.get("library").map { String($0) }
            var title = "All books"
            switch parameters.get("sort") {
            case "added":
                query.sort = .added
                query.ascending = false
                title = "Recently added"
            default: break
            }
            if parameters.get("status") == "reading" {
                query.readStatus = .inProgress
                query.sort = .lastRead
                query.ascending = false
                title = "Continue reading"
            }
            var keep: [String: String] = [:]
            for key in ["sort", "status", "library"] { if let value = parameters.get(key) { keep[key] = String(value) } }
            return try await feed(title: title, path: "/opds/v2/books", keep: keep, query: query, request: request,
                                  context: context, store: store)
        }

        opds.get("search") { request, context -> Response in
            let text = request.uri.queryParameters.get("query").map { String($0) } ?? ""
            var query = BookQuery(search: text)
            query.size = pageSize
            query.page = max((request.uri.queryParameters.get("page").flatMap { Int($0) } ?? 1) - 1, 0)
            return try await feed(title: "Search: \(text)", path: "/opds/v2/search", keep: ["query": text], query: query,
                                  request: request, context: context, store: store)
        }

        opds.get("publications/:bookID") { _, context -> Response in
            let book = try await APIRoutes.requireBook(context, store)
            return try respond(publication(book), type: publicationType, context: context)
        }
    }

    static func feed(title: String, path: String, keep: [String: String], query: BookQuery, request: Request,
                     context: BooksContext, store: LibraryStore) async throws -> Response {
        let user = try context.requireUser()
        let page = try await store.books(matching: query, for: user.id)
        func href(page number: Int) -> String {
            var items = keep.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            if number > 1 { items.append(URLQueryItem(name: "page", value: String(number))) }
            var components = URLComponents()
            components.path = path
            components.queryItems = items.isEmpty ? nil : items
            return components.string ?? path
        }
        let current = page.page + 1
        var links = rootLinks(self: href(page: current))
        links.append(Link(rel: "first", href: href(page: 1), type: feedType))
        if current > 1 { links.append(Link(rel: "previous", href: href(page: current - 1), type: feedType)) }
        if current < page.totalPages { links.append(Link(rel: "next", href: href(page: current + 1), type: feedType)) }
        if page.totalPages > 0 { links.append(Link(rel: "last", href: href(page: page.totalPages), type: feedType)) }
        let feed = Feed(metadata: FeedMetadata(title: title, numberOfItems: page.total, itemsPerPage: page.size, currentPage: current),
                        links: links, publications: page.books.map(publication))
        return try respond(feed, type: feedType, context: context)
    }

    static func publication(_ book: Book) -> Publication {
        let metadata = book.metadata
        var links = [Link(rel: "self", href: "/opds/v2/publications/\(book.id)", type: publicationType)]
        // The original first: readers that open it natively (KOReader, Readest) then sync by the library file's hash.
        links.append(Link(rel: "http://opds-spec.org/acquisition", href: "/api/v1/books/\(book.id)/file", type: book.format.mediaType))
        if book.format.isFictionBook {
            links.append(Link(rel: "http://opds-spec.org/acquisition", href: "/api/v1/books/\(book.id)/file/epub",
                              type: "application/epub+zip"))
        }
        links.append(Link(rel: progressionRel, href: "/api/v1/books/\(book.id)/progression",
                          type: "application/vnd.readium.progression+json"))
        return Publication(
            metadata: PublicationMetadata(
                identifier: metadata.isbn.map { "urn:isbn:" + $0 } ?? "urn:books:" + book.id,
                title: metadata.title, subtitle: metadata.subtitle, author: metadata.authors.map(Contributor.init),
                language: metadata.language, publisher: metadata.publisher, published: metadata.published,
                description: metadata.summary, modified: book.updatedAt, numberOfPages: metadata.pageCount,
                belongsTo: metadata.series.map { BelongsTo(series: [SeriesEntry(name: $0, position: metadata.seriesIndex)]) }),
            links: links,
            images: [Link(href: "/api/v1/books/\(book.id)/thumbnail", type: "image/jpeg")])
    }

    static func rootLinks(self href: String) -> [Link] {
        [Link(rel: "self", href: href, type: feedType),
         Link(rel: "start", href: "/opds/v2/catalog", type: feedType),
         Link(rel: "search", href: "/opds/v2/search{?query}", type: feedType, templated: true)]
    }

    static func respond(_ value: some Encodable, type: String, context: BooksContext) throws -> Response {
        let data = try context.responseEncoder.encode(value)
        return Response(status: .ok, headers: [.contentType: type], body: .init(byteBuffer: ByteBuffer(bytes: data)))
    }
}
