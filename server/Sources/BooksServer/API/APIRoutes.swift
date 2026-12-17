import Foundation
import Hummingbird

/// Shared services the routes use.
struct ServerServices: Sendable {
    let store: LibraryStore
    let authenticator: Authenticator
    let assets: BookAssets
    let scanner: LibraryScanner
}

enum APIRoutes {
    static func add(to router: Router<BooksContext>, services: ServerServices) {
        router.get("healthz") { _, _ in HealthDTO(status: "ok", version: serverVersion) }

        let api = router.group("api").add(middleware: RequireUser(authenticator: services.authenticator))
        let store = services.store

        // Sessions and users
        api.post("v1/sessions") { request, context -> SessionDTO in
            struct Body: Decodable { let deviceName: String? }
            let user = try context.requireUser()
            let body = try? await request.decode(as: Body.self, context: context)
            let token = try await services.authenticator.createSession(for: user, deviceName: body?.deviceName)
            return SessionDTO(token: token, user: UserDTO(user))
        }
        api.delete("v1/sessions/current") { request, _ -> HTTPResponse.Status in
            if let token = Authenticator.bearerToken(request) { try await services.authenticator.deleteSession(token: token) }
            return .noContent
        }
        api.get("v2/users/me") { _, context in UserDTO(try context.requireUser()) }

        // Libraries
        api.get("v1/libraries") { _, _ in
            try await store.libraries().map { LibraryDTO(id: $0.id, name: $0.name) }
        }
        api.post("v1/libraries/:libraryID/scan") { _, context -> HTTPResponse.Status in
            guard try context.requireUser().isAdmin else { throw HTTPError(.forbidden) }
            guard let library = try await store.library(id: context.parameters.require("libraryID")) else {
                throw HTTPError(.notFound)
            }
            let scanner = services.scanner
            Task { _ = try? await scanner.scan(library) }
            return .accepted
        }

        // Authors and series
        api.get("v1/authors") { request, _ -> [BookGroupDTO] in
            let parameters = request.uri.queryParameters
            return try await store.authors(libraryID: parameters.get("library_id").map { String($0) },
                                           search: parameters.get("search").map { String($0) }).map(BookGroupDTO.init)
        }
        api.get("v1/series") { request, _ -> [BookGroupDTO] in
            let parameters = request.uri.queryParameters
            return try await store.series(libraryID: parameters.get("library_id").map { String($0) },
                                          search: parameters.get("search").map { String($0) }).map(BookGroupDTO.init)
        }

        // Books
        api.get("v1/books") { request, context -> PageDTO<BookDTO> in
            let user = try context.requireUser()
            let query = try bookQuery(request)
            let page = try await store.books(matching: query, for: user.id)
            return PageDTO(content: page.books.map { BookDTO($0, position: page.positions[$0.id]) },
                           page: page.page, size: page.size, total: page.total)
        }
        api.get("v1/books/:bookID") { _, context -> BookDTO in
            let user = try context.requireUser()
            let book = try await requireBook(context, store)
            return BookDTO(book, position: try await store.position(bookID: book.id, userID: user.id))
        }
        api.get("v1/books/:bookID/thumbnail") { request, context -> Response in
            let book = try await requireBook(context, store)
            guard let library = try await store.library(id: book.libraryID),
                  let cover = try await services.assets.cover(for: book, in: library) else { throw HTTPError(.notFound) }
            let etag = "\"\(cover.etag)\""
            var headers: HTTPFields = [.eTag: etag, .cacheControl: "private, max-age=86400"]
            if request.headers[.ifNoneMatch] == etag { return Response(status: .notModified, headers: headers) }
            headers[.contentType] = cover.mediaType
            return try await FileResponse.make(path: cover.url.path, headers: headers, request: request, context: context)
        }
        api.get("v1/books/:bookID/file") { request, context -> Response in
            let book = try await requireBook(context, store)
            guard let library = try await store.library(id: book.libraryID) else { throw HTTPError(.notFound) }
            let headers: HTTPFields = [
                .contentType: book.format.mediaType,
                .contentDisposition: FileResponse.attachment(book.fileName),
            ]
            return try await FileResponse.make(path: library.root.appendingPathComponent(book.relativePath).path,
                                               headers: headers, request: request, context: context)
        }
        api.get("v1/books/:bookID/file/epub") { request, context -> Response in
            let book = try await requireBook(context, store)
            guard let library = try await store.library(id: book.libraryID) else { throw HTTPError(.notFound) }
            guard let epub = try await services.assets.readerEPUB(for: book, in: library) else {
                throw HTTPError(.notFound, message: "This book has no EPUB version")
            }
            let name = (book.fileName as NSString).deletingPathExtension.replacingOccurrences(of: ".fb2", with: "") + ".epub"
            let headers: HTTPFields = [.contentType: "application/epub+zip", .contentDisposition: FileResponse.attachment(name)]
            return try await FileResponse.make(path: epub.path, headers: headers, request: request, context: context)
        }

        // Reading progress
        api.get("v1/books/:bookID/progression") { _, context -> Response in
            let user = try context.requireUser()
            let book = try await requireBook(context, store)
            guard let position = try await store.position(bookID: book.id, userID: user.id),
                  let locatorData = position.locator,
                  let locator = try? JSONDecoder().decode(JSONValue.self, from: locatorData) else {
                throw HTTPError(.notFound)
            }
            let body = ProgressionDTO(modified: position.modified,
                                      device: ProgressionDTO.Device(id: position.deviceID, name: position.deviceName),
                                      locator: locator)
            let data = try context.responseEncoder.encode(body)
            return Response(status: .ok, headers: [.contentType: "application/vnd.readium.progression+json"],
                            body: .init(byteBuffer: ByteBuffer(bytes: data)))
        }
        api.put("v1/books/:bookID/progression") { request, context -> HTTPResponse.Status in
            let user = try context.requireUser()
            let book = try await requireBook(context, store)
            let body = try await request.decode(as: ProgressionDTO.self, context: context)
            let modified = body.modified ?? Date()
            if let existing = try await store.position(bookID: book.id, userID: user.id),
               existing.modified.timeIntervalSince(modified) > 0.001 {
                throw HTTPError(.conflict, message: "A newer position is already saved")
            }
            let locations = body.locator["locations"]
            let progression = min(max(locations?["totalProgression"]?.double ?? locations?["progression"]?.double ?? 0, 0), 1)
            try await store.savePosition(ReadingPosition(
                bookID: book.id, userID: user.id, locator: try JSONEncoder().encode(body.locator),
                progression: progression, completed: progression >= 0.999,
                deviceID: body.device?.id, deviceName: body.device?.name, modified: modified))
            return .noContent
        }
        api.patch("v1/books/:bookID/read-progress") { request, context -> HTTPResponse.Status in
            struct Body: Decodable { let completed: Bool }
            let user = try context.requireUser()
            let book = try await requireBook(context, store)
            let body = try await request.decode(as: Body.self, context: context)
            if body.completed {
                var position = try await store.position(bookID: book.id, userID: user.id)
                    ?? ReadingPosition(bookID: book.id, userID: user.id, locator: nil, progression: 1, completed: true,
                                       deviceID: nil, deviceName: nil, modified: Date())
                position.progression = 1
                position.completed = true
                position.modified = Date()
                try await store.savePosition(position)
            } else {
                try await store.deletePosition(bookID: book.id, userID: user.id)
            }
            return .noContent
        }
        api.delete("v1/books/:bookID/read-progress") { _, context -> HTTPResponse.Status in
            let user = try context.requireUser()
            try await store.deletePosition(bookID: try await requireBook(context, store).id, userID: user.id)
            return .noContent
        }
    }

