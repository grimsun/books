import Foundation
import Hummingbird

/// OPDS 1.2 (Atom) at `/opds/v1.2/catalog`, for readers that only browse OPDS 1, such as KOReader.
/// Acquisition links list the original file first: KOReader opens EPUB, FB2 and PDF natively, and the
/// original's hash is what ties KOReader sync back to the library book.
enum OPDS1Routes {
    static let navigationType = "application/atom+xml;profile=opds-catalog;kind=navigation"
    static let acquisitionType = "application/atom+xml;profile=opds-catalog;kind=acquisition"
    static let pageSize = 50

    static func add(to router: Router<BooksContext>, services: ServerServices) {
        let opds = router.group("opds/v1.2").add(middleware: RequireUser(authenticator: services.authenticator))
        let store = services.store

        opds.get("catalog") { _, _ -> Response in
            let now = Date()
            var entries = [
                navigationEntry(id: "recent", title: "Recently added", href: "/opds/v1.2/books?sort=added", updated: now,
                                rel: "http://opds-spec.org/sort/new"),
                navigationEntry(id: "reading", title: "Continue reading", href: "/opds/v1.2/books?status=reading", updated: now),
                navigationEntry(id: "all", title: "All books", href: "/opds/v1.2/books", updated: now),
            ]
            let libraries = try await store.libraries()
            if libraries.count > 1 {
                entries += libraries.map {
                    navigationEntry(id: "library-" + $0.id, title: $0.name, href: "/opds/v1.2/books?library=\($0.id)", updated: now)
                }
            }
            return atom(feed(id: "urn:books:catalog", title: "Books", updated: now, links: rootLinks(self: "/opds/v1.2/catalog", type: navigationType),
                             entries: entries), type: navigationType)
        }

        opds.get("search.xml") { _, _ -> Response in
            let body = """
            <?xml version="1.0" encoding="UTF-8"?>
            <OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
            <ShortName>Books</ShortName><Description>Search the library</Description><InputEncoding>UTF-8</InputEncoding>
            <Url type="\(xml(acquisitionType))" template="/opds/v1.2/search?q={searchTerms}"/>
            </OpenSearchDescription>
            """
            return Response(status: .ok, headers: [.contentType: "application/opensearchdescription+xml"],
                            body: .init(byteBuffer: ByteBuffer(string: body)))
        }

        opds.get("books") { request, context -> Response in
            let parameters = request.uri.queryParameters
            var query = BookQuery()
            query.size = pageSize
            query.page = max((parameters.get("page").flatMap { Int($0) } ?? 1) - 1, 0)
            query.libraryID = parameters.get("library").map { String($0) }
            var title = "All books"
            if parameters.get("sort") == "added" {
                query.sort = .added
                query.ascending = false
                title = "Recently added"
            }
            if parameters.get("status") == "reading" {
                query.readStatus = .inProgress
                query.sort = .lastRead
                query.ascending = false
                title = "Continue reading"
            }
            var keep: [String: String] = [:]
            for key in ["sort", "status", "library"] { if let value = parameters.get(key) { keep[key] = String(value) } }
            return try await acquisitionFeed(title: title, path: "/opds/v1.2/books", keep: keep, query: query,
                                             context: context, store: store)
        }

        opds.get("search") { request, context -> Response in
            let text = request.uri.queryParameters.get("q").map { String($0) } ?? ""
            var query = BookQuery(search: text)
            query.size = pageSize
            query.page = max((request.uri.queryParameters.get("page").flatMap { Int($0) } ?? 1) - 1, 0)
            return try await acquisitionFeed(title: "Search: \(text)", path: "/opds/v1.2/search", keep: ["q": text],
                                             query: query, context: context, store: store)
        }
    }

    static func acquisitionFeed(title: String, path: String, keep: [String: String], query: BookQuery,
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
        var links = rootLinks(self: href(page: current), type: acquisitionType)
        if current > 1 { links.append(link(rel: "previous", href: href(page: current - 1), type: acquisitionType)) }
        if current < page.totalPages { links.append(link(rel: "next", href: href(page: current + 1), type: acquisitionType)) }
        let updated = page.books.map(\.updatedAt).max() ?? Date()
        let entries = page.books.map(bookEntry)
        let extra = "<opensearch:totalResults>\(page.total)</opensearch:totalResults><opensearch:itemsPerPage>\(page.size)</opensearch:itemsPerPage>"
        return atom(feed(id: "urn:books:" + href(page: current), title: title, updated: updated, links: links, entries: entries, extra: extra),
                    type: acquisitionType)
    }

