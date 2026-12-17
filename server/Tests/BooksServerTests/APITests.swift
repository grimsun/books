import Foundation
import Hummingbird
import HummingbirdTesting
import Logging
import Testing
import ServiceLifecycleTestKit
@testable import BooksServer

/// A server over a temporary library with an EPUB, an FB2 and a PDF, and one user.
struct TestServer {
    let directory: URL
    let libraryRoot: URL
    let configuration: ServerConfiguration
    let router: Router<BooksContext>
    let services: ServerServices
    static let basic = "Basic " + Data("vlad:correct horse".utf8).base64EncodedString()

    static func make() async throws -> TestServer {
        let directory = try Fixtures.temporaryDirectory()
        let root = directory.appendingPathComponent("Books")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Fiction"), withIntermediateDirectories: true)
        try Fixtures.epub().write(to: root.appendingPathComponent("Fiction/Herbert, Frank - Dune.epub"))
        try Fixtures.fb2(encoding: .windowsCP1251, encodingName: "windows-1251")
            .write(to: root.appendingPathComponent("Гладуэлл М. - Гении и аутсайдеры - 2009.fb2"))
        try Fixtures.pdf().write(to: root.appendingPathComponent("Acemoglu - Why Nations Fail.pdf"))
        try Data("ignored".utf8).write(to: root.appendingPathComponent("notes.txt"))
        try Fixtures.epub(title: "Hidden").write(to: root.appendingPathComponent(".hidden.epub"))

        let configuration = ServerConfiguration(dataDirectory: directory.appendingPathComponent("data"),
                                                libraries: [.init(name: "Books", path: root.path)])
        try await BooksAdmin.addUser("vlad", password: "correct horse", isAdmin: true, configuration: configuration)
        let (router, services) = try await BooksApplication.makeRouter(configuration: configuration, logger: Logger(label: "test"))
        for library in try await services.store.libraries() { _ = try await services.scanner.scan(library) }
        return TestServer(directory: directory, libraryRoot: root, configuration: configuration, router: router, services: services)
    }

    func test(_ body: @Sendable (any TestClientProtocol) async throws -> Void) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try await Application(router: router).test(.router) { client in try await body(client) }
    }

    func bookID(titled title: String) async throws -> String {
        let page = try await services.store.books(matching: BookQuery(search: title), for: "nobody")
        return try #require(page.books.first).id
    }
}

extension TestResponse {
    var text: String { String(buffer: body) }

    func json<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        try ServerJSON.decoder().decode(T.self, from: Data(buffer: body))
    }

    var object: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(buffer: body))) as? [String: Any] ?? [:]
    }
}

@Suite struct APITests {
    let auth: HTTPFields = [.authorization: TestServer.basic]

    @Test func healthIsPublicAndEverythingElseNeedsAUser() async throws {
        let server = try await TestServer.make()
        try await server.test { client in
            try await client.execute(uri: "/healthz", method: .get) { response in
                #expect(response.status == .ok)
                #expect(response.text.contains("\"status\":\"ok\""))
            }
            try await client.execute(uri: "/api/v1/books", method: .get) { response in
                #expect(response.status == .unauthorized)
                #expect(response.headers[.wwwAuthenticate]?.hasPrefix("Basic") == true)
            }
            let wrong = "Basic " + Data("vlad:wrong".utf8).base64EncodedString()
            try await client.execute(uri: "/api/v1/books", method: .get, headers: [.authorization: wrong]) { response in
                #expect(response.status == .unauthorized)
            }
        }
    }