    static func requireBook(_ context: BooksContext, _ store: LibraryStore) async throws -> Book {
        guard let book = try await store.book(id: context.parameters.require("bookID")) else { throw HTTPError(.notFound) }
        return book
    }

    /// Komga-style query: `search`, `library_id`, `author`, `series`, `read_status` (comma list, first wins),
    /// `sort=field,dir` (`metadata.title`, `created`, `readProgress.readDate`, `metadata.numberSort`), `page`, `size`.
    static func bookQuery(_ request: Request) throws -> BookQuery {
        let parameters = request.uri.queryParameters
        var query = BookQuery()
        query.search = parameters.get("search").map { String($0) }
        query.libraryID = parameters.get("library_id").map { String($0) }
        query.author = parameters.get("author").map { String($0) }
        query.series = parameters.get("series").map { String($0) }
        if let status = parameters.get("read_status") {
            let first = status.split(separator: ",").first.map(String.init) ?? ""
            guard let readStatus = ReadStatus(rawValue: first) else { throw HTTPError(.badRequest, message: "Unknown read_status") }
            query.readStatus = readStatus
        }
        if let sort = parameters.get("sort") {
            let parts = sort.split(separator: ",")
            switch parts.first {
            case "metadata.title", "name", "title": query.sort = .title
            case "created", "createdDate": query.sort = .added
            case "readProgress.readDate", "readProgress.lastModified": query.sort = .lastRead
            case "metadata.numberSort", "seriesIndex": query.sort = .seriesIndex
            default: throw HTTPError(.badRequest, message: "Unknown sort")
            }
            query.ascending = parts.count < 2 || parts[1].lowercased() != "desc"
        }
        query.page = parameters.get("page").flatMap { Int($0) } ?? 0
        query.size = min(parameters.get("size").flatMap { Int($0) } ?? 50, 500)
        return query
    }
}