    static func bookEntry(_ book: Book) -> String {
        let metadata = book.metadata
        var parts = [
            "<id>urn:books:\(xml(book.id))</id>",
            "<title>\(xml(metadata.title))</title>",
            "<updated>\(timestamp(book.updatedAt))</updated>",
        ]
        parts += metadata.authors.map { "<author><name>\(xml($0))</name></author>" }
        if let language = metadata.language { parts.append("<dc:language>\(xml(language))</dc:language>") }
        if let publisher = metadata.publisher { parts.append("<dc:publisher>\(xml(publisher))</dc:publisher>") }
        if let published = metadata.published { parts.append("<dc:issued>\(xml(published))</dc:issued>") }
        if let isbn = metadata.isbn { parts.append("<dc:identifier>urn:isbn:\(xml(isbn))</dc:identifier>") }
        parts += metadata.subjects.map { "<category term=\"\(xml($0))\" label=\"\(xml($0))\"/>" }
        if let summary = metadata.summary { parts.append("<summary type=\"text\">\(xml(summary))</summary>") }
        parts.append(link(rel: "http://opds-spec.org/acquisition", href: "/api/v1/books/\(book.id)/file", type: book.format.mediaType,
                          title: book.format.rawValue.uppercased()))
        if book.format.isFictionBook {
            parts.append(link(rel: "http://opds-spec.org/acquisition", href: "/api/v1/books/\(book.id)/file/epub",
                              type: "application/epub+zip", title: "EPUB"))
        }
        parts.append(link(rel: "http://opds-spec.org/image", href: "/api/v1/books/\(book.id)/thumbnail", type: "image/jpeg"))
        parts.append(link(rel: "http://opds-spec.org/image/thumbnail", href: "/api/v1/books/\(book.id)/thumbnail", type: "image/jpeg"))
        return "<entry>" + parts.joined() + "</entry>"
    }

    static func navigationEntry(id: String, title: String, href: String, updated: Date, rel: String = "subsection") -> String {
        "<entry><id>urn:books:nav:\(xml(id))</id><title>\(xml(title))</title><updated>\(timestamp(updated))</updated>"
            + "<content type=\"text\">\(xml(title))</content>" + link(rel: rel, href: href, type: acquisitionType) + "</entry>"
    }

    static func rootLinks(self href: String, type: String) -> [String] {
        [link(rel: "self", href: href, type: type),
         link(rel: "start", href: "/opds/v1.2/catalog", type: navigationType),
         link(rel: "search", href: "/opds/v1.2/search.xml", type: "application/opensearchdescription+xml")]
    }

    static func feed(id: String, title: String, updated: Date, links: [String], entries: [String], extra: String = "") -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:dc="http://purl.org/dc/terms/" \
        xmlns:opds="http://opds-spec.org/2010/catalog" xmlns:opensearch="http://a9.com/-/spec/opensearch/1.1/">
        <id>\(xml(id))</id><title>\(xml(title))</title><updated>\(timestamp(updated))</updated>
        <author><name>Books</name></author>\(extra)
        \(links.joined())
        \(entries.joined(separator: "\n"))
        </feed>
        """
    }

    static func link(rel: String, href: String, type: String, title: String? = nil) -> String {
        "<link rel=\"\(xml(rel))\" href=\"\(xml(href))\" type=\"\(xml(type))\"" + (title.map { " title=\"\(xml($0))\"" } ?? "") + "/>"
    }

    static func atom(_ body: String, type: String) -> Response {
        Response(status: .ok, headers: [.contentType: type], body: .init(byteBuffer: ByteBuffer(string: body)))
    }

    static func timestamp(_ date: Date) -> String { date.formatted(.iso8601) }

    /// Escapes for XML, dropping control characters that XML 1.0 forbids (PDF metadata has them).
    static func xml(_ text: String) -> String {
        let allowed = String(text.unicodeScalars.filter { $0.value >= 0x20 || $0 == "\t" || $0 == "\n" || $0 == "\r" }.map(Character.init))
        return FictionBook.Renderer.escape(allowed)
    }
}