    @Test func sessionsSignInAndOut() async throws {
        let server = try await TestServer.make()
        try await server.test { client in
            let token = try await client.execute(uri: "/api/v1/sessions", method: .post, headers: auth,
                                                 body: ByteBuffer(string: #"{"deviceName":"iPad"}"#)) { response -> String in
                #expect(response.status == .ok)
                let user = response.object["user"] as? [String: Any]
                #expect(user?["username"] as? String == "vlad")
                #expect((user?["roles"] as? [String])?.contains("ADMIN") == true)
                return try #require(response.object["token"] as? String)
            }
            try await client.execute(uri: "/api/v2/users/me", method: .get, headers: [.authToken: token]) { response in
                #expect(response.status == .ok)
                #expect(response.object["username"] as? String == "vlad")
            }
            try await client.execute(uri: "/api/v1/sessions/current", method: .delete, headers: [.authToken: token]) { response in
                #expect(response.status == .noContent)
            }
            try await client.execute(uri: "/api/v2/users/me", method: .get, headers: [.authToken: token]) { response in
                #expect(response.status == .unauthorized)
                #expect(response.headers[.wwwAuthenticate] == nil, "an app with a stale token must not get a password prompt")
            }
        }
    }

    @Test func listingSearchingAndSorting() async throws {
        let server = try await TestServer.make()
        try await server.test { client in
            try await client.execute(uri: "/api/v1/books?sort=metadata.title,asc", method: .get, headers: auth) { response in
                #expect(response.status == .ok)
                let content = response.object["content"] as? [[String: Any]] ?? []
                let titles = content.compactMap { ($0["metadata"] as? [String: Any])?["title"] as? String }
                #expect(titles == ["Dune", "Гении и аутсайдеры", "Почему"])
                #expect(response.object["totalElements"] as? Int == 3)
                #expect(response.object["last"] as? Bool == true)
            }
            for (search, expected) in [("гении", "Гении и аутсайдеры"), ("HERBERT", "Dune"), ("chronicles", "Dune"), ("гладуэлл", "Гении и аутсайдеры")] {
                let query = search.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
                try await client.execute(uri: "/api/v1/books?search=\(query)", method: .get, headers: auth) { response in
                    let content = response.object["content"] as? [[String: Any]] ?? []
                    #expect(content.count == 1, "search \(search)")
                    #expect((content.first?["metadata"] as? [String: Any])?["title"] as? String == expected)
                }
            }
            try await client.execute(uri: "/api/v1/books?page=1&size=2", method: .get, headers: auth) { response in
                #expect((response.object["content"] as? [Any])?.count == 1)
                #expect(response.object["totalPages"] as? Int == 2)
                #expect(response.object["first"] as? Bool == false)
            }
            try await client.execute(uri: "/api/v1/books?sort=bogus", method: .get, headers: auth) { response in
                #expect(response.status == .badRequest)
            }
            try await client.execute(uri: "/api/v1/libraries", method: .get, headers: auth) { response in
                #expect(response.text.contains("\"name\":\"Books\""))
            }
        }
    }

    @Test func fictionBookIsServedAsEPUBWithItsCover() async throws {
        let server = try await TestServer.make()
        let id = try await server.bookID(titled: "гении")
        try await server.test { client in
            try await client.execute(uri: "/api/v1/books/\(id)", method: .get, headers: auth) { response in
                #expect(response.status == .ok)
                let media = response.object["media"] as? [String: Any]
                #expect(media?["mediaProfile"] as? String == "EPUB")
                #expect(media?["mediaType"] as? String == "application/x-fictionbook+xml")
                let files = response.object["files"] as? [[String: Any]] ?? []
                #expect(files.map { $0["rel"] as? String } == ["original", "epub"])
                #expect((response.object["metadata"] as? [String: Any])?["language"] as? String == "ru")
            }
            try await client.execute(uri: "/api/v1/books/\(id)/file/epub", method: .get, headers: auth) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentType] == "application/epub+zip")
                #expect(Array(Data(buffer: response.body).prefix(2)) == [0x50, 0x4B])
                #expect(response.headers[.contentDisposition]?.contains("filename*=UTF-8''") == true)
            }
            let etag = try await client.execute(uri: "/api/v1/books/\(id)/thumbnail", method: .get, headers: auth) { response -> String in
                #expect(response.status == .ok)
                #expect(response.headers[.contentType] == "image/png")
                #expect(Data(buffer: response.body) == Fixtures.png)
                return try #require(response.headers[.eTag])
            }
            var conditional = auth
            conditional[.ifNoneMatch] = etag
            try await client.execute(uri: "/api/v1/books/\(id)/thumbnail", method: .get, headers: conditional) { response in
                #expect(response.status == .notModified)
            }
        }
    }

    @Test func pdfDownloadsSupportRanges() async throws {
        let server = try await TestServer.make()
        let id = try await server.bookID(titled: "почему")
        try await server.test { client in
            var headers = auth
            headers[.range] = "bytes=0-3"
            try await client.execute(uri: "/api/v1/books/\(id)/file", method: .get, headers: headers) { response in
                #expect(response.status == .partialContent)
                #expect(response.text == "%PDF")
                #expect(response.headers[.contentRange]?.hasPrefix("bytes 0-3/") == true)
            }
            try await client.execute(uri: "/api/v1/books/\(id)/file/epub", method: .get, headers: auth) { response in
                #expect(response.status == .notFound)
            }
            // No Poppler in the test container and no cover in the file.
            try await client.execute(uri: "/api/v1/books/\(id)/thumbnail", method: .get, headers: auth) { response in
                #expect(response.status == .notFound)
            }
        }
    }

    @Test func progressionRoundTripsAndRejectsStaleWrites() async throws {
        let server = try await TestServer.make()
        let id = try await server.bookID(titled: "dune")
        try await server.test { client in
            try await client.execute(uri: "/api/v1/books/\(id)/progression", method: .get, headers: auth) { response in
                #expect(response.status == .notFound)
            }
            let progression = """
            {"modified":"2026-12-15T10:00:00.250Z","device":{"id":"ipad-1","name":"iPad Pro"},
             "locator":{"href":"text.xhtml","type":"application/xhtml+xml","title":"Ch 1",
                        "locations":{"progression":0.5,"totalProgression":0.42,"position":12}}}
            """
            try await client.execute(uri: "/api/v1/books/\(id)/progression", method: .put, headers: auth,
                                     body: ByteBuffer(string: progression)) { response in
                #expect(response.status == .noContent)
            }
            try await client.execute(uri: "/api/v1/books/\(id)/progression", method: .get, headers: auth) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentType] == "application/vnd.readium.progression+json")
                let locator = response.object["locator"] as? [String: Any]
                #expect(locator?["href"] as? String == "text.xhtml")
                #expect((locator?["locations"] as? [String: Any])?["position"] as? Int == 12)
                #expect((response.object["device"] as? [String: Any])?["name"] as? String == "iPad Pro")
            }
            let stale = progression.replacingOccurrences(of: "10:00:00.250Z", with: "09:00:00Z")
            try await client.execute(uri: "/api/v1/books/\(id)/progression", method: .put, headers: auth,
                                     body: ByteBuffer(string: stale)) { response in
                #expect(response.status == .conflict)
            }
            try await client.execute(uri: "/api/v1/books?read_status=IN_PROGRESS", method: .get, headers: auth) { response in
                let content = response.object["content"] as? [[String: Any]] ?? []
                #expect(content.count == 1)
                let progress = content.first?["readProgress"] as? [String: Any]
                #expect(progress?["totalProgression"] as? Double == 0.42)
                #expect(progress?["completed"] as? Bool == false)
            }
            try await client.execute(uri: "/api/v1/books/\(id)/read-progress", method: .patch, headers: auth,
                                     body: ByteBuffer(string: #"{"completed":true}"#)) { response in
                #expect(response.status == .noContent)
            }
            try await client.execute(uri: "/api/v1/books?read_status=READ", method: .get, headers: auth) { response in
                #expect((response.object["content"] as? [Any])?.count == 1)
            }
            try await client.execute(uri: "/api/v1/books?read_status=UNREAD", method: .get, headers: auth) { response in
                #expect((response.object["content"] as? [Any])?.count == 2)
            }
        }
    }
}

@Suite struct BrowseTests {
    let auth: HTTPFields = [.authorization: TestServer.basic]

    @Test func authorsAndSeriesListAndFilterBooks() async throws {
        let server = try await TestServer.make()
        let dune = try await server.bookID(titled: "dune")
        try Fixtures.epub(title: "Children of Dune", seriesIndex: "3")
            .write(to: server.libraryRoot.appendingPathComponent("Fiction/Children of Dune.epub"))
        try Fixtures.epub(title: "Dune Messiah", seriesIndex: "2")
            .write(to: server.libraryRoot.appendingPathComponent("Fiction/Dune Messiah.epub"))
        let library = try #require(try await server.services.store.libraries().first)
        _ = try await server.services.scanner.scan(library)

        try await server.test { client in
            try await client.execute(uri: "/api/v1/authors", method: .get, headers: auth) { response in
                #expect(response.status == .ok)
                let list = (try? JSONSerialization.jsonObject(with: Data(buffer: response.body))) as? [[String: Any]] ?? []
                let names = list.compactMap { $0["name"] as? String }
                #expect(names.first == "Acemoglu")
                #expect(names.contains("Малкольм Гладуэлл"))
                #expect(list.first { $0["name"] as? String == "Frank Herbert" }?["booksCount"] as? Int == 3)
                #expect(!names.contains("Someone Else"))
            }
            try await client.execute(uri: "/api/v1/authors?search=herb", method: .get, headers: auth) { response in
                let list = (try? JSONSerialization.jsonObject(with: Data(buffer: response.body))) as? [[String: Any]] ?? []
                #expect(list.compactMap { $0["name"] as? String } == ["Frank Herbert"])
            }
            try await client.execute(uri: "/api/v1/series", method: .get, headers: auth) { response in
                let list = (try? JSONSerialization.jsonObject(with: Data(buffer: response.body))) as? [[String: Any]] ?? []
                #expect(list.compactMap { $0["name"] as? String } == ["Dune Chronicles", "Сбербанк"])
                #expect(list.first?["booksCount"] as? Int == 3)
                #expect(list.first?["coverBookId"] as? String == dune)
            }
            let series = "Dune%20Chronicles"
            try await client.execute(uri: "/api/v1/books?series=\(series)&sort=metadata.numberSort,desc", method: .get,
                                     headers: auth) { response in
                let content = response.object["content"] as? [[String: Any]] ?? []
                let titles = content.compactMap { ($0["metadata"] as? [String: Any])?["title"] as? String }
                #expect(titles == ["Children of Dune", "Dune Messiah", "Dune"])
            }
            try await client.execute(uri: "/api/v1/books?author=%D0%9C%D0%B0%D0%BB%D0%BA%D0%BE%D0%BB%D1%8C%D0%BC%20%D0%93%D0%BB%D0%B0%D0%B4%D1%83%D1%8D%D0%BB%D0%BB",
                                     method: .get, headers: auth) { response in
                #expect(response.object["totalElements"] as? Int == 1)
            }
        }
    }
}

@Suite struct ScannerTests {
    @Test func scanServiceWithoutAnIntervalRunsUntilShutdown() async throws {
        let server = try await TestServer.make()
        defer { try? FileManager.default.removeItem(at: server.directory) }
        let service = ScanService(store: server.services.store, scanner: server.services.scanner,
                                  interval: .zero, logger: Logger(label: "test"))
        let finished = Counter()
        await testGracefulShutdown { trigger in
            let task = Task {
                try await service.run()
                finished.increment()
            }
            try? await Task.sleep(for: .milliseconds(300))
            #expect(finished.value == 0)
            trigger.triggerGracefulShutdown()
            try? await task.value
            #expect(finished.value == 1)
        }
    }

    @Test func renamedFilesKeepTheirIDAndProgress() async throws {
        let server = try await TestServer.make()
        defer { try? FileManager.default.removeItem(at: server.directory) }
        let store = server.services.store
        let library = try #require(try await store.libraries().first)
        let id = try await server.bookID(titled: "dune")
        let user = try #require(try await store.credentials(username: "vlad")).user
        try await store.savePosition(ReadingPosition(bookID: id, userID: user.id, locator: nil, progression: 0.3,
                                                     completed: false, deviceID: nil, deviceName: nil, modified: Date()))

        try FileManager.default.moveItem(at: server.libraryRoot.appendingPathComponent("Fiction/Herbert, Frank - Dune.epub"),
                                         to: server.libraryRoot.appendingPathComponent("Dune (renamed).epub"))
        let report = try await server.services.scanner.scan(library)
        #expect(report.moved == 1)
        #expect(report.removed == 0)
        #expect(try await store.book(id: id)?.relativePath == "Dune (renamed).epub")
        #expect(try await store.position(bookID: id, userID: user.id)?.progression == 0.3)
    }

    @Test func anEmptyLibraryFolderRemovesNothing() async throws {
        let server = try await TestServer.make()
        defer { try? FileManager.default.removeItem(at: server.directory) }
        let library = try #require(try await server.services.store.libraries().first)
        let unmounted = Library(id: library.id, name: library.name, root: server.directory.appendingPathComponent("missing"))

        let report = try await server.services.scanner.scan(unmounted)
        #expect(report.skippedRemovals)
        #expect(try await server.services.store.books(inLibrary: library.id).count == 3)

        try FileManager.default.removeItem(at: server.libraryRoot.appendingPathComponent("Acemoglu - Why Nations Fail.pdf"))
        let second = try await server.services.scanner.scan(library)
        #expect(second.removed == 1)
        #expect(second.unchanged == 2)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
